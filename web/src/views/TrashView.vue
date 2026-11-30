<script setup>
import { ref, onMounted } from 'vue'
import Icon from '../components/Icon.vue'
import Dialog from '../components/Dialog.vue'
import { get, post } from '../lib/api'
import { useUi } from '../stores/ui'
import { t } from '../lib/i18n'
import { bytes, when, kindIcon, parentOf } from '../lib/format'
const ui = useUi(); const items = ref([]); const confirm = ref(null)
const load = async () => { items.value = (await get('/api/v1/trash')).entries }
onMounted(load)
async function act(action, n) { try { await post('/api/v1/trash', { action, path: n?.path, id: n?.id }); if (action === 'restore') ui.toast(t('toast.restored')); await load() } catch (e) { ui.toast(e.message, 'error') } finally { confirm.value = null } }
</script>
<template>
  <div class="page">
    <header class="row"><h2 class="grow">{{ t('trash.title') }}</h2><button v-if="items.length" class="btn outlined danger" @click="confirm = { action: 'empty' }">{{ t('trash.emptyAction') }}</button></header>
    <div v-if="!items.length" class="empty muted"><Icon name="material-symbols:delete-outline" :size="72" /><h3>{{ t('trash.empty') }}</h3></div>
    <ul v-else class="list" role="list">
      <li v-for="n in items" :key="n.id" class="row it"><Icon :name="kindIcon(n)" />
        <div class="grow"><b>{{ n.name }}</b><div class="muted mono">{{ parentOf(n.path) }}</div></div>
        <span class="muted">{{ n.kind === 'dir' ? '' : bytes(n.size) }}</span><span class="muted">{{ t('trash.deleted', { when: when(n.deleted_at * 1000) }) }}</span>
        <button class="btn sm" @click="act('restore', n)">{{ t('action.restore') }}</button>
        <button class="icon-btn" :aria-label="t('action.deleteForever')" @click="confirm = { action: 'purge', n }"><Icon name="material-symbols:delete-forever" /></button></li>
    </ul>
    <Dialog v-if="confirm" :title="confirm.action === 'empty' ? t('trash.emptyAction') : t('action.deleteForever')" @close="confirm = null">
      <p>{{ confirm.n?.name }}</p>
      <template #actions><button class="btn" @click="confirm = null">{{ t('action.cancel') }}</button><button class="btn filled danger" @click="act(confirm.action, confirm.n)">{{ t('action.deleteForever') }}</button></template>
    </Dialog>
  </div>
</template>
<style scoped>
.page { padding: 24px; height: 100%; overflow: auto; display: flex; flex-direction: column; gap: 16px; } .list { list-style: none; margin: 0; padding: 0; } .it { padding: 10px 16px; border-bottom: 1px solid var(--md-outline-variant); }
.empty { flex: 1; display: flex; flex-direction: column; align-items: center; justify-content: center; gap: 8px; }
</style>
