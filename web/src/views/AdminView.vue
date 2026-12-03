<script setup>
import { ref, computed, onMounted } from 'vue'
import Icon from '../components/Icon.vue'
import Dialog from '../components/Dialog.vue'
import QrCode from '../components/QrCode.vue'
import { get, post, del, patch } from '../lib/api'
import { useUi } from '../stores/ui'
import { useAuth } from '../stores/auth'
import { t } from '../lib/i18n'
import { when, bytes } from '../lib/format'
const ui = useUi(); const auth = useAuth()
const tab = ref('users'); const users = ref([]); const devices = ref([]); const status = ref(null); const audit = ref([])
const add = ref({ email: '', role: 'member' }); const err = ref(''); const invite = ref(null); const pair = ref(null); const folderDlg = ref(null); const browse = ref({ admin_browse: false, can_change: false })
const load = async () => {
  users.value = (await get('/api/v1/admin/users')).users
  devices.value = (await get('/api/v1/admin/devices')).devices
  status.value = await get('/api/v1/admin/status')
  browse.value = await get('/api/v1/admin/settings')
}
async function setBrowse(on) { try { browse.value = await post('/api/v1/admin/settings', { admin_browse: on }); await auth.refresh(); ui.toast(t('toast.saved')) } catch (e) { ui.toast(e.message, 'error'); browse.value = await get('/api/v1/admin/settings') } }
onMounted(load)
const loadAudit = async () => { audit.value = (await get('/api/v1/admin/audit?n=300')).events.reverse() }
async function addUser() { err.value = ''; try { const r = await post('/api/v1/admin/users', add.value); invite.value = { ...r }; add.value.email = ''; await load() } catch (e) { err.value = e.message } }
async function reinvite(u) { invite.value = { email: u.email, ...(await post('/api/v1/admin/users/reinvite', { id: u.id })) } }
async function setRole(u, role) { try { await patch('/api/v1/admin/users', { id: u.id, role }); await load() } catch (e) { ui.toast(e.message, 'error'); await load() } }
async function setState(u, state) { try { await patch('/api/v1/admin/users', { id: u.id, state }); await load() } catch (e) { ui.toast(e.message, 'error') } }
async function remove(u) { if (!confirm(`${t('admin.remove')} ${u.email}?`)) return; try { await del('/api/v1/admin/users?id=' + u.id); await load() } catch (e) { ui.toast(e.message, 'error') } }
async function revoke(d) { await del('/api/v1/admin/devices?id=' + d.id); await load() }
async function makePair(u) { pair.value = { email: u.email, ...(await post('/api/v1/admin/pair', { id: u.id })) } }
async function saveFolder() { try { await patch('/api/v1/admin/users', { id: folderDlg.value.u.id, folder: folderDlg.value.path.trim() }); folderDlg.value = null; await load(); ui.toast(t('toast.saved')) } catch (e) { folderDlg.value.err = e.message } }
async function gc() { const r = await post('/api/v1/admin/gc'); ui.toast(`${r.removed_blocks + r.removed_packed} chunks · ${bytes(r.bytes)}`) }
const copy = async (s) => { await navigator.clipboard?.writeText(s); ui.toast(t('common.copied')) }
const pick = (k) => { tab.value = k; if (k === 'audit') loadAudit() }
</script>
<template>
  <div class="page">
    <header class="row"><h1 class="grow">{{ t('admin.title') }}</h1><button class="btn tonal" @click="gc"><Icon name="material-symbols:cleaning-services" />{{ t('admin.gc') }}</button></header>
    <div class="tabs" role="tablist"><button v-for="k in ['users', 'devices', 'status', 'audit']" :key="k" role="tab" :aria-selected="tab === k" :class="{ sel: tab === k }" @click="pick(k)">{{ t('admin.' + k) }}</button></div>
    <section v-if="tab === 'users'" class="col">
      <div class="card row">
        <div class="grow"><h3>{{ t('admin.browse.title') }}</h3><p class="muted">{{ t('admin.browse.body') }}</p><p v-if="!browse.can_change" class="muted">{{ t('admin.browse.owner') }}</p></div>
        <label class="switch"><input type="checkbox" :checked="browse.admin_browse" :disabled="!browse.can_change" :aria-label="t('admin.browse.title')" @change="setBrowse($event.target.checked)" /><span /></label>
      </div>
      <form class="card row wrap" @submit.prevent="addUser"><label class="field grow" style="min-width: 240px"><input v-model="add.email" type="email" required placeholder=" " /><label>{{ t('auth.email') }}</label></label>
        <label class="field" style="width: 200px"><select v-model="add.role"><option v-for="r in ['member', 'admin', 'guest', 'owner']" :key="r" :value="r">{{ t('role.' + r) }}</option></select><label>{{ t('admin.role') }}</label></label>
        <button class="btn filled" type="submit"><Icon name="material-symbols:person-add" />{{ t('admin.addEmail') }}</button></form>
      <p v-if="err" class="err-text" role="alert">{{ err }}</p>
      <table class="t"><thead><tr><th>{{ t('auth.email') }}</th><th>{{ t('admin.role') }}</th><th>Status</th><th>{{ t('admin.folder') }}</th><th /></tr></thead><tbody>
        <tr v-for="u in users" :key="u.id"><td><b>{{ u.email }}</b> <span v-if="u.totp" class="badge ok">2FA</span></td>
          <td><select :value="u.role" :aria-label="t('admin.role')" @change="setRole(u, $event.target.value)"><option v-for="r in ['owner', 'admin', 'member', 'guest']" :key="r" :value="r">{{ t('role.' + r) }}</option></select></td>
          <td><span class="badge" :class="u.state === 'active' ? 'ok' : u.state === 'disabled' ? 'warn' : ''">{{ t('admin.state.' + u.state) }}</span></td>
          <td class="folder"><span class="mono">{{ u.folder }}</span> <span v-if="!u.folder_online" class="badge warn">{{ t('admin.folder.offline') }}</span><br /><button class="link" @click="folderDlg = { u, path: u.folder_custom ? u.folder : '', err: '' }">{{ t('admin.folder.change') }}</button></td>
          <td><div class="acts"><button v-if="u.state === 'invited'" class="btn sm" @click="reinvite(u)">{{ t('admin.reinvite') }}</button><button v-if="u.state === 'active'" class="btn sm" @click="makePair(u)">{{ t('admin.pair') }}</button>
            <button v-if="u.state !== 'invited' && u.id !== auth.user.id" class="btn sm" @click="setState(u, u.state === 'active' ? 'disabled' : 'active')">{{ u.state === 'active' ? t('admin.disable') : t('admin.enable') }}</button>
            <button v-if="u.id !== auth.user.id" class="icon-btn" :aria-label="t('admin.remove')" @click="remove(u)"><Icon name="material-symbols:delete" /></button></div></td></tr></tbody></table>
    </section>
    <section v-if="tab === 'devices'"><table class="t"><thead><tr><th>{{ t('admin.devices') }}</th><th>{{ t('auth.email') }}</th><th>{{ t('admin.lastSeen') }}</th><th /></tr></thead><tbody>
      <tr v-for="d in devices" :key="d.id"><td><b>{{ d.name }}</b><div class="mono muted">{{ d.fingerprint.slice(0, 16) }}…</div></td><td>{{ d.email }}</td><td>{{ d.last_seen ? when(d.last_seen * 1000, true) : t('admin.never') }}</td>
        <td><span v-if="d.revoked" class="badge warn">revoked</span><button v-else class="btn sm danger" @click="revoke(d)">{{ t('admin.revoke') }}</button></td></tr></tbody></table></section>
    <section v-if="tab === 'status' && status" class="col"><div class="card col">
      <dl class="kv"><dt>{{ t('admin.fingerprint') }}</dt><dd class="mono">{{ status.ca_fingerprint }}</dd><dt>Host</dt><dd>{{ status.hostname }} · {{ status.addresses.join(', ') }}</dd>
        <dt>Ports</dt><dd>https {{ status.ports.tls }} · admin {{ status.ports.admin }} · redirect {{ status.ports.http }}</dd><dt>TLS</dt><dd>{{ status.tls.min }} only<span v-if="status.tls.pq_hybrid"> · post-quantum hybrid</span></dd>
        <dt>{{ t('admin.appdata') }}</dt><dd class="mono">{{ status.app_data }}</dd><dt>{{ t('admin.filesdir') }}</dt><dd class="mono">{{ status.files_dir }}</dd><dt>Version</dt><dd>{{ status.version }}</dd><dt>{{ t('admin.users') }}</dt><dd>{{ status.users }}</dd><dt>{{ t('admin.devices') }}</dt><dd>{{ status.devices }}</dd><dt>Files</dt><dd>{{ status.files }} · {{ bytes(status.stored_bytes) }}</dd></dl></div></section>
    <section v-if="tab === 'audit'"><table class="t"><tbody><tr v-for="(e, i) in audit" :key="i"><td class="muted">{{ when(e.ts * 1000, true) }}</td><td><code>{{ e.event }}</code></td><td>{{ e.user }}</td><td class="muted">{{ e.ip }}</td><td class="muted ellipsis">{{ e.detail }}</td></tr></tbody></table></section>

    <Dialog v-if="folderDlg" :title="t('admin.folder.title', { email: folderDlg.u.email })" @close="folderDlg = null">
      <p class="muted">{{ t('admin.folder.hint') }}</p>
      <form id="folderform" @submit.prevent="saveFolder"><label class="field"><input v-model="folderDlg.path" class="mono" required autofocus placeholder=" " spellcheck="false" /><label>{{ t('admin.folder') }}</label></label></form>
      <p v-if="folderDlg.err" class="err-text" role="alert">{{ folderDlg.err }}</p>
      <template #actions><button class="btn" @click="folderDlg = null">{{ t('action.cancel') }}</button><button class="btn filled" form="folderform" type="submit">{{ t('action.save') }}</button></template></Dialog>
    <Dialog v-if="invite" :title="t('admin.invite.created', { email: invite.email })" @close="invite = null">
      <p class="muted">{{ t('admin.invite.hint', { min: 10 }) }}</p>
      <p><a :href="invite.invite_link" class="mono">{{ invite.invite_link }}</a></p>
      <div class="row"><button class="btn tonal" @click="copy(invite.invite_link)"><Icon name="material-symbols:link" />{{ t('admin.invite.link') }}</button>
        <code class="code grow">{{ invite.invite_code }}</code><button class="icon-btn" :aria-label="t('common.copy')" @click="copy(invite.invite_code)"><Icon name="material-symbols:content-copy" /></button></div>
      <p v-if="invite.emailed" class="badge ok">{{ t('admin.invite.emailed') }}</p>
      <p v-else class="muted">{{ t('admin.invite.noemail') }}</p>
      <template #actions><button class="btn filled" @click="invite = null">{{ t('action.close') }}</button></template></Dialog>
    <Dialog v-if="pair" :title="t('admin.pair') + ' — ' + pair.email" wide @close="pair = null">
      <div class="row wrap"><QrCode :value="pair.uri" :size="240" /><div class="col" style="flex:1; min-width: 240px"><code class="code">{{ pair.code }}</code><p class="muted">{{ t('settings.devices.hint') }}</p><span class="muted">{{ t('admin.fingerprint') }}</span><span class="mono">{{ pair.ca_fingerprint }}</span></div></div></Dialog>
  </div>
</template>
<style scoped>
.page { padding: 24px 32px 64px; height: 100%; overflow: auto; display: flex; flex-direction: column; gap: 20px; } .wrap { flex-wrap: wrap; }
.tabs { display: flex; border-bottom: 1px solid var(--md-outline-variant); } .tabs button { height: 48px; padding: 0 24px; border: 0; background: transparent; cursor: pointer; font-weight: 500; color: var(--md-on-surface-variant); border-bottom: 3px solid transparent; } .tabs .sel { color: var(--md-primary); border-bottom-color: var(--md-primary); }
.acts { display: flex; gap: 8px; justify-content: flex-end; align-items: center; } select { background: transparent; color: inherit; border: 1px solid var(--md-outline-variant); border-radius: var(--r-sm); padding: 6px 8px; font: inherit; }
.code { font: 600 22px/32px ui-monospace, Menlo, monospace; letter-spacing: .06em; background: var(--md-surface-container-highest); padding: 8px 16px; border-radius: var(--r-md); word-break: break-all; }
.folder { min-width: 260px; max-width: 380px; } .folder .mono { font-size: 12px; word-break: break-all; } .acts .btn { white-space: nowrap; } .link { border: 0; background: transparent; padding: 0; cursor: pointer; color: var(--md-primary); font: 500 13px var(--font); }
.kv { display: grid; grid-template-columns: 200px 1fr; gap: 10px 16px; margin: 0; } .kv dt { color: var(--md-on-surface-variant); } .kv dd { margin: 0; }
</style>
