import { createApp } from 'vue'
import { createPinia } from 'pinia'
import { addCollection, addAPIProvider } from '@iconify/vue'
import icons from './icons.generated.js'
import App from './App.vue'
import router from './router'
import { initTheme } from './lib/theme'
import { setUnauthorizedHandler } from './lib/api'
import { useAuth } from './stores/auth'
import './style.css'

// icons are bundled; an empty provider guarantees @iconify/vue never makes a network request
addAPIProvider('', { resources: [] })
addCollection(icons)

const app = createApp(App)
const pinia = createPinia()
app.use(pinia).use(router)
initTheme()
setUnauthorizedHandler(() => { const a = useAuth(); if (a.user) { a.user = null; router.replace({ name: 'login' }) } })
app.mount('#app')
if ('serviceWorker' in navigator && location.protocol === 'https:') navigator.serviceWorker.register('/sw.js').catch(() => {})
