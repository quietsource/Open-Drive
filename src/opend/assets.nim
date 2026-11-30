## The compiled Vue SPA is embedded in the binary (no web server, no Node at runtime).
## web/dist.bin is produced by tools/pack_assets.py: repeated records
##   path \n mime \n rawLen \n gzLen \n <raw bytes> <gzip bytes>
import std/[tables, strutils]

const blob = staticRead("../../web/dist.bin")

type Asset* = object
  mime*, raw*, gz*: string

proc loadAssets*(): Table[string, Asset] =
  var i = 0
  proc line(): string =
    let e = blob.find('\n', i)
    result = blob[i ..< e]; i = e + 1
  while i < blob.len:
    let path = line(); let mime = line()
    let rl = parseInt(line()); let gl = parseInt(line())
    result[path] = Asset(mime: mime, raw: blob[i ..< i + rl], gz: blob[i + rl ..< i + rl + gl])
    i += rl + gl
