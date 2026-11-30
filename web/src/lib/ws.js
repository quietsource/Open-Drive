import { ref } from 'vue'
export const wsState = ref('closed')   // open | connecting | closed
let sock = null; let retry = 0; let timer = null; const listeners = new Set()
export const onChange = (fn) => { listeners.add(fn); return () => listeners.delete(fn) }

export function connect() {
  if (sock && sock.readyState <= 1) return
  wsState.value = 'connecting'
  sock = new WebSocket(`${location.protocol === 'https:' ? 'wss' : 'ws'}://${location.host}/ws`)
  sock.onopen = () => { retry = 0; wsState.value = 'open' }
  sock.onmessage = (e) => { try { const m = JSON.parse(e.data); if (m.t === 'change') listeners.forEach((f) => f(m)) } catch {} }
  sock.onclose = () => { wsState.value = 'closed'; sock = null; clearTimeout(timer); timer = setTimeout(connect, Math.min(15000, 500 * 2 ** retry++)) }
  sock.onerror = () => sock && sock.close()
}
export function disconnect() { clearTimeout(timer); if (sock) { sock.onclose = null; sock.close(); sock = null } wsState.value = 'closed' }
