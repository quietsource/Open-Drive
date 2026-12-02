export class ApiError extends Error {
  constructor(status, message, data) { super(message); this.status = status; this.data = data }
}
let onUnauthorized = () => {}
export const setUnauthorizedHandler = (fn) => { onUnauthorized = fn }

export const encodePath = (p) => p.split('/').map(encodeURIComponent).join('/')
const cookie = (n) => document.cookie.split('; ').find((c) => c.startsWith(n + '='))?.slice(n.length + 1) || ''

export async function api(method, url, { json, body, headers = {}, raw = false, signal } = {}) {
  const h = { ...headers }
  if (json !== undefined) { h['Content-Type'] = 'application/json'; body = JSON.stringify(json) }
  if (method !== 'GET' && method !== 'HEAD') h['X-OD-CSRF'] = cookie('od_csrf')
  const res = await fetch(url, { method, headers: h, body, credentials: 'same-origin', signal })
  if (raw) return res
  const text = await res.text()
  let data = null
  try { data = text ? JSON.parse(text) : null } catch { data = text }
  if (!res.ok) {
    if (res.status === 401 && !url.includes('/auth/')) onUnauthorized()
    throw new ApiError(res.status, (data && data.error) || res.statusText, data)
  }
  return data
}
export const get = (u, o) => api('GET', u, o)
export const post = (u, json, o) => api('POST', u, { json, ...o })
export const patch = (u, json, o) => api('PATCH', u, { json, ...o })
export const del = (u, o) => api('DELETE', u, o)

export const fileUrl = (path, owner, extra = '') => {
  const q = [owner ? `as=${owner}` : '', extra].filter(Boolean).join('&')
  return `/api/v1/file${encodePath(path)}${q ? '?' + q : ''}`
}

/** One streamed .zip of any mix of files and folders. */
export const zipUrl = (paths, owner, name) => `/api/v1/zip?paths=${encodeURIComponent(JSON.stringify(paths))}${owner ? `&as=${owner}` : ''}${name ? `&name=${encodeURIComponent(name)}` : ''}`
