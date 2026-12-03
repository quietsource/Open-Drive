# Validation-only local APK build: no Gradle (the sandbox blocks its loopback
# socket), no network. Uses the SDK + dependency cache already on this machine,
# with every write contained in .tools. CI (android.yml) keeps building the
# canonical APK from the pinned versions in android/*.gradle unchanged.
# Usage (from the repo root):
#   powershell -ExecutionPolicy Bypass -File .tools/build-apk-local.ps1
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$toolsDir = Join-Path $root '.tools'
# all tool temp files stay inside .tools (sandbox-safe, never system %TEMP%)
$env:TEMP = Join-Path $toolsDir 'tmp'; $env:TMP = $env:TEMP
New-Item -ItemType Directory -Force $env:TEMP | Out-Null
$out = Join-Path $toolsDir 'apk-out'
Remove-Item -Recurse -Force $out -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force $out | Out-Null

$sdk = Join-Path $env:LOCALAPPDATA 'Android\Sdk'
$bt = Join-Path $sdk 'build-tools\36.0.0'
$androidJar = Join-Path $sdk 'platforms\android-36\android.jar'
$jdk = Join-Path $env:ProgramFiles 'Eclipse Adoptium\jdk-21.0.13.9-hotspot'
foreach ($p in @($bt, $androidJar, $jdk)) { if (-not (Test-Path $p)) { throw "missing: $p" } }
$aapt2 = Join-Path $bt 'aapt2.exe'
$d8 = Join-Path $bt 'd8.bat'
$zipalign = Join-Path $bt 'zipalign.exe'
$apksigner = Join-Path $bt 'apksigner.bat'
$javac = Join-Path $jdk 'bin\javac.exe'
$jar = Join-Path $jdk 'bin\jar.exe'
$keytool = Join-Path $jdk 'bin\keytool.exe'
$app = Join-Path $root 'android\app\src\main'

Write-Host '== 1/7 dependencies'
$deps = @(powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'resolve-deps.ps1') -Cache (Join-Path $toolsDir 'gradle-home\caches\modules-2\files-2.1') | Where-Object { $_ -match '\|' })
$objs = @($deps | ForEach-Object { $p = $_ -split '\|', 4; [pscustomobject]@{ G = $p[0]; N = $p[1]; V = $p[2]; Path = $p[3] } })
$aars = @($objs | Where-Object { $_.Path -like '*.aar' })
$jars = @($objs | Where-Object { $_.Path -like '*.jar' })
Write-Host "aars=$($aars.Count) jars=$($jars.Count)"
if ($aars.Count -eq 0 -or $jars.Count -eq 0) { throw 'dependency resolution returned nothing' }

Add-Type -AssemblyName System.IO.Compression.FileSystem
function Get-ZipEntryBytes([string]$zipPath, [string]$entryName, [string]$destPath) {
  $zip = [System.IO.Compression.ZipFile]::OpenRead($zipPath)
  try {
    $e = $zip.Entries | Where-Object { $_.FullName -eq $entryName } | Select-Object -First 1
    if (-not $e) { return $false }
    [System.IO.Compression.ZipFileExtensions]::ExtractToFile($e, $destPath, $true)
    return $true
  } finally { $zip.Dispose() }
}
function Expand-AarClasses($aarObj, [string]$destDir) {
  # returns the extracted classes.jar path. Newer androidx AARs are resource-only
  # stubs (platform split); the code then lives in the -android sibling, same version.
  $name = ([System.IO.Path]::GetFileNameWithoutExtension($aarObj.Path)) + '.jar'
  $dest = Join-Path $destDir $name
  if (Get-ZipEntryBytes $aarObj.Path 'classes.jar' $dest) { return $dest }
  $groupDir = Split-Path (Split-Path (Split-Path (Split-Path $aarObj.Path)))
  foreach ($suffix in @('-android', '-jvm', '-ktx', '')) {
    $candDir = Join-Path $groupDir ($aarObj.N + $suffix)
    $candVer = Join-Path $candDir $aarObj.V
    if (-not (Test-Path $candVer)) { continue }
    foreach ($cand in @(Get-ChildItem $candVer -Recurse -Filter '*.aar' -ErrorAction SilentlyContinue)) {
      if (Get-ZipEntryBytes $cand.FullName 'classes.jar' $dest) {
        Write-Host "code for $($aarObj.N) from $($cand.Name)"
        return $dest
      }
    }
  }
  throw "no classes.jar for $($aarObj.G):$($aarObj.N):$($aarObj.V)"
}
$libDir = Join-Path $out 'libs'
New-Item -ItemType Directory -Force $libDir | Out-Null
$libJars = @()
foreach ($j in $jars) { Copy-Item $j.Path (Join-Path $libDir ([System.IO.Path]::GetFileName($j.Path))); $libJars += Join-Path $libDir ([System.IO.Path]::GetFileName($j.Path)) }
foreach ($a in $aars) { $libJars += Expand-AarClasses $a $libDir }

Write-Host '== 2/7 aapt2 compile'
& $aapt2 compile --dir (Join-Path $app 'res') -o (Join-Path $out 'res.zip')
if ($LASTEXITCODE -ne 0) { throw 'aapt2 compile failed' }

Write-Host '== 3/7 extract + compile library resources'
$libRoot = Join-Path $out 'aar'
New-Item -ItemType Directory -Force $libRoot | Out-Null
$pkgs = @()
$libFlats = @()
$libAssets = Join-Path $out 'lib-assets'
New-Item -ItemType Directory -Force $libAssets | Out-Null
foreach ($a in $aars) {
  $name = "$($a.N)-$($a.V)"
  $dest = Join-Path $libRoot $name
  if (-not (Test-Path (Join-Path $dest 'AndroidManifest.xml'))) {
    New-Item -ItemType Directory -Force $dest | Out-Null
    $zip = [System.IO.Compression.ZipFile]::OpenRead($a.Path)
    try { foreach ($e in $zip.Entries) {
      if ($e.FullName.EndsWith('/')) { continue }
      $t = Join-Path $dest ($e.FullName -replace '/', '\')
      New-Item -ItemType Directory -Force (Split-Path $t) | Out-Null
      [System.IO.Compression.ZipFileExtensions]::ExtractToFile($e, $t, $true)
    } } finally { $zip.Dispose() }
  }
  [xml]$lm = Get-Content (Join-Path $dest 'AndroidManifest.xml') -Raw
  $pkgs += $lm.manifest.package
  if (Test-Path (Join-Path $dest 'res')) {
    $flat = Join-Path $out ("lib-" + $name + ".zip")
    & $aapt2 compile --dir (Join-Path $dest 'res') -o $flat
    if ($LASTEXITCODE -ne 0) { throw "aapt2 compile failed for $name" }
    $libFlats += $flat
  }
  if (Test-Path (Join-Path $dest 'assets')) {
    Copy-Item (Join-Path $dest 'assets\*') $libAssets -Recurse -Force
  }
}
$pkgs = @($pkgs | Sort-Object -Unique)

Write-Host '== 3b/7 merge manifests (lite: permissions + application entries)'
[xml]$base = Get-Content (Join-Path $app 'AndroidManifest.xml') -Raw
function Manifest-Key([System.Xml.XmlElement]$el) {
  $n = $el.GetAttribute('name', 'http://schemas.android.com/apk/res/android')
  if (-not $n) { $n = $el.GetAttribute('name') }
  return $el.Name + '|' + $n
}
$have = @{}
foreach ($el in $base.manifest.ChildNodes) { if ($el.NodeType -eq 'Element') { $have[(Manifest-Key $el)] = $true } }
$appNode = $base.manifest.application
$appKids = @{}
foreach ($el in $appNode.ChildNodes) { if ($el.NodeType -eq 'Element') { $appKids[(Manifest-Key $el)] = $true } }
foreach ($a in $aars) {
  $name = "$($a.N)-$($a.V)"
  [xml]$lm = Get-Content (Join-Path (Join-Path $libRoot $name) 'AndroidManifest.xml') -Raw
  foreach ($el in $lm.manifest.ChildNodes) {
    if ($el.NodeType -ne 'Element') { continue }
    if ($el.Name -eq 'application') {
      foreach ($kid in $el.ChildNodes) {
        if ($kid.NodeType -ne 'Element') { continue }
        $k = Manifest-Key $kid
        if (-not $appKids.ContainsKey($k)) { $appKids[$k] = $true; [void]$appNode.AppendChild($base.ImportNode($kid, $true)) }
      }
      continue
    }
    if ($el.Name -in @('uses-permission', 'uses-permission-sdk-23', 'permission', 'uses-feature', 'queries')) {
      $k = Manifest-Key $el
      if (-not $have.ContainsKey($k)) { $have[$k] = $true; [void]$base.manifest.AppendChild($base.ImportNode($el, $true)) }
    }
  }
}
$mergedManifest = Join-Path $out 'AndroidManifest.xml'
$txt = $base.OuterXml -replace '\$\{applicationId\}', 'com.opendrive.notes'
Set-Content $mergedManifest $txt -Encoding UTF8
[xml]$chk = Get-Content $mergedManifest -Raw
$chk.manifest.SetAttribute('package', 'com.opendrive.notes')
$chk.Save($mergedManifest)

Write-Host '== 4/7 aapt2 link'
$genDir = Join-Path $out 'gen'
$mergeAssets = Join-Path $out 'assets'
New-Item -ItemType Directory -Force $mergeAssets | Out-Null
Copy-Item (Join-Path $app 'assets\*') $mergeAssets -Recurse -Force
Copy-Item (Join-Path $libAssets '*') $mergeAssets -Recurse -Force -ErrorAction SilentlyContinue
$linkArgs = @('link', '-o', (Join-Path $out 'base.apk'), '-I', $androidJar,
  '--manifest', $mergedManifest,
  '--java', $genDir,
  '--min-sdk-version', '29', '--target-sdk-version', '34',
  '--version-code', '3', '--version-name', '1.0.0',
  '-A', $mergeAssets,
  '--auto-add-overlay')
foreach ($f in ($libFlats + @((Join-Path $out 'res.zip')))) { $linkArgs += @('-R', $f) }
if ($pkgs.Count -gt 0) { $linkArgs += @('--extra-packages', ($pkgs -join ':')) }
& $aapt2 @linkArgs
if ($LASTEXITCODE -ne 0) { throw 'aapt2 link failed' }

Write-Host '== 5/7 javac'
$clsDir = Join-Path $out 'classes'
New-Item -ItemType Directory -Force $clsDir | Out-Null
$srcs = @(Get-ChildItem (Join-Path $app 'java') -Recurse -Filter '*.java' | Select-Object -ExpandProperty FullName) +
        @(Get-ChildItem $genDir -Recurse -Filter '*.java' | Select-Object -ExpandProperty FullName)
$cp = @($androidJar) + $libJars -join ';'
& $javac -encoding UTF-8 -source 17 -target 17 -nowarn -cp $cp -d $clsDir @srcs
if ($LASTEXITCODE -ne 0) { throw 'javac failed' }

Write-Host '== 6/7 d8'
$dexDir = Join-Path $out 'dex'
New-Item -ItemType Directory -Force $dexDir | Out-Null
$appJar = Join-Path $out 'app-classes.jar'
& $jar --create --file $appJar -C $clsDir . 2>&1 | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'jar failed' }
$inputs = ((@($appJar) + $libJars) | ForEach-Object { '"' + $_ + '"' }) -join ' '
& cmd /c "`"$d8`" --min-api 29 --lib `"$androidJar`" --output `"$dexDir`" $inputs"
if ($LASTEXITCODE -ne 0) { throw 'd8 failed' }
$dex = Get-ChildItem $dexDir -Filter 'classes*.dex' | Select-Object -ExpandProperty FullName

Write-Host '== 7/7 package, align, sign'
$unsigned = Join-Path $out 'app-unsigned.apk'
Copy-Item (Join-Path $out 'base.apk') $unsigned
$fs = [System.IO.File]::Open($unsigned, [System.IO.FileMode]::Open)
try {
  $zip = New-Object System.IO.Compression.ZipArchive($fs, [System.IO.Compression.ZipArchiveMode]::Update)
  try {
    foreach ($d in $dex) {
      $entry = $zip.CreateEntry('classes' + $(if ($d -match 'classes(\d+)\.dex$') { $Matches[1] } else { '' }) + '.dex', [System.IO.Compression.CompressionLevel]::Optimal)
      $src = [System.IO.File]::OpenRead($d)
      try { $src.CopyTo($entry.Open()) } finally { $src.Dispose() }
    }
  } finally { $zip.Dispose() }
} finally { $fs.Dispose() }
$aligned = Join-Path $out 'app-aligned.apk'
& $zipalign -f 4 $unsigned $aligned
if ($LASTEXITCODE -ne 0) { throw 'zipalign failed' }
$ks = Join-Path $out 'debug.keystore'
if (-not (Test-Path $ks)) {
  & $keytool -genkeypair -keystore $ks -alias androiddebugkey -storepass android -keypass android `
    -keyalg RSA -keysize 2048 -validity 10950 -dname 'CN=Android Debug,O=Android,C=US' | Out-Null
}
$apk = Join-Path $out 'OpenDriveNotes-local.apk'
& $apksigner sign --ks $ks --ks-pass 'pass:android' --key-pass 'pass:android' --out $apk $aligned
if ($LASTEXITCODE -ne 0) { throw 'apksigner failed' }
& $apksigner verify --print-certs $apk | Select-Object -First 4
Write-Host ("OK: $apk ({0:0.0} MB)" -f ((Get-Item $apk).Length / 1MB))
