import { defineStore } from 'pinia'
let id = 0
export const useUi = defineStore('ui', {
  state: () => ({ toasts: [], navOpen: false, detailsOpen: (() => { try { return localStorage.getItem('od.details') === '1' && innerWidth >= 1100 } catch { return false } })(),
                  view: (() => { try { return localStorage.getItem('od.view') || 'list' } catch { return 'list' } })() }),
  actions: {
    toast(text, kind = 'info') { const t = { id: ++id, text, kind }; this.toasts.push(t); setTimeout(() => this.dismiss(t.id), 4500) },
    dismiss(i) { this.toasts = this.toasts.filter((t) => t.id !== i) },
    setView(v) { this.view = v; try { localStorage.setItem('od.view', v) } catch {} },
    toggleDetails() { this.detailsOpen = !this.detailsOpen; try { localStorage.setItem('od.details', this.detailsOpen ? '1' : '0') } catch {} },
  },
})
