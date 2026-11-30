import { locale } from './i18n'
export function bytes(n) {
  if (n == null) return ''
  const u = ['B', 'KB', 'MB', 'GB', 'TB', 'PB']; let i = 0; let v = n
  while (v >= 1024 && i < u.length - 1) { v /= 1024; i++ }
  return `${v >= 100 || i === 0 ? Math.round(v) : v.toFixed(1)} ${u[i]}`
}
export function when(ms, long = false) {
  if (!ms) return ''
  const d = new Date(ms)
  const same = new Date().toDateString() === d.toDateString()
  return new Intl.DateTimeFormat(locale.value, long ? { dateStyle: 'medium', timeStyle: 'short' } : same ? { timeStyle: 'short' } : { dateStyle: 'medium' }).format(d)
}
export function kindIcon(n) {
  if (n.kind === 'dir') return 'material-symbols:folder'
  const m = (n.mime || '').split(';')[0]
  if (m.startsWith('image/')) return 'material-symbols:image'
  if (m.startsWith('video/')) return 'material-symbols:movie'
  if (m.startsWith('audio/')) return 'material-symbols:audio-file'
  if (m === 'application/pdf') return 'material-symbols:picture-as-pdf'
  if (m.startsWith('text/') || m === 'application/json') return 'material-symbols:description'
  if (m === 'application/zip') return 'material-symbols:folder-zip'
  return 'material-symbols:draft'
}
export const previewKind = (n) => {
  const m = (n.mime || '').split(';')[0]
  if (m.startsWith('image/')) return 'image'
  if (m.startsWith('video/')) return 'video'
  if (m.startsWith('audio/')) return 'audio'
  if (m === 'application/pdf') return 'pdf'
  if (m.startsWith('text/') || m === 'application/json') return 'text'
  return null
}
export const parentOf = (p) => (p === '/' || !p.includes('/', 1) ? '/' : p.slice(0, p.lastIndexOf('/')))
export const joinPath = (a, b) => (a === '/' ? '' : a) + '/' + b
