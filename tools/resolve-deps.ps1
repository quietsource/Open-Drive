# Resolves the app's runtime classpath from the pre-seeded Gradle cache in
# .tools/gradle-home (no network). Mirrors the validation-only substitutions in
# .tools/offline.init.gradle: recyclerview 1.3.2 -> highest cached 1.x.
# Prints absolute paths, one per line: AARs first, then JARs.
param(
  [string]$Cache = (Join-Path $PSScriptRoot 'gradle-home\caches\modules-2\files-2.1')
)
$ErrorActionPreference = 'Stop'

function Get-CachedVersions([string]$group, [string]$name) {
  $d = Join-Path $Cache "$group/$name"
  if (-not (Test-Path $d)) { return @() }
  Get-ChildItem $d -Directory | Select-Object -ExpandProperty Name
}

function Compare-Version([string]$a, [string]$b) {
  # numeric parts first, then qualifier (empty qualifier = release > any qualifier)
  $pa = $a -split '[.\-]'; $pb = $b -split '[.\-]'
  for ($i = 0; $i -lt [Math]::Max($pa.Count, $pb.Count); $i++) {
    $x = if ($i -lt $pa.Count) { $pa[$i] } else { '' }
    $y = if ($i -lt $pb.Count) { $pb[$i] } else { '' }
    $nx = 0; $ny = 0
    $ix = [int]::TryParse($x, [ref]$nx); $iy = [int]::TryParse($y, [ref]$ny)
    if ($ix -and $iy) { if ($nx -ne $ny) { return $nx - $ny } }
    elseif ($ix) { return 1 } elseif ($iy) { return -1 }
    else { $c = [string]::Compare($x, $y, $true); if ($c -ne 0) { return $c } }
  }
  return 0
}

function Find-SiblingArtifact([string]$group, [string]$name, [string]$version) {
  # platform/API splits only: the code for a stub artifact lives in the
  # -android split (new androidx platform split), -jvm, or -ktx twin.
  # Anything else sharing the name prefix (e.g. customview-poolingcontainer
  # vs customview) is a different artifact and must NOT be substituted.
  foreach ($suffix in @('-android', '-jvm', '-ktx')) {
    $f = Find-ArtifactInDir (Join-Path (Join-Path (Join-Path $Cache $group) ($name + $suffix)) $version)
    if ($f) { return $f }
  }
  return $null
}

function Has-Resolvable([string]$group, [string]$name, [string]$version) {
  if (Find-Artifact $group $name $version) { return $true }
  $dir = Join-Path $Cache "$group\$name\$version"
  $mod = Get-ChildItem $dir -Recurse -Filter '*.module' -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($mod) {
    try { if ($null -ne ((Get-Content $mod.FullName -Raw | ConvertFrom-Json).'available-at')) { return $true } } catch { }
  }
  return $null -ne (Find-SiblingArtifact $group $name $version)
}

function Get-ModuleDeps([string]$group, [string]$name, [string]$version) {
  $dir = Join-Path $Cache "$group\$name\$version"
  $mod = Get-ChildItem $dir -Recurse -Filter '*.module' | Select-Object -First 1 -ExpandProperty FullName
  if (-not $mod) { return @() }
  $j = Get-Content $mod -Raw | ConvertFrom-Json
  if ($j.'available-at') {
    $t = $j.'available-at'
    return @(@{ group = $t.group; name = $t.module; version = $t.version; redirect = $true })
  }
  $out = @()
  foreach ($v in $j.variants) {
    foreach ($d in $v.dependencies) {
      $ver = if ($d.version.requires) { $d.version.requires } elseif ($d.version.prefers) { $d.version.prefers } else { $null }
      $nm = if ($d.module) { $d.module } else { $d.name }
      if ($nm -like '*-bom') { continue }   # bill of materials: version alignment only, not a build input
      if ($ver -and $nm) { $out += @{ group = $d.group; name = $nm; version = $ver } }
    }
  }
  $out
}

$roots = @(
  @{ group = 'com.google.android.material'; name = 'material'; version = '1.12.0' },
  @{ group = 'androidx.recyclerview'; name = 'recyclerview'; version = '1.3.2' },
  @{ group = 'com.squareup.okhttp3'; name = 'okhttp'; version = '4.12.0' }
)
function Find-ArtifactInDir([string]$dir) {
  if (-not (Test-Path $dir)) { return $null }
  Get-ChildItem $dir -Recurse -File -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -match '\.(aar|jar)$' -and $_.Name -notmatch '-(sources|javadoc)\.(jar|aar)$' } |
    Sort-Object { if ($_.Extension -eq '.aar') { 0 } else { 1 } }, Name | Select-Object -First 1
}

function Find-Artifact([string]$group, [string]$name, [string]$version) {
  return Find-ArtifactInDir (Join-Path $Cache "$group\$name\$version")
}

# --- collect: gather every requested version per module (fixpoint) ---
$requests = @{}   # "group:name" -> HashSet of requested versions
$alias = @{}      # redirected "group:name" -> real "group:name"
$walked = @{}     # "group:name" already walked with this max-cached version
for ($pass = 0; $pass -lt 10; $pass++) {
  $queue = New-Object Collections.Queue
  foreach ($r in $roots) { $queue.Enqueue($r) }
  $grew = $false
  $seen = @{}
  while ($queue.Count -gt 0) {
    $d = $queue.Dequeue()
    $key = "$($d.group):$($d.name)"
    if ($seen.ContainsKey($key)) { continue }
    $seen[$key] = $true
    if (-not $requests.ContainsKey($key)) { $requests[$key] = @{} }
    if (-not $requests[$key].ContainsKey($d.version)) { $requests[$key][$d.version] = $true; $grew = $true }
    # walk with the newest cached metadata (deps barely move between versions)
    $cached = @(Get-CachedVersions $d.group $d.name)
    if ($cached.Count -eq 0) { continue }
    $wv = $cached[0]; foreach ($v in $cached) { if ((Compare-Version $v $wv) -gt 0) { $wv = $v } }
    $wk = "$key@$wv"
    if ($walked.ContainsKey($wk)) { continue }
    $walked[$wk] = $true; $grew = $true
    $deps = @(Get-ModuleDeps $d.group $d.name $wv)
    $redir = @($deps | Where-Object { $_.redirect }) | Select-Object -First 1
    if ($redir) {
      $tk = "$($redir.group):$($redir.name)"
      if (-not $alias.ContainsKey($key)) { $alias[$key] = $tk; $grew = $true }
      $queue.Enqueue(@{ group = $redir.group; name = $redir.name; version = $redir.version })
      continue
    }
    foreach ($t in $deps) { $queue.Enqueue($t) }
  }
  if (-not $grew) { break }
}

# --- select: highest requested version that is resolvable (Gradle semantics) ---
$resolved = @{}   # "group:name" -> version
foreach ($key in $requests.Keys) {
  if ($alias.ContainsKey($key)) { continue }
  $g, $n = $key -split ':', 2
  $req = @($requests[$key].Keys)
  $keyOf = { param($x) (($x -split '[.\-]') | ForEach-Object { if ($_ -match '^\d+$') { $_.PadLeft(8, '0') } else { 'z' + $_ } }) -join '.' }
  $byVer = @($req | Sort-Object { & $keyOf $_ } -Descending)
  $best = $byVer[0]
  if (Has-Resolvable $g $n $best) { $pick = $best }
  else {
    $pick = $null
    foreach ($v in $byVer) {
      if (Has-Resolvable $g $n $v) { $pick = $v; break }
    }
    if (-not $pick) {
      $cached = @(Get-CachedVersions $g $n)
      foreach ($v in (@($cached | Sort-Object { & $keyOf $_ } -Descending))) {
        if (Has-Resolvable $g $n $v) { $pick = $v; break }
      }
    }
    if (-not $pick) { throw "no resolvable version cached: $key (requested $($req -join ', '))" }
    if ((Compare-Version $pick $best) -lt 0) { [Console]::Error.WriteLine("substitute ${key} $best -> $pick") }
  }
  $resolved[$key] = $pick
}

# Validation-only floors: the offline cache predates some transitive minimums
# (POM-only metadata hides them from the walk). CI resolves these for real.
$ForceMin = @{ 'androidx.customview:customview' = '1.1.0' }
foreach ($key in $ForceMin.Keys) {
  if ($resolved.ContainsKey($key) -and ((Compare-Version $resolved[$key] $ForceMin[$key]) -lt 0)) {
    $g, $n = $key -split ':', 2
    if (Has-Resolvable $g $n $ForceMin[$key]) {
      [Console]::Error.WriteLine("floor $key $($resolved[$key]) -> $($ForceMin[$key]) (validation-only)")
      $resolved[$key] = $ForceMin[$key]
    }
  }
}

foreach ($key in (($resolved.Keys + $alias.Keys) | Sort-Object -Unique)) {
  $rk = $key
  while ($alias.ContainsKey($rk)) { $rk = $alias[$rk] }
  $g, $n = $rk -split ':'
  $v = $resolved[$rk]
  $file = Find-Artifact $g $n $v
  if (-not $file) {
    # stub version dir (e.g. the pre-split artifact with no files cached):
    # same group, "<name>-*" sibling at the same version with a real artifact;
    # prefer the -jvm split (plain Java API), then -ktx, then anything usable
    $file = Find-SiblingArtifact $g $n $v
    if ($file) { [Console]::Error.WriteLine("substitute ${g}:${n} $v -> sibling artifact $($file.Name)") }
  }
  if (-not $file) { throw "no artifact for ${key}:${v}" }
  "${g}|${n}|${v}|$($file.FullName)"
}
