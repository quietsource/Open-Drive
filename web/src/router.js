import { createRouter, createWebHistory } from 'vue-router'
import { useAuth } from './stores/auth'

const router = createRouter({
  history: createWebHistory(),
  routes: [
    { path: '/', redirect: '/files' },
    { path: '/login', name: 'login', component: () => import('./views/LoginView.vue'), meta: { public: true } },
    { path: '/setup', name: 'setup', component: () => import('./views/SetupView.vue'), meta: { public: true } },
    { path: '/invite', name: 'invite', component: () => import('./views/LoginView.vue'), meta: { public: true } },
    { path: '/notes', name: 'notes', component: () => import('./views/NotesView.vue'), meta: { product: 'notes' } },
    { path: '/notes/:id', name: 'note', component: () => import('./views/NoteEditor.vue'), meta: { product: 'notes' } },
    { path: '/media', name: 'media', component: () => import('./views/MediaView.vue'), meta: { product: 'media' } },
    { path: '/files/:path(.*)*', name: 'files', component: () => import('./views/FilesView.vue') },
    { path: '/search', name: 'search', component: () => import('./views/SearchView.vue') },
    { path: '/shared', name: 'shared', component: () => import('./views/SharedView.vue') },
    { path: '/audit', name: 'audit', component: () => import('./views/AuditFilesView.vue') },
    { path: '/trash', name: 'trash', component: () => import('./views/TrashView.vue') },
    { path: '/settings', name: 'settings', component: () => import('./views/SettingsView.vue') },
    { path: '/admin', name: 'admin', component: () => import('./views/AdminView.vue'), meta: { admin: true } },
    { path: '/:pathMatch(.*)*', redirect: '/files' },
  ],
})

router.beforeEach(async (to) => {
  const auth = useAuth()
  if (!auth.ready) await auth.refresh()
  if (!auth.authed && auth.setupNeeded && to.name !== 'setup') return { name: 'setup' }      // brand-new host: create the owner
  if (to.name === 'setup' && !auth.setupNeeded) return { name: auth.authed ? 'files' : 'login' }
  if (!to.meta.public && !auth.authed) return { name: 'login', query: to.fullPath !== '/files' ? { next: to.fullPath } : {} }
  if (to.meta.public && auth.authed) return { name: 'files' }
  if (to.meta.admin && !auth.admin) return { name: 'files' }
  if (to.name === 'audit' && !auth.adminBrowse) return { name: 'files' }
  if (auth.needs2fa && to.name !== 'settings') return { name: 'settings' }       // administrator requires 2FA
})
export default router
