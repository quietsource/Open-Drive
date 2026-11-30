<script setup>
const location = window.location   // templates cannot see browser globals
import { ref, computed, onMounted } from 'vue'
import Icon from '../components/Icon.vue'
import QrCode from '../components/QrCode.vue'
import { useAuth } from '../stores/auth'
import { useUi } from '../stores/ui'
import { get, post, del, patch } from '../lib/api'
import { t, locale, setLocale, locales } from '../lib/i18n'
import { mode, seed, SEEDS, setMode, setSeed, seedFromImageFile } from '../lib/theme'
import { bytes } from '../lib/format'
const auth = useAuth(); const ui = useUi()
onMounted(() => auth.loadUsage())
const pw = ref({ old: '', new: '' }); const pwErr = ref('')
const totp = ref(null); const totpCode = ref(''); const totpErr = ref('')
const pair = ref(null); const app = ref(null); const apps = ref([])
const wall = ref(null)
const dav = `${location.origin}/dav/`
const loadApps = async () => { apps.value = await get('/api/v1/auth/app-password') }; onMounted(loadApps)

const choose = (m) => { setMode(m); auth.savePrefs() }
const chooseSeed = (c) => { setSeed(c); auth.savePrefs() }
async function fromWallpaper(e) { const f = e.target.files[0]; if (!f) return; try { chooseSeed(await seedFromImageFile(f)) } catch { ui.toast(t('common.error'), 'error') } e.target.value = '' }
const lang = (l) => { setLocale(l); auth.savePrefs({ lang: l }) }
async function changePw() { pwErr.value = ''; try { await post('/api/v1/auth/password', { old: pw.value.old, new: pw.value.new }); ui.toast(t('settings.password.saved')); pw.value = { old: '', new: '' } } catch (e) { pwErr.value = e.message } }
async function startTotp() { totp.value = await post('/api/v1/auth/totp/setup'); totpCode.value = '' }
async function enableTotp() { totpErr.value = ''; try { await post('/api/v1/auth/totp/enable', { code: totpCode.value }); totp.value = null; await auth.loadUsage(); ui.toast(t('toast.saved')) } catch (e) { totpErr.value = e.message } }
async function disableTotp() { const p = prompt(t('auth.password')); if (!p) return; try { await post('/api/v1/auth/totp/disable', { password: p }); await auth.loadUsage() } catch (e) { ui.toast(e.message, 'error') } }
async function makePair() { pair.value = await post('/api/v1/pair/token') }
async function makeApp() { app.value = (await post('/api/v1/auth/app-password', { name: 'webdav ' + new Date().toLocaleDateString() })).password; loadApps() }
async function rmApp(a) { await del('/api/v1/auth/app-password?id=' + a.id); loadApps() }
async function toggleCase(e) { await patch('/api/v1/me', { caseSensitive: e.target.checked }); await auth.loadUsage() }
const copy = async (s) => { await navigator.clipboard?.writeText(s); ui.toast(t('common.copied')) }
</script>
<template>
  <div class="page">
    <h1>{{ t('nav.settings') }}</h1>
    <p v-if="auth.needs2fa" class="card err-text" role="alert">{{ t('settings.totp.required') }}</p>
    <section class="card col" aria-labelledby="s-app">
      <h2 id="s-app">{{ t('settings.appearance') }}</h2>
      <div><h3>{{ t('settings.mode') }}</h3>
        <div class="row" role="radiogroup"><button v-for="m in ['light', 'dark', 'system']" :key="m" class="chip" :class="{ sel: mode === m }" role="radio" :aria-checked="mode === m" @click="choose(m)">
          <Icon :name="m === 'light' ? 'material-symbols:light-mode' : m === 'dark' ? 'material-symbols:dark-mode' : 'material-symbols:contrast'" :size="18" />{{ t('settings.mode.' + m) }}</button></div></div>
      <div><h3>{{ t('settings.color') }}</h3>
        <div class="row wrap" role="radiogroup"><button v-for="c in SEEDS" :key="c" class="swatch" :class="{ sel: seed === c }" :style="{ background: c }" role="radio" :aria-checked="seed === c" :aria-label="c" @click="chooseSeed(c)" />
          <label class="chip"><Icon name="material-symbols:palette" :size="18" />{{ t('settings.color.custom') }}<input type="color" :value="seed" class="sr-only" @input="chooseSeed($event.target.value)" /></label>
          <label class="chip"><Icon name="material-symbols:wallpaper" :size="18" />{{ t('settings.wallpaper') }}<input ref="wall" type="file" accept="image/*" class="sr-only" @change="fromWallpaper" /></label></div></div>
      <label class="field" style="max-width: 280px"><select :value="locale" @change="lang($event.target.value)"><option v-for="[k, n] in locales" :key="k" :value="k">{{ n }}</option></select><label>{{ t('settings.language') }}</label></label>
    </section>
    <section class="card col" aria-labelledby="s-tree"><h2 id="s-tree">{{ t('settings.tree') }}</h2>
      <label class="row"><span class="switch"><input type="checkbox" :checked="auth.user.caseSensitive" @change="toggleCase" /><span /></span>{{ t('settings.caseSensitive') }}</label>
      <p v-if="auth.usage" class="muted">{{ t('settings.usage') }}: {{ t('settings.usage.v', { files: auth.usage.files, size: bytes(auth.usage.bytes) }) }}</p></section>
    <section class="card col" aria-labelledby="s-store"><h2 id="s-store">{{ t('storage.title') }}</h2>
      <p class="muted">{{ auth.library ? t('storage.body.admin') : t('storage.body.user') }}</p>
      <code v-if="auth.library" class="mono pathbox">{{ auth.library.path }}</code>
      <p v-if="auth.library && !auth.library.online" class="err-text" role="alert">{{ t('storage.offline') }}</p>
      <p class="muted">{{ t('storage.hidden') }}</p></section>
    <section class="card col" aria-labelledby="s-priv"><h2 id="s-priv">{{ t('privacy.title') }}</h2>
      <p :class="auth.adminCanBrowse ? '' : 'muted'">{{ auth.adminCanBrowse ? t('privacy.on') : t('privacy.off') }}</p></section>
    <section class="card col" aria-labelledby="s-cert"><h2 id="s-cert">{{ t('cert.title') }}</h2><p class="muted">{{ t('cert.body') }}</p>
      <div><a class="btn tonal" :href="`http://${location.hostname}:7777/pair`">{{ t('cert.link') }}</a></div></section>
    <section class="card col" aria-labelledby="s-dev"><h2 id="s-dev">{{ t('settings.devices') }}</h2><p class="muted">{{ t('settings.devices.hint') }}</p>
      <div v-if="pair" class="row wrap"><QrCode :value="pair.uri" /><div class="col"><code class="code">{{ pair.code }}</code><span class="muted">{{ t('admin.fingerprint') }}</span><span class="mono">{{ pair.ca_fingerprint }}</span></div></div>
      <div><button class="btn tonal" @click="makePair">{{ t('settings.devices.make') }}</button></div></section>
    <section class="card col" aria-labelledby="s-dav"><h2 id="s-dav">{{ t('settings.dav') }}</h2><p class="muted">{{ t('settings.dav.hint', { url: dav }) }}</p>
      <div v-if="app" class="card outlined"><p>{{ t('settings.dav.once') }}</p><div class="row"><code class="code grow">{{ app }}</code><button class="icon-btn" :aria-label="t('common.copy')" @click="copy(app)"><Icon name="material-symbols:content-copy" /></button></div></div>
      <ul class="plain"><li v-for="a in apps" :key="a.id" class="row"><Icon name="material-symbols:key" /><span class="grow">{{ a.name }}</span><button class="icon-btn" :aria-label="t('action.revoke')" @click="rmApp(a)"><Icon name="material-symbols:delete" /></button></li></ul>
      <div><button class="btn tonal" @click="makeApp">{{ t('settings.dav.make') }}</button></div></section>
    <section class="card col" aria-labelledby="s-sec"><h2 id="s-sec">{{ t('settings.security') }}</h2>
      <form class="col" style="max-width: 420px" @submit.prevent="changePw"><h3>{{ t('settings.password') }}</h3>
        <label class="field"><input v-model="pw.old" type="password" autocomplete="current-password" required placeholder=" " /><label>{{ t('settings.password.old') }}</label></label>
        <label class="field"><input v-model="pw.new" type="password" autocomplete="new-password" minlength="10" required placeholder=" " /><label>{{ t('auth.newpassword') }}</label></label>
        <p v-if="pwErr" class="err-text" role="alert">{{ pwErr }}</p><div><button class="btn tonal" type="submit">{{ t('action.save') }}</button></div></form>
      <div class="col"><h3>{{ t('settings.totp') }} <span class="badge" :class="auth.user.totp ? 'ok' : ''">{{ auth.user.totp ? t('settings.totp.on') : t('settings.totp.off') }}</span></h3>
        <div v-if="totp" class="row wrap"><QrCode :value="totp.uri" :size="180" /><div class="col" style="max-width: 320px"><p>{{ t('settings.totp.scan') }}</p><code class="mono">{{ totp.secret }}</code>
          <label class="field"><input v-model="totpCode" inputmode="numeric" pattern="[0-9]{6}" placeholder=" " /><label>{{ t('auth.totp') }}</label></label><p v-if="totpErr" class="err-text">{{ totpErr }}</p>
          <div><button class="btn filled" @click="enableTotp">{{ t('action.confirm') }}</button></div></div></div>
        <div v-else><button v-if="!auth.user.totp" class="btn tonal" @click="startTotp">{{ t('settings.totp.enable') }}</button><button v-else class="btn outlined danger" @click="disableTotp">{{ t('settings.totp.disable') }}</button></div></div>
    </section>
  </div>
</template>
<style scoped>
.page { padding: 24px 32px 64px; height: 100%; overflow: auto; display: flex; flex-direction: column; gap: 20px; max-width: 920px; } .wrap { flex-wrap: wrap; }
.code { font: 600 22px/32px ui-monospace, Menlo, monospace; letter-spacing: .08em; background: var(--md-surface-container-highest); padding: 8px 16px; border-radius: var(--r-md); word-break: break-all; }
.pathbox { background: var(--md-surface-container-highest); padding: 10px 14px; border-radius: var(--r-md); display: block; }
.plain { list-style: none; margin: 0; padding: 0; display: flex; flex-direction: column; gap: 4px; } .chip input { position: absolute; }
</style>
