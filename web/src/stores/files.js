import { defineStore } from 'pinia'
import { get, post, del, patch, encodePath, ApiError } from '../lib/api'
import { joinPath, parentOf } from '../lib/format'

export const useFiles = defineStore('files', {
  state: () => ({ path: '/', owner: 0, node: null, entries: [], loading: false, error: '', offline: false,
                  selected: new Set(), anchor: null, sortKey: 'name', sortDir: 1, version: 0 }),
  getters: {
    sorted(s) {
      const k = s.sortKey; const d = s.sortDir
      return [...s.entries].sort((a, b) => {
        if (a.kind === 'dir' !== (b.kind === 'dir')) return a.kind === 'dir' ? -1 : 1
        let r
        if (k === 'size') r = a.size - b.size
        else if (k === 'mtime') r = a.mtime - b.mtime
        else r = a.name.localeCompare(b.name, undefined, { numeric: true, sensitivity: 'base' })
        return r * d
      })
    },
    selectedNodes(s) { return s.entries.filter((e) => s.selected.has(e.path)) },
  },
  actions: {
    q() { return this.owner ? `?as=${this.owner}` : '' },
    async load(path = this.path, owner = this.owner, quiet = false) {
      const changed = path !== this.path || owner !== this.owner
      this.path = path; this.owner = owner
      if (!quiet) this.loading = true
      this.error = ''
      try {
        const r = await get(`/api/v1/tree${encodePath(path)}${this.q()}`)
        this.node = r.node; this.entries = r.entries; this.offline = false
        if (changed) { this.selected = new Set(); this.anchor = null }
        else { const have = new Set(r.entries.map((e) => e.path)); this.selected = new Set([...this.selected].filter((p) => have.has(p))) }
      } catch (e) {
        if (e instanceof TypeError) { this.offline = true; this.error = 'offline' }   // fetch failed (service worker has no cached copy)
        else this.error = e.message
        if (changed) this.entries = []
      } finally { this.loading = false }
    },
    sortBy(k) { if (this.sortKey === k) this.sortDir *= -1; else { this.sortKey = k; this.sortDir = 1 } },
    select(path, { toggle = false, range = false } = {}) {
      const list = this.sorted
      if (range && this.anchor) {
        const a = list.findIndex((e) => e.path === this.anchor); const b = list.findIndex((e) => e.path === path)
        const [lo, hi] = a < b ? [a, b] : [b, a]
        this.selected = new Set(list.slice(lo, hi + 1).map((e) => e.path))
      } else if (toggle) {
        const s = new Set(this.selected); s.has(path) ? s.delete(path) : s.add(path); this.selected = s; this.anchor = path
      } else { this.selected = new Set([path]); this.anchor = path }
    },
    selectAll() { this.selected = new Set(this.entries.map((e) => e.path)) },
    clearSelection() { this.selected = new Set() },
    async mkdir(name) {
      await api_put_dir(joinPath(this.path, name), this.owner)
      await this.load(this.path, this.owner, true)
    },
    async rename(node, name) { await patch(`/api/v1/meta${encodePath(node.path)}${this.q()}`, { name }); await this.load(this.path, this.owner, true) },
    async move(node, to, copy = false) { await post(`/api/v1/${copy ? 'copy' : 'move'}${this.q()}`, { from: node.path, to }); await this.load(this.path, this.owner, true) },
    async trash(nodes) {
      for (const n of nodes) await del(`/api/v1/file${encodePath(n.path)}${this.q()}`)
      await this.load(this.path, this.owner, true)
    },
  },
})

async function api_put_dir(path, owner) {
  const { api } = await import('../lib/api')
  await api('PUT', `/api/v1/file${encodePath(path)}${owner ? `?as=${owner}` : ''}`, { headers: { 'X-OD-Kind': 'dir', 'X-OD-Mtime': String(Date.now()) } })
}
