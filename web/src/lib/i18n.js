// ICU MessageFormat via intl-messageformat. English is complete; other catalogues fall back per key.
import { ref } from 'vue'
import { IntlMessageFormat } from 'intl-messageformat'
import en from '../locales/en.js'
import es from '../locales/es.js'
import ar from '../locales/ar.js'

const catalogues = { en, es, ar }
export const locales = [['en', 'English'], ['es', 'Español'], ['ar', 'العربية']]
const rtl = new Set(['ar', 'he', 'fa', 'ur'])
const saved = (() => { try { return localStorage.getItem('od.lang') } catch { return null } })()
export const locale = ref(saved || (navigator.language || 'en').split('-')[0])
if (!catalogues[locale.value]) locale.value = 'en'

const cache = new Map()
export function t(key, values) {
  const msg = catalogues[locale.value]?.[key] ?? en[key] ?? key
  const ck = locale.value + '|' + key
  let f = cache.get(ck)
  if (!f) { f = new IntlMessageFormat(msg, locale.value); cache.set(ck, f) }
  try { return f.format(values) } catch { return msg }
}
export function setLocale(l) {
  if (!catalogues[l]) return
  locale.value = l
  try { localStorage.setItem('od.lang', l) } catch {}
  document.documentElement.lang = l
  document.documentElement.dir = rtl.has(l) ? 'rtl' : 'ltr'
}
setLocale(locale.value)
