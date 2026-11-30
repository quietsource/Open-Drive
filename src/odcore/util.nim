import std/[strutils, times, unicode, os, base64]

proc nowSec*(): int64 = getTime().toUnix()
proc nowNs*(): int64 =
  let t = getTime()
  t.toUnix() * 1_000_000_000'i64 + int64(t.nanosecond)

const B32 = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"
proc b32encode*(s: string): string =
  var buf = 0'u64
  var bits = 0
  for c in s:
    buf = (buf shl 8) or uint64(ord(c))
    bits += 8
    while bits >= 5:
      result.add B32[int((buf shr (bits - 5)) and 31)]
      bits -= 5
  if bits > 0: result.add B32[int((buf shl (5 - bits)) and 31)]

proc b32decode*(s: string): string =
  var buf = 0'u64
  var bits = 0
  for c in s.toUpperAscii:
    let i = B32.find(c)
    if i < 0: continue
    buf = (buf shl 5) or uint64(i)
    bits += 5
    if bits >= 8:
      result.add chr(int((buf shr (bits - 8)) and 255))
      bits -= 8

proc b64url*(s: string): string = base64.encode(s).replace('+', '-').replace('/', '_').replace("=", "")

proc hexToBytes*(h: string): string =
  result = newString(h.len div 2)
  for i in 0 ..< result.len:
    result[i] = chr(parseHexInt(h[2*i .. 2*i+1]))

proc isHex*(s: string): bool =
  for c in s:
    if c notin HexDigits: return false
  s.len > 0

proc foldCase*(s: string): string =
  ## case-folded form used for the case-insensitive index (bytes stored exact)
  s.toLower()

# ---- path handling ----------------------------------------------------------
proc cleanPath*(p: string): string =
  ## Canonical tree path: leading '/', no trailing '/', no '.'/'..'/NUL segments.
  ## Raises ValueError on traversal attempts. Length is bounded only by the OS.
  var parts: seq[string]
  for seg in p.split('/'):
    if seg.len == 0 or seg == ".": continue
    if seg == ".." or '\0' in seg: raise newException(ValueError, "bad path")
    parts.add seg
  "/" & parts.join("/")

proc parentOf*(p: string): string =
  if p == "/": return "/"
  let i = p.rfind('/')
  if i <= 0: "/" else: p[0 ..< i]

proc baseName*(p: string): string =
  if p == "/": return ""
  p[p.rfind('/') + 1 .. ^1]

proc urlDecode*(s: string): string =
  var i = 0
  while i < s.len:
    if s[i] == '%' and i + 2 < s.len + 0 and i + 2 <= s.len - 1 + 0:
      try:
        result.add chr(parseHexInt(s[i+1 .. i+2])); i += 3; continue
      except ValueError: discard
    elif s[i] == '+': result.add ' '; inc i; continue
    result.add s[i]; inc i

proc pathDecode*(s: string): string =
  ## like urlDecode but '+' stays '+'
  var i = 0
  while i < s.len:
    if s[i] == '%' and i + 2 <= s.len - 1:
      try:
        result.add chr(parseHexInt(s[i+1 .. i+2])); i += 3; continue
      except ValueError: discard
    result.add s[i]; inc i

proc urlEncodePath*(s: string): string =
  for c in s:
    if c in {'a'..'z', 'A'..'Z', '0'..'9', '-', '_', '.', '~', '/'}: result.add c
    else: result.add '%' & toHex(ord(c), 2)

proc jsonEsc*(s: string): string =
  result = "\""
  for c in s:
    case c
    of '"': result.add "\\\""
    of '\\': result.add "\\\\"
    of '\n': result.add "\\n"
    of '\r': result.add "\\r"
    of '\t': result.add "\\t"
    of '\0'..'\x08', '\x0b', '\x0c', '\x0e'..'\x1f': result.add "\\u00" & toHex(ord(c), 2).toLowerAscii
    else: result.add c
  result.add '"'

const JunkNames = [".DS_Store", ".Spotlight-V100", ".Trashes", ".fseventsd", ".TemporaryItems", ".apdisk", ".DocumentRevisions-V100",
                   ".VolumeIcon.icns", "Thumbs.db", "desktop.ini", "$RECYCLE.BIN", "System Volume Information", ".localized"]
proc isJunkName*(name: string): bool =
  ## operating-system droppings (Finder/Spotlight/Explorer metadata) that are not the user's files
  name in JunkNames or name.startsWith("._")
