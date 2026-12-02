// Notes ride on the ordinary Open Drive sync engine: each note is a file in /Notes, saved with the same
// PUT (with base revision, so concurrent edits keep both versions) and refreshed from the same change stream.
import { defineStore } from 'pinia'
import { markRaw } from 'vue'
import { get, del, ApiError, encodePath } from '../lib/api'
import { NOTES_DIR, EXT, idOfName, notePath, parse, serialize, plain, newId } from '../lib/notefmt'
import { t } from '../lib/i18n'

const cookie = (n) => document.cookie.split('; ').find((c) => c.startsWith(n + '='))?.slice(n.length + 1) || ''
async function ensureDir() { await fetch(`/api/v1/file${encodePath(NOTES_DIR)}`, { method: 'PUT', headers: { 'X-OD-CSRF': cookie('od_csrf'), 'X-OD-Kind': 'dir', 'X-OD-Mtime': String(Date.now()) }, credentials: 'same-origin' }).catch(() => {}) }
const cache = new Map()      // id -> { rev, note }
export const useNotes = defineStore('notes', {
  state: () => ({ list: [], loading: false, ready: false, error: '', query: '' }),
  getters: {
    shown(s) {
      const q = s.query.trim().toLowerCase()
      const l = q ? s.list.filter((n) => (n.title + ' ' + n.text).toLowerCase().includes(q)) : s.list
      return [...l].sort((a, b) => (b.pinned - a.pinned) || (b.updated - a.updated))
    },
  },
  actions: {
    async load(quiet = false) {
      if (!quiet) this.loading = true
      this.error = ''
      try {
        let entries = []
        // look in the root first so a brand-new library (no Notes folder yet) does not cause a failed request
        const top = (await get('/api/v1/tree/')).entries
        if (top.some((e) => e.kind === 'dir' && e.name === 'Notes' && !e.deleted)) entries = (await get(`/api/v1/tree${encodePath(NOTES_DIR)}`)).entries
        else await ensureDir()
        const files = entries.filter((e) => e.kind === 'file' && !e.deleted && e.name.endsWith(EXT) && !e.conflict)
        const live = new Set(files.map((f) => idOfName(f.name)))
        for (const k of [...cache.keys()]) if (!live.has(k)) cache.delete(k)
        const todo = files.filter((f) => cache.get(idOfName(f.name))?.rev !== f.rev)
        let i = 0
        await Promise.all(Array.from({ length: 6 }, async () => {
          while (i < todo.length) {
            const f = todo[i++]
            try { const r = await fetch(`/api/v1/file${encodePath(f.path)}`, { credentials: 'same-origin' }); if (r.ok) cache.set(idOfName(f.name), { rev: f.rev, note: markRaw(parse(await r.text())) }) } catch { /* unreadable file: skipped */ }
          }
        }))
        this.list = files.map((f) => cache.get(idOfName(f.name))?.note).filter(Boolean)
        this.ready = true
      } catch (e) { this.error = e.message } finally { this.loading = false }
    },
    /** Fetch one note and the revision it is at (the base for the next save). */
    async open(id) {
      const meta = await get(`/api/v1/meta${encodePath(notePath(id))}`)
      const r = await fetch(`/api/v1/file${encodePath(notePath(id))}`, { credentials: 'same-origin' })
      if (!r.ok) throw new ApiError(r.status, 'not found')
      return { note: parse(await r.text()), rev: (meta.node || meta).rev }
    },
    /** Save; returns { rev, conflict } where conflict is the path of the other version if two devices edited at once. */
    async save(note, baseRev) {
      note.text = plain(note.html).slice(0, 4000); note.updated = Date.now()
      const h = { 'X-OD-CSRF': cookie('od_csrf'), 'X-OD-Mtime': String(note.updated), 'Content-Type': 'application/json' }
      if (baseRev > 0) h['X-OD-Base-Rev'] = String(baseRev)
      const res = await fetch(`/api/v1/file${encodePath(notePath(note.id))}`, { method: 'PUT', headers: h, body: serialize(note), credentials: 'same-origin' })
      const j = await res.json().catch(() => ({}))
      if (!res.ok) throw new ApiError(res.status, j.error || res.statusText)
      cache.set(note.id, { rev: j.node.rev, note: markRaw({ ...note }) })
      const i = this.list.findIndex((n) => n.id === note.id)
      if (i >= 0) this.list[i] = cache.get(note.id).note; else this.list.push(cache.get(note.id).note)
      return { rev: j.node.rev, conflict: j.conflict_path || '', outcome: j.outcome }
    },
    async setPinned(n, pinned) { const { note, rev } = await this.open(n.id); note.pinned = pinned; await this.save(note, rev) },
    async copy(n) { const c = { ...n, id: newId(), title: (n.title || '') + ' ' + t('notes.copySuffix'), created: Date.now(), pinned: false }; await this.save(c, 0); return c },
    async trash(id) {
      await del(`/api/v1/file${encodePath(notePath(id))}`); cache.delete(id); this.list = this.list.filter((n) => n.id !== id)
    },
  },
})
