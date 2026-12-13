<script setup>
import { ref, computed, onMounted, onBeforeUnmount, watch } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import Icon from './Icon.vue'
import UploadTray from './UploadTray.vue'
import { useAuth } from '../stores/auth'
import { useUi } from '../stores/ui'
import { useUploads } from '../stores/uploads'
import { t } from '../lib/i18n'
import { bytes } from '../lib/format'
import { useNotes } from '../stores/notes'
import { useMedia } from '../stores/media'
import { connect, disconnect, wsState, onChange } from '../lib/ws'

const auth = useAuth(); const ui = useUi(); const route = useRoute(); const router = useRouter(); const up = useUploads()
const notes = useNotes(); const media = useMedia()
const notesMode = computed(() => route.meta.product === 'notes')
const mediaMode = computed(() => route.meta.product === 'media')
const apps = ref(false)
// inside the Android app, Notes is the app's own offline-first screen: hand over to it instead of opening the web version
function openNotes(e) { apps.value = false; if (window.OpenDriveApp) { e.preventDefault(); window.OpenDriveApp.openNotes() } }
const q = ref(route.query.q || ''); const menu = ref(false)
const isActive = (match) => {
  if (match === 'notes') return route.meta.product === 'notes'
  if (match.startsWith('media:')) return route.meta.product === 'media' && (route.query.tab || 'home') === match.slice(6)
  return route.name === 'files' && route.query.audit ? match === 'audit' : route.name === match
}
const nav = computed(() => notesMode.value ? [
  { to: '/notes', icon: 'material-symbols:sticky-note-2-outline', label: t('nav.notes'), match: 'notes' },
  { to: '/settings', icon: 'material-symbols:settings', label: t('nav.settings'), match: 'settings' },
] : mediaMode.value ? [
  { to: '/media', icon: 'material-symbols:home', label: t('nav.mediaHome'), match: 'media:home' },
  { to: '/media?tab=movies', icon: 'material-symbols:movie', label: t('nav.mediaMovies'), match: 'media:movies' },
  { to: '/media?tab=shows', icon: 'material-symbols:tv', label: t('nav.mediaShows'), match: 'media:shows' },
  { to: '/media?tab=music', icon: 'material-symbols:music-note', label: t('nav.mediaMusic'), match: 'media:music' },
  { to: '/media?tab=photos', icon: 'material-symbols:photo-library', label: t('nav.mediaPhotos'), match: 'media:photos' },
  { to: '/settings', icon: 'material-symbols:settings', label: t('nav.settings'), match: 'settings' },
] : [
  { to: '/files', icon: 'material-symbols:folder-open', label: t('nav.files'), match: 'files' },
  { to: '/shared', icon: 'material-symbols:group', label: t('nav.shared'), match: 'shared' },
  { to: '/trash', icon: 'material-symbols:delete', label: t('nav.trash'), match: 'trash' },
  { to: '/settings', icon: 'material-symbols:settings', label: t('nav.settings'), match: 'settings' },
  ...(auth.adminBrowse ? [{ to: '/audit', icon: 'material-symbols:visibility', label: t('nav.audit'), match: 'audit' }] : []),
  ...(auth.admin ? [{ to: '/admin', icon: 'material-symbols:admin-panel-settings', label: t('nav.admin'), match: 'admin' }] : []),
])
let usageTimer; const refreshUsage = () => { clearTimeout(usageTimer); usageTimer = setTimeout(() => auth.loadUsage().catch(() => {}), 800) }
let offs = []
onMounted(() => { connect(); up.restore(); auth.loadUsage().catch(() => {}); offs = [onChange(refreshUsage), up.onDone(refreshUsage)] })
onBeforeUnmount(() => { disconnect(); offs.forEach((f) => f()) })
watch(() => route.fullPath, () => { ui.navOpen = false })
watch(() => route.query.q, (v) => { if (route.name === 'search') q.value = v || '' })
function search() { if (q.value.trim()) router.push({ name: 'search', query: { q: q.value.trim() } }) }
async function signout() { await auth.logout(); router.replace({ name: 'login' }) }
const initial = computed(() => (auth.user?.email || '?')[0].toUpperCase())
</script>
<template>
  <div class="shell">
    <a class="skip" href="#main">Skip to content</a>
    <div v-if="ui.navOpen" class="scrim nav-scrim" @click="ui.navOpen = false" />
    <nav class="nav" :class="{ open: ui.navOpen }" :aria-label="t('app.name')">
      <div class="brand row"><img :src="notesMode ? '/notes-icon.svg' : mediaMode ? '/media-icon.svg' : '/icon.svg'" width="32" height="32" alt="" /><h3>{{ notesMode ? t('apps.notes') : mediaMode ? t('apps.media') : auth.instance }}</h3></div>
      <router-link v-for="n in nav" :key="n.to" :to="n.to" class="nav-item" :class="{ active: isActive(n.match) }" :aria-current="isActive(n.match) ? 'page' : undefined">
        <Icon :name="n.icon" /><span>{{ n.label }}</span>
      </router-link>
      <div class="grow" />
      <div v-if="auth.usage" class="usage muted" :title="auth.usage.free != null ? t('settings.usage.tip') : undefined">
        <Icon name="material-symbols:cloud" :size="18" />
        <span>{{ auth.usage.free != null ? t('settings.usage.of', { files: auth.usage.files, size: bytes(auth.usage.bytes), total: bytes(auth.usage.bytes + auth.usage.free) }) : t('settings.usage.v', { files: auth.usage.files, size: bytes(auth.usage.bytes) }) }}</span>
      </div>
      <span class="live" :class="wsState" :title="wsState === 'open' ? t('common.live') : t('common.reconnecting')"><i /><span class="lbl">{{ wsState === 'open' ? t('common.live') : t('common.reconnecting') }}</span></span>
    </nav>
    <header class="bar">
      <button class="icon-btn menu-btn" :aria-label="t('nav.files')" @click="ui.navOpen = !ui.navOpen"><Icon name="material-symbols:menu" /></button>
      <form v-if="notesMode" class="search" role="search" @submit.prevent="router.push('/notes')">
        <Icon name="material-symbols:search" class="si" />
        <input v-model="notes.query" type="search" :placeholder="t('search.notes')" :aria-label="t('search.notes')" @focus="route.name === 'note' && router.push('/notes')" />
      </form>
      <form v-else-if="mediaMode" class="search" role="search" @submit.prevent>
        <Icon name="material-symbols:search" class="si" />
        <input v-model="media.query" type="search" :placeholder="t('search.media')" :aria-label="t('search.media')" />
      </form>
      <form v-else class="search" role="search" @submit.prevent="search">
        <Icon name="material-symbols:search" class="si" />
        <input v-model="q" type="search" :placeholder="t('search.placeholder')" :aria-label="t('nav.search')" />
      </form>
      <div class="apps-wrap">
        <button class="icon-btn" :class="{ on: apps }" :aria-label="t('apps.title')" aria-haspopup="menu" :aria-expanded="apps" @click="apps = !apps"><Icon name="material-symbols:apps" /></button>
        <div v-if="apps" class="pop apps" role="menu" @keydown.esc="apps = false">
          <router-link to="/files" class="app" role="menuitem" :class="{ cur: !notesMode && !mediaMode }" @click="apps = false"><img src="/icon.svg" width="40" height="40" alt="" /><b>{{ t('apps.drive') }}</b><span class="muted">{{ t('apps.drive.d') }}</span></router-link>
          <router-link to="/notes" class="app" role="menuitem" :class="{ cur: notesMode }" @click.capture="openNotes"><img src="/notes-icon.svg" width="40" height="40" alt="" /><b>{{ t('apps.notes') }}</b><span class="muted">{{ t('apps.notes.d') }}</span></router-link>
          <router-link to="/media" class="app" role="menuitem" :class="{ cur: mediaMode }" @click="apps = false"><img src="/media-icon.svg" width="40" height="40" alt="" /><b>{{ t('apps.media') }}</b><span class="muted">{{ t('apps.media.d') }}</span></router-link>
        </div>
        <div v-if="apps" class="away" @click="apps = false" />
      </div>
      <div class="acct">
        <button class="avatar" :aria-label="auth.user.email" aria-haspopup="menu" :aria-expanded="menu" @click="menu = !menu">{{ initial }}</button>
        <div v-if="menu" class="pop" role="menu" @keydown.esc="menu = false">
          <div class="who"><b class="ellipsis">{{ auth.user.email }}</b><span class="badge">{{ t('role.' + auth.user.role) }}</span></div>
          <button class="mi" role="menuitem" @click="router.push('/settings'); menu = false"><Icon name="material-symbols:settings" :size="20" />{{ t('nav.settings') }}</button>
          <button class="mi" role="menuitem" @click="signout"><Icon name="material-symbols:logout" :size="20" />{{ t('auth.signout') }}</button>
        </div>
        <div v-if="menu" class="away" @click="menu = false" />
      </div>
    </header>
    <main id="main" class="main"><slot /></main>
    <UploadTray />
  </div>
</template>
<style scoped>
.shell { display: grid; grid-template-columns: var(--nav-w) 1fr; grid-template-rows: var(--bar-h) 1fr; height: 100%; background: var(--shell-bg); }
.skip { position: absolute; inset-inline-start: 8px; top: -48px; z-index: 100; background: var(--md-primary); color: var(--md-on-primary); padding: 8px 16px; border-radius: var(--r-sm); } .skip:focus { top: 8px; }
.nav { grid-row: 1 / 3; display: flex; flex-direction: column; gap: 4px; padding: 12px; overflow: auto; }
.brand { padding: 8px 12px 20px; }
.nav-item { display: flex; align-items: center; gap: 12px; height: 56px; padding: 0 16px; border-radius: var(--r-full); color: var(--md-on-surface-variant); font-weight: 500; }
.nav-item:hover { background: color-mix(in srgb, var(--md-on-surface) 8%, transparent); }
.nav-item.active { background: var(--md-secondary-container); color: var(--md-on-secondary-container); }
.usage { display: flex; gap: 8px; align-items: center; padding: 12px 16px; font-size: 13px; }
.bar { display: flex; align-items: center; gap: 12px; padding: 0 16px 0 0; }
.menu-btn { display: none; }
.apps-wrap { position: relative; margin-inline-start: auto; } .apps { min-width: 0; width: 320px; inset-inline-end: 0; inset-inline-start: auto; display: grid; grid-template-columns: 1fr 1fr 1fr; gap: 4px; padding: 12px; }
.app { display: flex; flex-direction: column; align-items: center; gap: 4px; padding: 14px 6px 10px; border-radius: var(--r-lg); color: inherit; text-align: center; font-size: 13px; } .app:hover { background: color-mix(in srgb, var(--md-on-surface) 8%, transparent); } .app.cur { background: var(--md-secondary-container); } .app span { font-size: 12px; }
.search { flex: 1; max-width: 720px; position: relative; }
.search input { width: 100%; height: 48px; border: 0; border-radius: var(--r-full); background: var(--md-surface-container-high); padding-inline: 52px 20px; font: 400 16px var(--font); color: inherit; }
.search input:focus { outline: 2px solid var(--md-primary); background: var(--md-surface-container-highest); }
.si { position: absolute; inset-inline-start: 16px; top: 12px; color: var(--md-on-surface-variant); }
.live { display: inline-flex; align-items: center; gap: 8px; padding: 0 16px 12px; font-size: 12px; color: var(--md-on-surface-variant); }
.live i { width: 8px; height: 8px; border-radius: 50%; background: var(--md-outline); } .live.open i { background: #2e9e5b; }
.acct { position: relative; }
.avatar { width: 40px; height: 40px; border-radius: 50%; border: 0; background: var(--md-primary); color: var(--md-on-primary); font: 500 16px var(--font); cursor: pointer; }
.pop { position: absolute; inset-inline-end: 0; top: 48px; z-index: 30; min-width: 270px; background: var(--float-bg); border: 1px solid var(--float-border); border-radius: 20px; box-shadow: var(--float-shadow); padding: 8px; }
.who { display: flex; flex-direction: column; gap: 6px; padding: 10px 14px 12px; border-bottom: 1px solid var(--md-outline-variant); margin-bottom: 6px; align-items: flex-start; }
.mi { display: flex; align-items: center; gap: 12px; width: 100%; height: 44px; padding: 0 14px; border-radius: 12px; border: 0; background: transparent; cursor: pointer; text-align: start; } .mi:hover { background: color-mix(in srgb, var(--md-on-surface) 8%, transparent); }
.away { position: fixed; inset: 0; z-index: 29; }
.main { background: var(--panel-bg); border: 1px solid var(--panel-border); border-radius: 28px; margin-inline-end: 12px; margin-block-end: 12px; box-shadow: var(--panel-shadow); overflow: hidden; position: relative; min-width: 0; }
@media (max-width: 839px) {
  .shell { grid-template-columns: 1fr; }
  .nav { position: fixed; inset-block: 0; inset-inline-start: 0; width: 300px; z-index: 45; background: var(--md-surface-container); border-start-end-radius: var(--r-xl); border-end-end-radius: var(--r-xl); translate: -105% 0; transition: translate .25s var(--ease-em); }
  :dir(rtl).nav { translate: 105% 0; } .nav.open { translate: 0 0; }
  .nav-scrim { z-index: 44; } .nav { grid-row: auto; }
  .menu-btn { display: inline-grid; margin-inline-start: 8px; } .bar { padding-inline-start: 0; }
  .main { border-radius: 28px 28px 0 0; border-inline: 0; border-block-end: 0; margin: 0; }
}
</style>
