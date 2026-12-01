// Note file format + HTML sanitiser. A note is one small JSON file, Notes/<id>.odnote, inside the person's
// ordinary Open Drive library, so it syncs, versions, restores from trash and is backed up like any other file.
export const NOTES_DIR = '/Notes'
export const EXT = '.odnote'
export const newId = () => { const a = new Uint8Array(9); crypto.getRandomValues(a); return Date.now().toString(36) + Array.from(a, (b) => b.toString(36).padStart(2, '0')).join('').slice(0, 10) }
export const notePath = (id) => `${NOTES_DIR}/${id}${EXT}`
export const idOfName = (name) => (name.endsWith(EXT) ? name.slice(0, -EXT.length) : '')

const TAGS = new Set(['P', 'DIV', 'BR', 'B', 'STRONG', 'I', 'EM', 'U', 'S', 'STRIKE', 'H1', 'H2', 'H3', 'UL', 'OL', 'LI', 'A', 'BLOCKQUOTE', 'CODE', 'PRE', 'SPAN', 'HR'])
const ALIGN = { center: 'ta-c', right: 'ta-r', justify: 'ta-j', end: 'ta-r' }

/** Reduce arbitrary HTML (it may arrive from another device) to the small set the editor produces. */
export function clean(html) {
  const doc = new DOMParser().parseFromString('<body>' + (html || '') + '</body>', 'text/html')
  const walk = (node) => {
    for (const el of [...node.children]) {
      if (!TAGS.has(el.tagName)) { if (/^(SCRIPT|STYLE|IFRAME|OBJECT|EMBED|LINK|META|SVG|MATH|FORM|TEMPLATE)$/.test(el.tagName)) { el.remove(); continue } walk(el); el.replaceWith(...el.childNodes); continue }
      const align = ALIGN[(el.style?.textAlign || '').toLowerCase()]
      const check = el.tagName === 'UL' && (el.hasAttribute('data-check') || el.classList.contains('check'))
      const done = el.tagName === 'LI' && el.getAttribute('data-done') === '1'
      const href = el.tagName === 'A' ? el.getAttribute('href') || '' : ''
      for (const a of [...el.attributes]) el.removeAttribute(a.name)
      if (align) el.className = align
      if (check) el.setAttribute('data-check', '1')
      if (done) el.setAttribute('data-done', '1')
      if (el.tagName === 'A') {
        if (/^(https?:|mailto:)/i.test(href)) { el.setAttribute('href', href); el.setAttribute('rel', 'noopener noreferrer'); el.setAttribute('target', '_blank') } else { el.replaceWith(...el.childNodes); continue }
      }
      walk(el)
    }
  }
  walk(doc.body)
  return doc.body.innerHTML
}
export const plain = (html) => { const d = new DOMParser().parseFromString('<body>' + html.replace(/<\/(p|div|li|h[1-3]|blockquote|pre)>|<br\s*\/?>/gi, '\n') + '</body>', 'text/html'); return (d.body.textContent || '').replace(/\n{3,}/g, '\n\n').trim() }
export const blank = (id = newId()) => ({ v: 1, id, title: '', html: '', text: '', created: Date.now(), updated: Date.now(), pinned: false })
export function parse(txt) {
  const j = JSON.parse(txt)
  if (!j || typeof j !== 'object' || typeof j.id !== 'string') throw new Error('not a note')
  return { v: 1, id: String(j.id), title: String(j.title || ''), html: clean(String(j.html || '')), text: String(j.text || ''), created: +j.created || 0, updated: +j.updated || 0, pinned: !!j.pinned }
}
export const serialize = (n) => JSON.stringify({ v: 1, id: n.id, title: n.title, html: n.html, text: n.text, created: n.created, updated: n.updated, pinned: !!n.pinned })
