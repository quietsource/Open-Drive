## Host CA + certificate issuance. Uses the system `openssl` CLI (present on macOS and Linux)
## only at init / pairing time; nothing on the request path shells out.
import std/[os, osproc, strutils, streams]
import ffi

type PkiPaths* = object
  dir*, caKey*, caPem*, hostKey*, hostPem*, adminKey*, adminPem*: string

proc pkiPaths*(certDir: string): PkiPaths =
  PkiPaths(dir: certDir, caKey: certDir / "ca.key", caPem: certDir / "ca.pem",
           hostKey: certDir / "host.key", hostPem: certDir / "host.pem",
           adminKey: certDir / "admin.key", adminPem: certDir / "admin.pem")

proc opensslBin(): string =
  ## macOS ships LibreSSL as /usr/bin/openssl; prefer a real OpenSSL 3 (MacPorts or Homebrew) when present
  let env = getEnv("OPENDRIVE_OPENSSL")
  if env.len > 0: return env
  for c in ["/opt/local/libexec/openssl3/bin/openssl", "/opt/homebrew/opt/openssl@3/bin/openssl", "/usr/local/opt/openssl@3/bin/openssl"]:
    if fileExists(c): return c
  "openssl"

proc sh(args: seq[string], input = ""): string =
  var p = startProcess(opensslBin(), args = args, options = {poStdErrToStdOut, poUsePath})
  if input.len > 0: p.inputStream.write(input)
  p.inputStream.close()
  result = p.outputStream.readAll()
  let rc = p.waitForExit()
  p.close()
  if rc != 0: raise newException(OSError, "openssl " & args[0] & " failed: " & result)

# Private ranges + .local / .opendrive.internal / localhost. A leaked CA key therefore
# cannot be used to impersonate any public site even though clients trust it.
const CaConf = """
[req]
distinguished_name = dn
prompt = no
x509_extensions = v3_ca
[dn]
CN = Open Drive Host CA
[v3_ca]
basicConstraints = critical,CA:TRUE,pathlen:0
keyUsage = critical,keyCertSign,cRLSign
subjectKeyIdentifier = hash
nameConstraints = critical,@nc
[nc]
permitted;DNS.0 = .local
permitted;DNS.1 = .opendrive.internal
permitted;DNS.2 = localhost
permitted;IP.0 = 10.0.0.0/255.0.0.0
permitted;IP.1 = 172.16.0.0/255.240.0.0
permitted;IP.2 = 192.168.0.0/255.255.0.0
permitted;IP.3 = 127.0.0.0/255.0.0.0
permitted;IP.4 = 169.254.0.0/255.255.0.0
permitted;IP.5 = 100.64.0.0/255.192.0.0
permitted;IP.6 = fc00:0:0:0:0:0:0:0/fe00:0:0:0:0:0:0:0
permitted;IP.7 = fe80:0:0:0:0:0:0:0/ffc0:0:0:0:0:0:0:0
permitted;IP.8 = 0:0:0:0:0:0:0:1/ffff:ffff:ffff:ffff:ffff:ffff:ffff:ffff
"""

proc createCA*(pp: PkiPaths) =
  createDir(pp.dir)
  discard sh(@["ecparam", "-genkey", "-name", "prime256v1", "-noout", "-out", pp.caKey])
  setFilePermissions(pp.caKey, {fpUserRead, fpUserWrite})
  let cnf = pp.dir / "ca.cnf"
  writeFile(cnf, CaConf)
  discard sh(@["req", "-new", "-x509", "-key", pp.caKey, "-sha256", "-days", "10950",
               "-config", cnf, "-out", pp.caPem])
  removeFile(cnf)

proc issueLeaf(pp: PkiPaths, keyFile, certFile, cn, ext: string, days = 3650) =
  if not fileExists(keyFile):
    discard sh(@["ecparam", "-genkey", "-name", "prime256v1", "-noout", "-out", keyFile])
    setFilePermissions(keyFile, {fpUserRead, fpUserWrite})
  let csr = keyFile & ".csr"
  discard sh(@["req", "-new", "-key", keyFile, "-subj", "/CN=" & cn, "-out", csr])
  let extf = keyFile & ".ext"
  writeFile(extf, ext)
  discard sh(@["x509", "-req", "-in", csr, "-CA", pp.caPem, "-CAkey", pp.caKey, "-CAcreateserial",
               "-days", $days, "-sha256", "-extfile", extf, "-out", certFile])
  removeFile(csr); removeFile(extf)

proc sanExt(dnsNames, ips: seq[string]): string =
  var san: seq[string]
  for d in dnsNames: san.add "DNS:" & d
  for i in ips: san.add "IP:" & i
  "basicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature\n" &
  "extendedKeyUsage=serverAuth\nsubjectAltName=" & san.join(",") & "\n"

proc issueHostCert*(pp: PkiPaths, dnsNames, ips: seq[string]) =
  issueLeaf(pp, pp.hostKey, pp.hostPem, "Open Drive Host", sanExt(dnsNames, ips))

proc issueAdminCert*(pp: PkiPaths) =
  ## loopback-only admin listener certificate (pinned by odctl via the same CA)
  issueLeaf(pp, pp.adminKey, pp.adminPem, "Open Drive Admin",
            sanExt(@["localhost"], @["127.0.0.1", "::1"]))

proc certCoversNames*(certFile: string, dnsNames, ips: seq[string]): bool =
  if not fileExists(certFile): return false
  let full = sh(@["x509", "-in", certFile, "-noout", "-text"])     # -text works on OpenSSL and LibreSSL alike (-ext does not)
  var txt = ""
  let at = full.find("Subject Alternative Name")
  if at >= 0:
    let lines = full[at .. ^1].splitLines()
    if lines.len > 1: txt = lines[1]
  for d in dnsNames:
    if ("DNS:" & d) notin txt: return false
  for i in ips:
    if ("IP Address:" & i) notin txt: return false
  # stale addresses (interface moved networks) also trigger re-issue
  for part in txt.split(", "):
    let t = part.strip()
    if t.startsWith("IP Address:") and t["IP Address:".len .. ^1].strip() notin ips: return false
  true

proc certFingerprint*(pemFile: string): string =
  ## lowercase hex SHA-256 over the DER encoding
  let o = sh(@["x509", "-in", pemFile, "-noout", "-fingerprint", "-sha256"])
  o.strip().split('=')[^1].replace(":", "").toLowerAscii()

proc certNotAfterDays*(pemFile: string): int =
  try:
    discard sh(@["x509", "-in", pemFile, "-noout", "-checkend", "0"]); 1
  except OSError: 0

type DeviceCert* = object
  certPem*, keyPem*, fp*: string

proc issueDeviceCert*(pp: PkiPaths, label: string): DeviceCert =
  ## CN is deliberately not host-name-like so the CA's name constraints do not apply to it.
  let tmp = pp.dir / ("dev-" & randomHex(6))
  let kf = tmp & ".key"; let cf = tmp & ".pem"
  issueLeaf(pp, kf, cf, "OpenDrive Device " & label,
            "basicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=clientAuth\n")
  result.certPem = readFile(cf); result.keyPem = readFile(kf)
  result.fp = certFingerprint(cf)
  removeFile(kf); removeFile(cf)
