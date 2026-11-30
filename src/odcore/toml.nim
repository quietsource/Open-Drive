## Tiny TOML subset: [section], key = "string" | int | true/false, # comments.
import std/[strutils, tables]
type Toml* = Table[string, string]   # "section.key" -> raw value (unquoted)

proc parseToml*(text: string): Toml =
  var sec = ""
  for raw in text.splitLines():
    var line = raw.strip()
    if line.len == 0 or line[0] == '#': continue
    if line[0] == '[' and line[^1] == ']':
      sec = line[1 ..< ^1].strip(); continue
    let eq = line.find('=')
    if eq < 0: continue
    let k = line[0 ..< eq].strip()
    var v = line[eq+1 .. ^1].strip()
    if v.len > 0 and v[0] == '"':
      let e = v.find('"', 1)
      v = if e > 0: v[1 ..< e] else: v[1 .. ^1]
    else:
      let h = v.find('#')
      if h >= 0: v = v[0 ..< h].strip()
    result[(if sec.len > 0: sec & "." else: "") & k] = v

proc getStr*(t: Toml, k, d: string): string = t.getOrDefault(k, d)
proc getInt*(t: Toml, k: string, d: int): int =
  try: parseInt(t.getOrDefault(k, $d)) except ValueError: d
proc getBool*(t: Toml, k: string, d: bool): bool =
  let v = t.getOrDefault(k, "")
  if v == "true": true elif v == "false": false else: d
