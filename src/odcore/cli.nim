import std/[os, strutils, tables]

proc parseCli*(valueOpts: openArray[string]): (seq[string], Table[string, string]) =
  ## `--opt value`, `--opt=value` and bare `--flag`; everything else is a positional argument
  let ps = commandLineParams()
  var i = 0
  while i < ps.len:
    let a = ps[i]
    if a.startsWith("--") and a.len > 2:
      let eq = a.find('=')
      if eq > 0: result[1][a[2 ..< eq]] = a[eq+1 .. ^1]
      elif a[2 .. ^1] in valueOpts and i + 1 < ps.len: result[1][a[2 .. ^1]] = ps[i+1]; inc i
      else: result[1][a[2 .. ^1]] = ""
    else: result[0].add a
    inc i
