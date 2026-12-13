import sqlite

const SchemaVersion* = 2     # 2: files live as plain files in library folders (v1 block-store instances are not migrated)
const Schema = """
CREATE TABLE IF NOT EXISTS meta(k TEXT PRIMARY KEY, v TEXT);
CREATE TABLE IF NOT EXISTS users(
  id INTEGER PRIMARY KEY, email TEXT NOT NULL UNIQUE COLLATE NOCASE,
  role TEXT NOT NULL CHECK(role IN ('owner','admin','member','guest')),
  state TEXT NOT NULL CHECK(state IN ('invited','active','disabled')),
  pwhash TEXT, totp_secret TEXT, totp_enabled INTEGER NOT NULL DEFAULT 0,
  case_sensitive INTEGER NOT NULL DEFAULT 0, prefs TEXT NOT NULL DEFAULT '{}', root TEXT NOT NULL DEFAULT '',
  created INTEGER NOT NULL, last_login INTEGER NOT NULL DEFAULT 0);
CREATE TABLE IF NOT EXISTS invites(
  id INTEGER PRIMARY KEY, user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  code_hash TEXT NOT NULL UNIQUE, expires INTEGER NOT NULL, used INTEGER NOT NULL DEFAULT 0);
CREATE TABLE IF NOT EXISTS devices(
  id INTEGER PRIMARY KEY, user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  name TEXT NOT NULL, cert_fp TEXT NOT NULL UNIQUE, created INTEGER NOT NULL,
  revoked INTEGER NOT NULL DEFAULT 0, last_seen INTEGER NOT NULL DEFAULT 0);
CREATE TABLE IF NOT EXISTS sessions(
  id INTEGER PRIMARY KEY, user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  kind TEXT NOT NULL, token_hash TEXT NOT NULL UNIQUE, refresh_hash TEXT UNIQUE,
  device_id INTEGER, csrf TEXT, created INTEGER NOT NULL, expires INTEGER NOT NULL,
  refresh_expires INTEGER NOT NULL DEFAULT 0, ip TEXT NOT NULL DEFAULT '');
CREATE TABLE IF NOT EXISTS pair_tokens(
  id INTEGER PRIMARY KEY, user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  secret TEXT NOT NULL, expires INTEGER NOT NULL, used INTEGER NOT NULL DEFAULT 0,
  attempts INTEGER NOT NULL DEFAULT 0);
CREATE TABLE IF NOT EXISTS nodes(
  id INTEGER PRIMARY KEY, owner INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  path TEXT NOT NULL, path_ci TEXT NOT NULL, parent TEXT NOT NULL, name TEXT NOT NULL,
  kind TEXT NOT NULL CHECK(kind IN ('file','dir','symlink')),
  size INTEGER NOT NULL DEFAULT 0, mtime INTEGER NOT NULL DEFAULT 0, birthtime INTEGER NOT NULL DEFAULT 0,
  mode INTEGER NOT NULL DEFAULT 420, xattrs TEXT NOT NULL DEFAULT '{}', link TEXT NOT NULL DEFAULT '',
  hardlink INTEGER NOT NULL DEFAULT 0, manifest TEXT NOT NULL DEFAULT '', mime TEXT NOT NULL DEFAULT '',
  rev INTEGER NOT NULL DEFAULT 1, vv TEXT NOT NULL DEFAULT '{}', device INTEGER NOT NULL DEFAULT 0,
  deleted INTEGER NOT NULL DEFAULT 0, deleted_at INTEGER NOT NULL DEFAULT 0, conflict_of INTEGER NOT NULL DEFAULT 0,
  chash TEXT NOT NULL DEFAULT '', manifest_key TEXT NOT NULL DEFAULT '', trash TEXT NOT NULL DEFAULT '', ino INTEGER NOT NULL DEFAULT 0,
  UNIQUE(owner, path, deleted_at));
CREATE INDEX IF NOT EXISTS nodes_parent ON nodes(owner, parent, deleted);
CREATE INDEX IF NOT EXISTS nodes_ci ON nodes(owner, path_ci);
CREATE INDEX IF NOT EXISTS nodes_conflict ON nodes(owner, conflict_of) WHERE conflict_of != 0;
CREATE TABLE IF NOT EXISTS versions(
  id INTEGER PRIMARY KEY, owner INTEGER NOT NULL, path TEXT NOT NULL, rev INTEGER NOT NULL,
  manifest TEXT NOT NULL DEFAULT '', store TEXT NOT NULL DEFAULT '', size INTEGER NOT NULL, mtime INTEGER NOT NULL, ts INTEGER NOT NULL, reason TEXT NOT NULL);
CREATE INDEX IF NOT EXISTS versions_path ON versions(owner, path);
CREATE TABLE IF NOT EXISTS changes(
  seq INTEGER PRIMARY KEY AUTOINCREMENT, owner INTEGER NOT NULL, path TEXT NOT NULL,
  op TEXT NOT NULL, rev INTEGER NOT NULL DEFAULT 0, ts INTEGER NOT NULL, device INTEGER NOT NULL DEFAULT 0, aux TEXT NOT NULL DEFAULT '');
CREATE INDEX IF NOT EXISTS changes_owner ON changes(owner, seq);
CREATE TABLE IF NOT EXISTS chunks(
  hash TEXT NOT NULL, node INTEGER NOT NULL REFERENCES nodes(id) ON DELETE CASCADE, off INTEGER NOT NULL, len INTEGER NOT NULL);
CREATE INDEX IF NOT EXISTS chunks_hash ON chunks(hash);
CREATE INDEX IF NOT EXISTS chunks_node ON chunks(node);
CREATE TABLE IF NOT EXISTS shares(
  id INTEGER PRIMARY KEY, owner INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  path TEXT NOT NULL, grantee INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  perm TEXT NOT NULL CHECK(perm IN ('read','write')), created INTEGER NOT NULL,
  UNIQUE(owner, path, grantee));
CREATE TABLE IF NOT EXISTS media_state(
  user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  path TEXT NOT NULL, pos INTEGER NOT NULL DEFAULT 0, dur INTEGER NOT NULL DEFAULT 0,
  watched INTEGER NOT NULL DEFAULT 0, fav INTEGER NOT NULL DEFAULT 0, updated INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY(user_id, path));
CREATE TABLE IF NOT EXISTS media_prefs(
  user_id INTEGER PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE, json TEXT NOT NULL DEFAULT '{}')
"""

proc migrate*(db: Db): bool =
  ## returns true when FTS5 is available
  db.exec("PRAGMA journal_mode=WAL")
  db.exec("CREATE TABLE IF NOT EXISTS meta(k TEXT PRIMARY KEY, v TEXT)")
  let have = db.one("SELECT v FROM meta WHERE k='schema'")
  if have.len > 0 and have[0] != $SchemaVersion:
    raise newException(DbError, "this index was created by an incompatible Open Drive version (schema " & have[0] &
      ", need " & $SchemaVersion & "). Version 1 stored files as opaque chunks and is not migrated; start with a fresh storage root.")
  db.exec("PRAGMA synchronous=NORMAL")
  db.exec("PRAGMA foreign_keys=ON")
  db.exec("DROP TABLE IF EXISTS app_passwords")   # removed: WebDAV/desktop/Android sign in with the account password
  db.execScript(Schema)
  db.exec("INSERT OR IGNORE INTO meta(k,v) VALUES('schema', ?)", ps $SchemaVersion)
  try:
    db.exec("CREATE VIRTUAL TABLE IF NOT EXISTS fts USING fts5(body, tokenize='unicode61')")
    result = true
  except DbError: result = false
