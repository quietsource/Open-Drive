// Upload queue: concurrent XHR uploads with progress; queued files are persisted to IndexedDB so
// a reload (or a flaky connection) does not lose them — the "background upload queue".
import { defineStore } from 'pinia'
import { encodePath } from '../lib/api'

const DB = 'od-uploads'
const idb = () => new Promise((res, rej) => { const r = indexedDB.open(DB, 1); r.onupgradeneeded = () => r.result.createObjectStore('q', { keyPath: 'id' }); r.onsuccess = () => res(r.result); r.onerror = () => rej(r.error) })
const tx = async (mode, fn) => { try { const db = await idb(); return await new Promise((res, rej) => { const t = db.transaction('q', mode); const out = fn(t.objectStore('q')); t.oncomplete = () => res(out?.result); t.onerror = () => rej(t.error) }) } catch { return undefined } }
const cookie = (n) => document.cookie.split('; ').find((c) => c.startsWith(n + '='))?.slice(n.length + 1) || ''
let seq = 0

export const useUploads = defineStore('uploads', {
  state: () => ({ items: [], running: 0, listeners: [] }),
  getters: {
    active: (s) => s.items.filter((i) => i.status === 'queued' || i.status === 'uploading').length,
    totals: (s) => ({ loaded: s.items.reduce((a, i) => a + i.loaded, 0), size: s.items.reduce((a, i) => a + i.size, 0) }),
  },
  actions: {
    async restore() {
      const rows = (await tx('readonly', (st) => st.getAll())) || []
      for (const r of rows) this.items.push({ id: r.id, file: r.blob, path: r.path, owner: r.owner, name: r.path.split('/').pop(), size: r.blob.size, loaded: 0, status: 'queued', mtime: r.mtime })
      this.pump()
    },
    add(files, dir, owner = 0) {
      for (const f of files) {
        const rel = f.webkitRelativePath || f._rel || f.name
        const path = (dir === '/' ? '' : dir) + '/' + rel
        const it = { id: `${Date.now()}-${++seq}`, file: f, path, owner, name: rel, size: f.size, loaded: 0, status: 'queued', mtime: f.lastModified }
        this.items.push(it)
        tx('readwrite', (st) => st.put({ id: it.id, blob: f, path, owner, mtime: it.mtime }))
      }
      this.pump()
    },
    pump() {
      while (this.running < 3) {
        const next = this.items.find((i) => i.status === 'queued')
        if (!next) break
        this.run(next)
      }
    },
    run(it) {
      it.status = 'uploading'; this.running++
      const xhr = new XMLHttpRequest()
      xhr.open('PUT', `/api/v1/file${encodePath(it.path)}${it.owner ? `?as=${it.owner}` : ''}`)
      xhr.setRequestHeader('X-OD-CSRF', cookie('od_csrf'))
      xhr.setRequestHeader('X-OD-Mtime', String(it.mtime || Date.now()))
      xhr.upload.onprogress = (e) => { it.loaded = e.loaded }
      const finish = (ok, msg) => {
        this.running--
        it.status = ok ? 'done' : 'failed'; it.error = msg; if (ok) it.loaded = it.size
        if (ok) tx('readwrite', (st) => st.delete(it.id))
        this.listeners.forEach((f) => f(it))
        this.pump()
        if (!this.items.some((i) => i.status === 'queued' || i.status === 'uploading')) setTimeout(() => { this.items = this.items.filter((i) => i.status === 'failed') }, 4000)
      }
      xhr.onload = () => finish(xhr.status < 300, xhr.status < 300 ? '' : (() => { try { return JSON.parse(xhr.responseText).error } catch { return `HTTP ${xhr.status}` } })())
      xhr.onerror = () => finish(false, 'network error')
      xhr.send(it.file)
    },
    retry(it) { it.status = 'queued'; it.loaded = 0; this.pump() },
    onDone(fn) { this.listeners.push(fn); return () => { this.listeners = this.listeners.filter((f) => f !== fn) } },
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
