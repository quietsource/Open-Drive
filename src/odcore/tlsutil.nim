## TLS policy. TLS 1.3 only, fixed suite order, hybrid PQ key exchange where the
## linked OpenSSL supports it. There is no configuration surface by design.
{.passL: "-lssl -lcrypto".}
import std/[net, asyncnet, openssl]
import ffi, util

const
  SSL_CTRL_SET_GROUPS_LIST = 92.cint
  SSL_CTRL_SET_MIN_PROTO_VERSION = 123.cint
  SSL_CTRL_SET_MAX_PROTO_VERSION = 124.cint
  TLS1_3_VERSION = 0x0304
  SSL_OP_NO_RENEGOTIATION = 1'i64 shl 30
  SSL_OP_NO_COMPRESSION = 1'i64 shl 17
  SSL_OP_CIPHER_SERVER_PREFERENCE = 1'i64 shl 22
  Suites* = "TLS_AES_256_GCM_SHA384:TLS_CHACHA20_POLY1305_SHA256:TLS_AES_128_GCM_SHA256"

proc sslCtxSetOptions(ctx: SslCtx, o: clong): clong {.importc: "SSL_CTX_set_options", cdecl.}
proc i2d_X509(x: pointer, p: ptr ptr byte): cint {.importc, cdecl.}
proc X509_free(x: pointer) {.importc, cdecl.}
proc SSL_get_version(s: SslPtr): cstring {.importc, cdecl.}
proc SSL_get_cipher_name(s: SslPtr): cstring {.importc: "SSL_get_cipher_name", cdecl.}
proc SSL_CTX_set_num_tickets(ctx: SslCtx, n: csize_t): cint {.importc, cdecl.}
proc SSL_load_client_CA_file(file: cstring): pointer {.importc, cdecl.}
proc SSL_CTX_set_client_CA_list(ctx: SslCtx, list: pointer) {.importc, cdecl.}
proc sslCtxSetSidCtx(ctx: SslCtx, c: cstring, n: cuint): cint {.importc: "SSL_CTX_set_session_id_context", cdecl.}
proc SSL_CTX_set_max_early_data(ctx: SslCtx, n: uint32): cint {.importc, cdecl.}

var pqEnabled* = false

proc harden(ctx: SslContext) =
  let c = ctx.context
  discard SSL_CTX_ctrl(c, SSL_CTRL_SET_MIN_PROTO_VERSION, TLS1_3_VERSION, nil)
  discard SSL_CTX_ctrl(c, SSL_CTRL_SET_MAX_PROTO_VERSION, TLS1_3_VERSION, nil)
  if SSL_CTX_set_ciphersuites(c, Suites) != 1: raise newException(OSError, "cannot set TLS suites")
  # hybrid post-quantum group first when available (OpenSSL >= 3.5 / oqs), else classical
  var g = "X25519MLKEM768:X25519:P-256"
  if SSL_CTX_ctrl(c, SSL_CTRL_SET_GROUPS_LIST, 0, cstring(g)) != 1:
    g = "X25519:P-256"
    discard SSL_CTX_ctrl(c, SSL_CTRL_SET_GROUPS_LIST, 0, cstring(g))
  else: pqEnabled = true
  discard sslCtxSetOptions(c, clong(SSL_OP_NO_RENEGOTIATION or SSL_OP_NO_COMPRESSION or SSL_OP_CIPHER_SERVER_PREFERENCE))
  discard SSL_CTX_set_max_early_data(c, 0)   # 0-RTT/early data is never accepted: replay safety
  discard SSL_CTX_set_num_tickets(c, 2)      # PSK resumption stays on
  discard sslCtxSetSidCtx(c, "opendrive", 9)   # required for resumption when client certs are requested

proc serverContext*(certFile, keyFile, caFile: string): SslContext =
  ## Requests (but does not require) a client certificate; if one is presented it MUST
  ## chain to the host CA or the handshake fails. Browsers simply present none.
  result = newContext(protSSLv23, CVerifyPeer, certFile, keyFile, caFile = caFile)
  harden(result)
  # Tell clients WHICH certificate authority we accept client certificates from. Without this list some browsers
  # (notably on Windows) offer every certificate installed on the PC and show a "select a certificate" dialog;
  # with it, a browser that holds no certificate from this host's CA is never asked.
  let names = SSL_load_client_CA_file(cstring(caFile))
  if names != nil: SSL_CTX_set_client_CA_list(result.context, names)

proc clientContext*(caFile: string, certFile = "", keyFile = ""): SslContext =
  ## Pinned context: the only trust root is the host CA.
  result = newContext(protSSLv23, CVerifyPeer, certFile, keyFile, caFile = caFile)
  harden(result)

proc peerCertFp*(s: AsyncSocket): string =
  let h = s.sslHandle
  if h == nil: return ""
  let x = SSL_get_peer_certificate(h)
  if x == nil: return ""
  defer: X509_free(cast[pointer](x))
  let n = i2d_X509(cast[pointer](x), nil)
  if n <= 0: return ""
  var buf = newString(n)
  var p = cast[ptr byte](addr buf[0])
  discard i2d_X509(cast[pointer](x), addr p)
  sha256Hex(buf)

proc tlsInfo*(s: AsyncSocket): string =
  let h = s.sslHandle
  if h == nil: "" else: $SSL_get_version(h) & " " & $SSL_get_cipher_name(h)

proc peerCertFpSync*(s: net.Socket): string =
  ## fingerprint (SHA-256 of DER) of the certificate the server presented on a blocking TLS socket
  let h = s.sslHandle
  if h == nil: return ""
  let x = SSL_get_peer_certificate(h)
  if x == nil: return ""
  defer: X509_free(cast[pointer](x))
  let n = i2d_X509(cast[pointer](x), nil)
  if n <= 0: return ""
  var buf = newString(n)
  var p = cast[ptr byte](addr buf[0])
  discard i2d_X509(cast[pointer](x), addr p)
  sha256Hex(buf)

proc unverifiedClientContext*(): SslContext =
  ## ONLY for the pairing handshake, where trust comes from the pairing secret's HMAC proof
  ## bound to the presented certificate, not from the TLS chain.
  result = newContext(protSSLv23, CVerifyNone)
  harden(result)
