// Upload queue: a few concurrent XHR uploads with progress. Folder uploads can be thousands of files, so the
// queue itself is plain (non-reactive) data; the UI only sees small summary numbers plus a short window of rows,
// refreshed a few times a second. Network errors retry automatically with back-off.
import { defineStore } from 'pinia'
import { markRaw } from 'vue'
import { encodePath } from '../lib/api'

const cookie = (n) => document.cookie.split('; ').find((c) => c.startsWith(n + '='))?.slice(n.length + 1) || ''
const WINDOW = 8, PARALLEL = 6, BACKOFF = [500, 1500, 4000, 12000]
let seq = 0, running = 0, all = [], timer = 0, clearTimer = 0
const listeners = new Set()

export const useUploads = defineStore('uploads', {
  state: () => ({ stats: { total: 0, queued: 0, uploading: 0, done: 0, failed: 0, loaded: 0, size: 0 }, view: [] }),
  getters: {
    active: (s) => s.stats.queued + s.stats.uploading,
    has: (s) => s.stats.total > 0,
    totals: (s) => ({ loaded: s.stats.loaded, size: s.stats.size }),
  },
  actions: {
    restore() { try { indexedDB.deleteDatabase('od-uploads') } catch { /* older versions kept a copy here; no longer used */ } },
    refresh() {
      if (timer) return
      timer = setTimeout(() => { timer = 0; this.recount() }, 150)
    },
    recount() {
      const st = { total: all.length, queued: 0, uploading: 0, done: 0, failed: 0, loaded: 0, size: 0 }
      const up = [], bad = [], wait = []
      for (const i of all) {
        st[i.status]++; st.size += i.size; st.loaded += i.status === 'done' ? i.size : i.loaded
        if (i.status === 'uploading') up.push(i); else if (i.status === 'failed') bad.push(i); else if (i.status === 'queued' && wait.length < WINDOW) wait.push(i)
      }
      this.stats = st
      this.view = [...up, ...bad.slice(0, WINDOW), ...wait].slice(0, WINDOW + 2).map((i) => ({ id: i.id, name: i.name, path: i.path, size: i.size, status: i.status, error: i.error, attempt: i.attempt, ref: i }))
    },
    enqueue(files, dir, owner = 0) { this.add(files, dir, owner) },
    add(files, dir, owner = 0) {
      clearTimeout(clearTimer)
      for (const f of files) {
        const rel = f.webkitRelativePath || f._rel || f.name
        const path = (dir === '/' ? '' : dir) + '/' + rel
        all.push(markRaw({ id: `${Date.now()}-${++seq}`, file: f, path, owner, name: rel, size: f.size, loaded: 0, status: 'queued', mtime: f.lastModified, attempt: 0, error: '' }))
      }
      this.pump(); this.recount()
    },
    pump() {
      while (running < PARALLEL) {
        const next = all.find((i) => i.status === 'queued' && !i.hold)
        if (!next) break
        this.run(next)
      }
    },
    run(it) {
      it.status = 'uploading'; it.loaded = 0; running++
      const xhr = new XMLHttpRequest()
      xhr.open('PUT', `/api/v1/file${encodePath(it.path)}${it.owner ? `?as=${it.owner}` : ''}`)
      xhr.setRequestHeader('X-OD-CSRF', cookie('od_csrf'))
      xhr.setRequestHeader('X-OD-Mtime', String(it.mtime || Date.now()))
      xhr.upload.onprogress = (e) => { it.loaded = e.loaded; this.refresh() }
      let ended = false
      const finish = (ok, msg, transient) => {
        if (ended) return; ended = true
        running--
        if (!ok && transient && it.attempt < BACKOFF.length) {
          // connection hiccup (not a refusal from the server): wait and try again by itself
          it.status = 'queued'; it.error = msg; it.hold = true; it.loaded = 0
          setTimeout(() => { it.hold = false; it.attempt++; this.pump(); this.refresh() }, BACKOFF[it.attempt])
        } else {
          it.status = ok ? 'done' : 'failed'; it.error = ok ? '' : msg; if (ok) { it.loaded = it.size; it.file = null }
          listeners.forEach((f) => f(it))
        }
        this.pump(); this.refresh()
        if (!all.some((i) => i.status === 'queued' || i.status === 'uploading')) this.scheduleClear()
      }
      const reason = () => { try { return JSON.parse(xhr.responseText).error } catch { return `HTTP ${xhr.status}` } }
      xhr.onload = () => finish(xhr.status < 300, xhr.status < 300 ? '' : reason(), xhr.status >= 500 || xhr.status === 429)
      xhr.onerror = () => finish(false, 'network error', true)
      xhr.ontimeout = () => finish(false, 'timed out', true)
      xhr.onabort = () => finish(false, 'cancelled', false)
      xhr.send(it.file)
    },
    scheduleClear() { clearTimeout(clearTimer); clearTimer = setTimeout(() => { if (!all.some((i) => i.status === 'failed')) this.clear() }, 4000) },
    retry(row) { const it = row.ref || row; it.status = 'queued'; it.attempt = 0; it.hold = false; it.error = ''; this.pump(); this.recount() },
    retryAll() { for (const i of all) if (i.status === 'failed') { i.status = 'queued'; i.attempt = 0; i.hold = false; i.error = '' } this.pump(); this.recount() },
    /** dismiss finished and failed rows (queued/uploading ones keep going) */
    clear() { all = all.filter((i) => i.status === 'queued' || i.status === 'uploading'); this.recount() },
    onDone(fn) { listeners.add(fn); return () => listeners.delete(fn) },
  },
})

// Folder drops: walk FileSystemEntry trees and tag each File with its relative path.
export async function filesFromDrop(dt) {
  const out = []
  const walk = async (entry, prefix) => {
    if (entry.isFile) { const f = await new Promise((r, j) => entry.file(r, j)); f._rel = prefix + f.name; out.push(f) }
    else if (entry.isDirectory) {
      const reader = entry.createReader()
      while (true) {
        const batch = await new Promise((r, j) => reader.readEntries(r, j))
        if (!batch.length) break
        for (const e of batch) await walk(e, prefix + entry.name + '/')
      }
    }
  }
  const entries = [...dt.items].map((i) => i.webkitGetAsEntry?.()).filter(Boolean)
  if (entries.length) for (const e of entries) await walk(e, '')
  else out.push(...dt.files)
  return out
}
