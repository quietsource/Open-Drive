## Thin FFI over system libcrypto / libargon2. Everything crypto-related that is
## not TLS itself goes through here.
{.passL: "-lcrypto -largon2".}

type Sha256* = object
  ctx: pointer

proc EVP_MD_CTX_new(): pointer {.importc, cdecl.}
proc EVP_MD_CTX_free(c: pointer) {.importc, cdecl.}
proc EVP_sha256(): pointer {.importc, cdecl.}
proc EVP_sha1(): pointer {.importc, cdecl.}
proc EVP_DigestInit_ex(c, md, impl: pointer): cint {.importc, cdecl.}
proc EVP_DigestUpdate(c: pointer, d: pointer, n: csize_t): cint {.importc, cdecl.}
proc EVP_DigestFinal_ex(c: pointer, md: ptr byte, s: ptr cuint): cint {.importc, cdecl.}
proc HMAC(md: pointer, key: pointer, klen: cint, d: pointer, n: csize_t,
          o: ptr byte, ol: ptr cuint): pointer {.importc, cdecl.}
proc RAND_bytes(buf: ptr byte, n: cint): cint {.importc, cdecl.}
proc CRYPTO_memcmp(a, b: pointer, n: csize_t): cint {.importc, cdecl.}
proc argon2id_hash_encoded(t, m, p: uint32, pwd: pointer, pwdlen: csize_t,
    salt: pointer, saltlen: csize_t, hashlen: csize_t, enc: cstring,
    enclen: csize_t): cint {.importc, cdecl.}
proc argon2id_verify(enc: cstring, pwd: pointer, pwdlen: csize_t): cint {.importc, cdecl.}

const HexChars = "0123456789abcdef"

proc toHex*(b: openArray[byte]): string =
  result = newStringOfCap(b.len * 2)
  for x in b:
    result.add HexChars[int(x shr 4)]
    result.add HexChars[int(x and 15)]

proc initSha256*(): Sha256 =
  result.ctx = EVP_MD_CTX_new()
  discard EVP_DigestInit_ex(result.ctx, EVP_sha256(), nil)

proc update*(s: var Sha256, p: pointer, n: int) =
  if n > 0: discard EVP_DigestUpdate(s.ctx, p, csize_t(n))

proc update*(s: var Sha256, str: string) =
  if str.len > 0: s.update(unsafeAddr str[0], str.len)

proc final*(s: var Sha256): array[32, byte] =
  var n: cuint
  discard EVP_DigestFinal_ex(s.ctx, addr result[0], addr n)
  EVP_MD_CTX_free(s.ctx)
  s.ctx = nil

proc sha256*(p: pointer, n: int): array[32, byte] =
  var s = initSha256()
  s.update(p, n)
  s.final()

proc sha256Hex*(str: string): string =
  var s = initSha256()
  s.update(str)
  toHex(s.final())

proc sha256Hex*(buf: openArray[byte]): string =
  if buf.len == 0: return sha256Hex("")
  toHex(sha256(unsafeAddr buf[0], buf.len))

proc hmacSha256*(key, msg: string): array[32, byte] =
  var n: cuint
  discard HMAC(EVP_sha256(), (if key.len > 0: unsafeAddr key[0] else: nil), cint(key.len),
               (if msg.len > 0: unsafeAddr msg[0] else: nil), csize_t(msg.len), addr result[0], addr n)

proc hmacSha1*(key, msg: string): array[20, byte] =
  var n: cuint
  discard HMAC(EVP_sha1(), (if key.len > 0: unsafeAddr key[0] else: nil), cint(key.len),
               (if msg.len > 0: unsafeAddr msg[0] else: nil), csize_t(msg.len), addr result[0], addr n)

proc randomBytes*(n: int): string =
  result = newString(n)
  if n > 0 and RAND_bytes(cast[ptr byte](addr result[0]), cint(n)) != 1:
    raise newException(OSError, "RAND_bytes failed")

proc randomHex*(n: int): string =
  let r = randomBytes(n)
  toHex(cast[seq[byte]](r))

proc ctEq*(a, b: string): bool =
  ## constant-time equality for secrets
  if a.len != b.len: return false
  if a.len == 0: return true
  CRYPTO_memcmp(unsafeAddr a[0], unsafeAddr b[0], csize_t(a.len)) == 0

# ---- Argon2id (identity.passwords). Parameters: t=3, m=64 MiB, p=1 ----------
proc hashPassword*(pw: string): string =
  let salt = randomBytes(16)
  var buf = newString(256)
  let rc = argon2id_hash_encoded(3, 65536, 1, unsafeAddr pw[0], csize_t(pw.len),
                                 unsafeAddr salt[0], 16, 32, cstring(buf), 256)
  if rc != 0: raise newException(ValueError, "argon2 failed: " & $rc)
  result = $cstring(buf)

proc verifyPassword*(encoded, pw: string): bool =
  if encoded.len == 0 or pw.len == 0: return false
  argon2id_verify(cstring(encoded), unsafeAddr pw[0], csize_t(pw.len)) == 0
