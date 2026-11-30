// Material You dynamic colour: a seed colour -> full tonal scheme -> CSS custom properties.
import { argbFromHex, hexFromArgb, themeFromSourceColor } from '@material/material-color-utilities'
import { ref, watchEffect } from 'vue'

export const SEEDS = ['#6750a4', '#0b57d0', '#006a6a', '#386a20', '#8d4f00', '#b3261e', '#984061', '#4f5b92']
const read = (k, d) => { try { return localStorage.getItem(k) || d } catch { return d } }
export const mode = ref(read('od.mode', 'system'))     // light | dark | system
export const seed = ref(read('od.seed', SEEDS[0]))
const kebab = (s) => s.replace(/[A-Z]/g, (m) => '-' + m.toLowerCase())

function apply() {
  const dark = mode.value === 'dark' || (mode.value === 'system' && matchMedia('(prefers-color-scheme: dark)').matches)
  let theme
  try { theme = themeFromSourceColor(argbFromHex(seed.value)) } catch { theme = themeFromSourceColor(argbFromHex(SEEDS[0])) }
  const s = (dark ? theme.schemes.dark : theme.schemes.light).toJSON()
  const n = theme.palettes.neutral
  const tones = dark ? { lowest: 4, low: 10, base: 12, high: 17, highest: 22, dim: 6, bright: 24 } : { lowest: 100, low: 96, base: 94, high: 92, highest: 90, dim: 87, bright: 98 }
  const root = document.documentElement
  for (const [k, v] of Object.entries(s)) root.style.setProperty('--md-' + kebab(k), hexFromArgb(v))
  root.style.setProperty('--md-surface-container-lowest', hexFromArgb(n.tone(tones.lowest)))
  root.style.setProperty('--md-surface-container-low', hexFromArgb(n.tone(tones.low)))
  root.style.setProperty('--md-surface-container', hexFromArgb(n.tone(tones.base)))
  root.style.setProperty('--md-surface-container-high', hexFromArgb(n.tone(tones.high)))
  root.style.setProperty('--md-surface-container-highest', hexFromArgb(n.tone(tones.highest)))
  root.style.setProperty('--md-surface-dim', hexFromArgb(n.tone(tones.dim)))
  root.style.setProperty('--md-surface-bright', hexFromArgb(n.tone(tones.bright)))
  root.dataset.theme = dark ? 'dark' : 'light'
  root.style.colorScheme = dark ? 'dark' : 'light'
  document.querySelector('meta[name=theme-color]')?.setAttribute('content', hexFromArgb(s.surface))
}

export function initTheme() {
  watchEffect(() => { mode.value; seed.value; apply() })
  matchMedia('(prefers-color-scheme: dark)').addEventListener('change', () => { if (mode.value === 'system') apply() })
}
export function setMode(m) { mode.value = m; try { localStorage.setItem('od.mode', m) } catch {} }
export function setSeed(hex) { seed.value = hex; try { localStorage.setItem('od.seed', hex) } catch {} }

// lazily loads the quantiser only when the user picks a wallpaper
export async function seedFromImageFile(file) {
  const { sourceColorFromImage } = await import('@material/material-color-utilities')
  const img = new Image()
  const url = URL.createObjectURL(file)
  try {
    await new Promise((res, rej) => { img.onload = res; img.onerror = rej; img.src = url })
    return hexFromArgb(await sourceColorFromImage(img))
  } finally { URL.revokeObjectURL(url) }
}
