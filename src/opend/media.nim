## Open Media: a personal media server inside Open Drive (movies, TV shows, music, photos).
##
## Files are never copied or imported: the library is simply the media files already inside the person's own
## Open Drive folders. The server side stays small:
##   GET  /api/v1/media/library    every media file (video / audio / image / subtitle) in the person's drive
##   GET  /api/v1/media/state      watch progress, favourites and library preferences
##   POST /api/v1/media/progress   save progress / watched / favourite for one file
##   POST /api/v1/media/prefs      save library preferences (which folders belong to which library, ...)
##   GET  /api/v1/media/thumb      poster / frame / cover-art / photo thumbnail (needs ffmpeg; cached)
##   GET|POST /api/v1/media/convert, GET /api/v1/media/stream
##                                 make a browser-playable MP4 copy of a video the browser cannot play (needs ffmpeg)
## Streaming the originals uses the normal file endpoint, which already answers HTTP Range requests (seeking).
## Titles, seasons, albums and so on are worked out in the web app from file and folder names.
import std/[asyncdispatch, json, os, osproc, strutils, tables, sets]
import ../odcore/[sqlite, util, tree, ffi]
import http, state, auth, files

const
  VideoExt = @["mp4", "m4v", "mkv", "webm", "mov", "avi", "wmv", "flv", "mpg", "mpeg", "ts", "m2ts", "ogv", "3gp"]
  AudioExt = @["mp3", "m4a", "aac", "flac", "wav", "ogg", "oga", "opus", "wma", "aiff", "aif"]
  ImageExt = @["jpg", "jpeg", "png", "gif", "webp", "avif", "bmp"]
  SubExt = @["srt", "vtt"]
  MaxItems = 50000

var
  indexed = initHashSet[int64]()          # people whose whole library was indexed since this daemon started
  thumbBusy = initHashSet[string]()
  convBusy = initHashSet[string]()
  convError = initTable[string, string]()
  ffActive = 0                            # thumbnail jobs running right now
  convRunning = 0                         # conversions running right now

proc extOf(name: string): string =
  let i = name.rfind('.')
  if i < 0: "" else: name[i + 1 .. ^1].toLowerAscii

proc extSql(): string =
  var parts: seq[string]
  for list in [VideoExt, AudioExt, ImageExt, SubExt]:
    for e in list: parts.add "path_ci LIKE '%." & e & "'"
  "(" & parts.join(" OR ") & ")"

proc num(n: JsonNode): int64 =
  if n == nil: return 0
  case n.kind
  of JInt: result = n.getBiggestInt()
  of JFloat: result = int64(n.getFloat())
  else: result = 0
  result = max(0'i64, min(result, 100_000_000'i64))

proc cacheDir(): string =
  result = app.cfg.root / "media-cache"
  createDir(result)

proc ffmpegExe(): string = findExe("ffmpeg")

# ---- library -----------------------------------------------------------------------------------------
proc handleLibrary(r: Request) {.async.} =
  authenticate(r)
  let me = r.session.user
  try:
    discard liveRoot(app.db, me.id)
    if r.query.getOrDefault("refresh") == "1" or me.id notin indexed:
      discard app.db.reindexDir(me.id, "/", true)      # picks up files copied straight into the folder on the host
      indexed.incl me.id
  except TreeError as e: raise httpErr(e.code, e.msg)
  var items = newJArray()
  let rows = app.db.query("SELECT path,size,mtime FROM nodes WHERE owner=? AND kind='file' AND deleted=0 " &
    "AND path NOT LIKE '/.opendrive/%' AND path NOT LIKE '/.conflicts/%' AND " & extSql() & " ORDER BY path_ci LIMIT " & $(MaxItems + 1), pi me.id)
  var truncated = false
  for row in rows:
    if items.len >= MaxItems: truncated = true; break
    items.add %*{"path": row[0], "size": parseBiggestInt(row[1]), "mtime": parseBiggestInt(row[2]) div 1_000_000_000}
  await r.respondJson(200, $(%*{"items": items, "truncated": truncated, "ffmpeg": ffmpegExe().len > 0}))

# ---- progress, favourites, preferences ----------------------------------------------------------------
proc handleState(r: Request) {.async.} =
  authenticate(r)
  let me = r.session.user
  var arr = newJArray()
  for row in app.db.query("SELECT path,pos,dur,watched,fav,updated FROM media_state WHERE user_id=? ORDER BY updated DESC LIMIT 50000", pi me.id):
    arr.add %*{"path": row[0], "pos": parseBiggestInt(row[1]), "dur": parseBiggestInt(row[2]),
               "watched": row[3] == "1", "fav": row[4] == "1", "updated": parseBiggestInt(row[5])}
  var prefs = newJObject()
  let p = app.db.one("SELECT json FROM media_prefs WHERE user_id=?", pi me.id)
  if p.len > 0:
    try: prefs = parseJson(p[0])
    except CatchableError: discard
  await r.respondJson(200, $(%*{"progress": arr, "prefs": prefs}))

proc handleProgress(r: Request) {.async.} =
  authenticate(r)
  let me = r.session.user
  if r.meth != "POST": raise httpErr(405, "method not allowed")
  let b = await parseJsonBody(r)
  var path: string
  try: path = cleanPath(b.getOrDefault("path").getStr())
  except ValueError: raise httpErr(400, "invalid path")
  if path == "/" or path.len > 4096: raise httpErr(400, "invalid path")
  if b.getOrDefault("remove").getBool(false):
    app.db.exec("DELETE FROM media_state WHERE user_id=? AND path=?", pi me.id, ps path)
  else:
    app.db.exec("INSERT OR IGNORE INTO media_state(user_id,path) VALUES(?,?)", pi me.id, ps path)
    if b.hasKey("pos"): app.db.exec("UPDATE media_state SET pos=? WHERE user_id=? AND path=?", pi num(b["pos"]), pi me.id, ps path)
    if b.hasKey("dur"): app.db.exec("UPDATE media_state SET dur=? WHERE user_id=? AND path=?", pi num(b["dur"]), pi me.id, ps path)
    if b.hasKey("watched"): app.db.exec("UPDATE media_state SET watched=? WHERE user_id=? AND path=?", pi(if b["watched"].getBool(): 1 else: 0), pi me.id, ps path)
    if b.hasKey("fav"): app.db.exec("UPDATE media_state SET fav=? WHERE user_id=? AND path=?", pi(if b["fav"].getBool(): 1 else: 0), pi me.id, ps path)
    app.db.exec("UPDATE media_state SET updated=? WHERE user_id=? AND path=?", pi nowSec(), pi me.id, ps path)
  await r.respondJson(200, "{\"ok\":true}")

proc handlePrefs(r: Request) {.async.} =
  authenticate(r)
  let me = r.session.user
  if r.meth notin ["POST", "PUT"]: raise httpErr(405, "method not allowed")
  let b = await parseJsonBody(r)
  let s = $b
  if s.len > 16384: raise httpErr(413, "preferences too large")
  app.db.exec("INSERT INTO media_prefs(user_id,json) VALUES(?,?) ON CONFLICT(user_id) DO UPDATE SET json=excluded.json", pi me.id, ps s)
  await r.respondJson(200, "{\"ok\":true}")

# ---- ffmpeg helpers (thumbnails, browser-friendly copies) -------------------------------------------------
proc runTool(exe: string, args: seq[string], maxSec: int): Future[bool] {.async.} =
  ## Runs a helper program without blocking the server. Callers pass `-loglevel quiet` so no pipe can fill up.
  var p: Process
  try: p = startProcess(exe, args = args, options = {poStdErrToStdOut})
  except CatchableError: return false
  var waited = 0
  while p.running():
    await sleepAsync(150)
    waited += 150
    if waited > maxSec * 1000:
      p.kill()
      break
  let code = p.waitForExit()
  p.close()
  code == 0

proc nodeFor(r: Request, rawPath: string): tuple[acc: Access, n: Node, disk: string] =
  let acc = resolve(r, rawPath, false)           # also honours ?as=<owner> for files shared with the caller
  var n: Node
  var root: string
  try:
    root = liveRoot(app.db, acc.owner)
    let (ok, nn) = app.db.ensureFresh(acc.owner, acc.path)
    if not ok: raise httpErr(404, "not found")
    n = nn
    if n.kind != "file": raise httpErr(400, "not a file")
    result = (acc, n, diskPath(root, n.path))
  except TreeError as e: raise httpErr(e.code, e.msg)

proc cacheKey(acc: Access, n: Node): string =
  sha256Hex($acc.owner & ":" & acc.path & ":" & $n.mtime & ":" & $n.size)[0 ..< 32]

proc handleThumb(r: Request) {.async.} =
  let (acc, n, disk) = nodeFor(r, r.query.getOrDefault("path"))
  let e = extOf(n.name)
  let isVideo = e in VideoExt
  let isAudio = e in AudioExt
  let isImage = e in ImageExt
  if not (isVideo or isAudio or isImage): raise httpErr(404, "no thumbnail for this file")
  let exe = ffmpegExe()
  if exe.len == 0: raise httpErr(404, "ffmpeg is not installed on this host")
  let key = cacheKey(acc, n)
  let dir = cacheDir()
  let jpg = dir / (key & ".jpg")
  let none = dir / (key & ".none")
  if not fileExists(jpg):
    if fileExists(none): raise httpErr(404, "no thumbnail for this file")
    if key in thumbBusy:
      var waited = 0
      while key in thumbBusy and waited < 90_000:
        await sleepAsync(100); waited += 100
    elif not fileExists(jpg):
      thumbBusy.incl key
      try:
        while ffActive >= 2: await sleepAsync(100)
        inc ffActive
        try:
          let part = dir / (key & ".part.jpg")
          proc attempt(seek: string): Future[bool] {.async.} =
            removeFile(part)
            var args = @["-nostdin", "-hide_banner", "-loglevel", "quiet", "-y"]
            if isVideo: args.add @["-ss", seek]
            args.add @["-i", disk]
            if isAudio: args.add "-an"
            args.add @["-frames:v", "1", "-vf", "scale=480:-2", "-q:v", "4", part]
            result = (await runTool(exe, args, 120)) and fileExists(part)
          var ok = await attempt(if isVideo: "8" else: "0")
          if not ok and isVideo: ok = await attempt("0")     # clips shorter than the seek point
          if ok: moveFile(part, jpg)
          else:
            removeFile(part)
            writeFile(none, "")                               # do not try this file again until it changes
        finally: dec ffActive
      finally: thumbBusy.excl key
  if not fileExists(jpg): raise httpErr(404, "no thumbnail for this file")
  await serveDisk(r, Node(name: "thumb.jpg", mime: "image/jpeg"), jpg)

proc runConvert(exe, disk, mp4, key: string) {.async.} =
  try:
    while convRunning >= 1: await sleepAsync(1000)      # one conversion at a time keeps the host responsive
    inc convRunning
    try:
      var codec = ""
      let probe = findExe("ffprobe")
      if probe.len > 0:
        try:
          codec = execProcess(probe, args = ["-v", "error", "-select_streams", "v:0", "-show_entries", "stream=codec_name",
                                             "-of", "csv=p=0", disk], options = {poStdErrToStdOut}).strip()
        except CatchableError: discard
      let part = mp4 & ".part.mp4"
      removeFile(part)
      var args = @["-nostdin", "-hide_banner", "-loglevel", "quiet", "-y", "-i", disk, "-map", "0:v:0", "-map", "0:a:0?"]
      if codec == "h264": args.add @["-c:v", "copy"]         # already H.264: only re-wrap it (fast)
      else: args.add @["-c:v", "libx264", "-preset", "veryfast", "-crf", "23", "-pix_fmt", "yuv420p"]
      args.add @["-c:a", "aac", "-b:a", "160k", "-movflags", "+faststart", part]
      if (await runTool(exe, args, 6 * 3600)) and fileExists(part):
        moveFile(part, mp4)
      else:
        removeFile(part)
        convError[key] = "The conversion failed. The file may be damaged or use a format ffmpeg cannot read."
    finally: dec convRunning
  except CatchableError as e:
    convError[key] = e.msg
  convBusy.excl key

proc convertState(key: string): string =
  if fileExists(cacheDir() / (key & ".mp4")): "done"
  elif key in convBusy: "running"
  elif convError.hasKey(key): "error"
  else: "none"

proc handleConvert(r: Request) {.async.} =
  var rawPath = r.query.getOrDefault("path")
  if r.meth == "POST":
    authenticate(r)
    let b = await parseJsonBody(r)
    rawPath = b.getOrDefault("path").getStr()
  let (acc, n, disk) = nodeFor(r, rawPath)
  if extOf(n.name) notin VideoExt: raise httpErr(400, "only videos can be converted")
  let key = cacheKey(acc, n)
  var st = convertState(key)
  if r.meth == "POST" and st in ["none", "error"]:
    let exe = ffmpegExe()
    if exe.len == 0: raise httpErr(501, "ffmpeg is not installed on this host, so this video cannot be converted")
    convError.del key
    convBusy.incl key
    asyncCheck runConvert(exe, disk, cacheDir() / (key & ".mp4"), key)
    st = "running"
  await r.respondJson(200, $(%*{"state": st, "error": convError.getOrDefault(key, "")}))

proc handleStream(r: Request) {.async.} =
  let (acc, n, _) = nodeFor(r, r.query.getOrDefault("path"))
  let mp4 = cacheDir() / (cacheKey(acc, n) & ".mp4")
  if not fileExists(mp4): raise httpErr(404, "no converted copy yet")
  await serveDisk(r, Node(name: changeFileExt(n.name, "mp4"), mime: "video/mp4"), mp4)

proc handleMedia*(r: Request, sub: string) {.async.} =
  case sub
  of "library": await handleLibrary(r)
  of "state": await handleState(r)
  of "progress": await handleProgress(r)
  of "prefs": await handlePrefs(r)
  of "thumb": await handleThumb(r)
  of "convert": await handleConvert(r)
  of "stream": await handleStream(r)
  else: raise httpErr(404, "not found")
