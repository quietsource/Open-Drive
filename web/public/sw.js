// Installable shell + offline read of cached metadata. Never caches file bodies or auth responses.
const SHELL = 'od-shell-v1', META = 'od-meta-v1'
self.addEventListener('install', (e) => { self.skipWaiting(); e.waitUntil(caches.open(SHELL).then((c) => c.addAll(['/', '/icon.svg', '/notes-icon.svg', '/manifest.webmanifest']))) })
self.addEventListener('activate', (e) => e.waitUntil(self.clients.claim()))
self.addEventListener('fetch', (e) => {
  const r = e.request
  if (r.method !== 'GET') return
  const u = new URL(r.url)
  if (u.origin !== location.origin) return
  if (u.pathname.startsWith('/assets/')) {            // hashed, immutable
    e.respondWith(caches.open(SHELL).then(async (c) => (await c.match(r)) || fetch(r).then((x) => { if (x.ok) c.put(r, x.clone()); return x })))
  } else if (u.pathname.startsWith('/api/v1/tree/') || u.pathname === '/api/v1/trash' || u.pathname === '/api/v1/me') {   // metadata: network first, cache fallback
    e.respondWith(fetch(r).then((x) => { if (x.ok) caches.open(META).then((c) => c.put(r, x.clone())); return x }).catch(() => caches.match(r)))
  } else if (r.mode === 'navigate') {
    e.respondWith(fetch(r).catch(() => caches.match('/')))
  }
})
self.addEventListener('message', (e) => { if (e.data === 'logout') caches.delete(META) })
