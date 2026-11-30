## Device pairing. Trust is bootstrapped by the pairing secret (QR / typed code), never by a
## certificate prompt:
##   1. connect to the host with an UNVERIFIED TLS session and note the leaf certificate fingerprint
##   2. host returns HMAC(secret, "od-pair-srv|nonce|leafFp") -- only the real host knows the secret,
##      and the proof is bound to the certificate on *this* connection, so a MITM cannot relay it
##   3. only then fetch the CA (and compare with the QR's fingerprint if present), pin it
##   4. prove we know the secret back and receive a device certificate + tokens
import std/[os, strutils, json, base64, net, uri, osproc]
import httpc, store
import ../odcore/[tlsutil, util, ffi]

type PairInfo* = object
  host*: string
  port*: int
  secret*, caFp*: string

proc parsePairInput*(input, hostOpt: string, portOpt: int): PairInfo =
  result.port = if portOpt > 0: portOpt else: 7778
  result.host = hostOpt
  if input.startsWith("opendrive://"):
    let u = parseUri(input)
    for k, v in decodeQuery(u.query):
      case k
      of "host": result.host = v
      of "port": result.port = parseInt(v)
      of "fp": result.caFp = v.toLowerAscii
      of "tok": result.secret = v.toUpperAscii
  else:
    for ch in input:
      if ch notin {'-', ' '}: result.secret.add ch.toUpperAscii
  if result.host.len == 0: raise newException(ValueError, "no host: pass --host <name-or-ip> (or use the QR URI)")
  if result.secret.len != 16: raise newException(ValueError, "pairing code must be 16 characters")

proc pemToDerFp(pem: string): string =
  var b64 = ""
  for line in pem.splitLines():
    if line.len > 0 and not line.startsWith("-----"): b64.add line.strip()
  sha256Hex(base64.decode(b64))

proc hmacHex(secret, tag, nonce, fp: string): string =
  toHex(hmacSha256(secret, tag & "|" & nonce & "|" & fp))

proc installCa*(caPem: string) =
  ## best-effort OS trust-store installation (needs admin rights); failure is reported, never fatal
  let tmp = getTempDir() / "opendrive-ca.pem"
  writeFile(tmp, caPem)
  var cmd = ""
  when defined(macosx): cmd = "security add-trusted-cert -d -r trustRoot -k /Library/Keychains/System.keychain " & quoteShell(tmp)
  elif defined(windows): cmd = "certutil -addstore -f Root " & quoteShell(tmp)
  else:
    cmd = "cp " & quoteShell(tmp) & " /usr/local/share/ca-certificates/opendrive-ca.crt && update-ca-certificates"
  let (o, rc) = execCmdEx(cmd)
  if rc == 0: echo "CA installed in the OS trust store"
  else: echo "could not install the CA system-wide (", o.strip(), ")\n  run as administrator:  ", cmd

proc pair*(info: PairInfo, deviceName, cfgDir: string, installCaToOs: bool): Cfg =
  let ctx = unverifiedClientContext()
  let cl = Client(host: info.host, port: info.port, ctx: ctx)
  # keep ONE connection so the certificate we fingerprint is the one that answers every request
  let nonce = randomHex(16)
  let (st, hello) = cl.jsonReq("POST", "/api/v1/pair/hello", %*{"nonce": nonce})
  if st != 200: raise newException(IOError, "host refused pairing hello: " & $hello)
  let fp = peerCertFpSyncOf(cl)
  let expect = hmacHex(info.secret, "od-pair-srv", nonce, fp)
  var ok = false
  for p in hello["proofs"]:
    if ctEq(p.getStr(), expect): ok = true
  if not ok:
    raise newException(IOError, "host did not prove knowledge of the pairing code — wrong code, expired code, or you are not talking to your Open Drive host. Nothing was trusted.")
  let ca = cl.request("GET", "/api/v1/pair/ca")
  if ca.status != 200: raise newException(IOError, "could not fetch CA")
  let caFp = pemToDerFp(ca.body)
  if info.caFp.len > 0 and caFp != info.caFp: raise newException(IOError, "CA fingerprint does not match the QR code — refusing")
  let (cs, done) = cl.jsonReq("POST", "/api/v1/pair/complete", %*{"nonce": nonce, "proof": hmacHex(info.secret, "od-pair-cli", nonce, fp), "name": deviceName})
  if cs != 200: raise newException(IOError, "pairing rejected: " & done{"error"}.getStr($done))
  result = Cfg(dir: cfgDir, host: info.host, port: info.port, email: done["user"]["email"].getStr(), deviceName: deviceName,
               deviceId: done["device_id"].getInt(), access: done["access_token"].getStr(), refresh: done["refresh_token"].getStr(), caFp: caFp)
  createDir(cfgDir)
  writeFile(result.path("ca.pem"), done["ca_pem"].getStr())
  writeFile(result.path("device.pem"), done["cert_pem"].getStr())
  writeFile(result.path("device.key"), done["key_pem"].getStr())
  setFilePermissions(result.path("device.key"), {fpUserRead, fpUserWrite})
  result.save()
  if installCaToOs: installCa(done["ca_pem"].getStr())
