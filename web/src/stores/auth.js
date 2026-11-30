import { defineStore } from 'pinia'
import { api, get, post, patch } from '../lib/api'
import { setMode, setSeed, mode, seed } from '../lib/theme'
import { setLocale } from '../lib/i18n'

export const useAuth = defineStore('auth', {
  state: () => ({ ready: false, user: null, admin: false, instance: 'Open Drive', usage: null, library: null, needs2fa: false, setupNeeded: false, adminBrowse: false, adminCanBrowse: false }),
  getters: {
    authed: (s) => !!s.user,
    canWrite: (s) => !!s.user && s.user.role !== 'guest',
  },
  actions: {
    applyPrefs() {
      const p = this.user?.prefs || {}
      if (p.mode) setMode(p.mode)
      if (p.seed) setSeed(p.seed)
      if (p.lang) setLocale(p.lang)
    },
    async refresh() {
      try {
        const s = await get('/api/v1/auth/session')
        this.instance = s.instance || this.instance
        this.user = s.authenticated ? s.user : null
        this.admin = !!s.admin
        this.needs2fa = !!s.needs2fa
        this.setupNeeded = !!s.setupNeeded
        this.adminBrowse = !!s.adminBrowse
        if (this.user) this.applyPrefs()
      } catch { this.user = null }
      this.ready = true
    },
    async login(email, password, totp) {
      const r = await post('/api/v1/auth/login', { email, password, totp })
      this.user = r.user; this.admin = !!r.admin; this.applyPrefs(); await this.refresh()
    },
    async redeem(email, code, password) {
      const r = await post('/api/v1/auth/invite/redeem', { email, code, password })
      this.user = r.user; await this.refresh()
    },
    async logout() {
      try { await api('DELETE', '/api/v1/auth/session') } catch {}
      navigator.serviceWorker?.controller?.postMessage('logout')
      this.user = null; this.admin = false
    },
    async savePrefs(extra = {}) {
      if (!this.user) return
      const prefs = { ...(this.user.prefs || {}), mode: mode.value, seed: seed.value, ...extra }
      this.user.prefs = prefs
      try { await patch('/api/v1/me', { prefs }) } catch {}
    },
    async loadUsage() { const r = await get('/api/v1/me'); this.usage = r.usage; this.library = r.library || null; this.adminCanBrowse = !!r.adminCanBrowse; this.user = r.user; if (this.user.totp) this.needs2fa = false },
  },
})
