<script setup>
import { ref, watch, computed } from 'vue'
import Icon from './Icon.vue'
import { get, post, encodePath } from '../lib/api'
import { t } from '../lib/i18n'
import { bytes, when, kindIcon, parentOf } from '../lib/format'
import { useUi } from '../stores/ui'
const props = defineProps({ nodes: Array, owner: Number, dir: Object })
const emit = defineEmits(['restored', 'close'])
const ui = useUi()
const meta = ref(null)
const one = computed(() => (props.nodes.length === 1 ? props.nodes[0] : null))
watch(one, async (n) => {
  meta.value = null
  if (n && n.kind === 'file') { try { meta.value = await get(`/api/v1/meta${encodePath(n.path)}${props.owner ? `?as=${props.owner}` : ''}`) } catch {} }
}, { immediate: true })
async function restore(v) {
  await post(`/api/v1/versions?path=${encodeURIComponent(one.value.path)}${props.owner ? `&as=${props.owner}` : ''}`, { id: v.id })
  ui.toast(t('toast.restored')); emit('restored')
}
const total = computed(() => props.nodes.reduce((a, n) => a + (n.size || 0), 0))
</script>
<template>
  <aside class="pane" :aria-label="t('details.title')">
    <header class="row"><h3 class="grow">{{ t('details.title') }}</h3><button class="icon-btn" :aria-label="t('action.close')" @click="emit('close')"><Icon name="material-symbols:close" /></button></header>
    <div v-if="!nodes.length" class="muted pad col">
      <p>{{ t('details.nothing') }}</p>
      <dl v-if="dir"><dt>{{ t('details.location') }}</dt><dd class="mono">{{ dir.path }}</dd></dl>
    </div>
    <div v-else-if="one" class="pad col">
      <div class="hero"><Icon :name="kindIcon(one)" :size="56" /></div>
      <h3 class="ellipsis" :title="one.name">{{ one.name }}</h3>
      <dl>
        <dt>{{ t('details.type') }}</dt><dd>{{ one.kind === 'dir' ? 'Folder' : one.mime.split(';')[0] }}</dd>
        <dt>{{ t('details.location') }}</dt><dd class="mono">{{ parentOf(one.path) }}</dd>
        <dt v-if="one.kind === 'file'">{{ t('details.size') }}</dt><dd v-if="one.kind === 'file'">{{ bytes(one.size) }} <span class="muted">({{ one.size.toLocaleString() }} B)</span></dd>
        <dt>{{ t('details.modified') }}</dt><dd>{{ when(one.mtime, true) }}</dd>
        <template v-if="meta"><dt>{{ t('details.chunks') }}</dt><dd>{{ meta.chunks?.length ?? 0 }}</dd></template>
      </dl>
      <template v-if="meta">
        <h3>{{ t('details.versions') }}</h3>
        <p v-if="!meta.versions.length" class="muted">{{ t('details.noVersions') }}</p>
        <ul class="vers"><li v-for="v in meta.versions" :key="v.id" class="row"><div class="grow"><div>{{ when(v.ts * 1000, true) }}</div><div class="muted">{{ bytes(v.size) }} · {{ v.reason }}</div></div>
          <button class="btn sm" @click="restore(v)">{{ t('action.restore') }}</button></li></ul>
      </template>
    </div>
    <div v-else class="pad col"><h3>{{ t('files.selected', { n: nodes.length }) }}</h3><p class="muted">{{ bytes(total) }}</p></div>
  </aside>
</template>
<style scoped>
.pane { width: 340px; flex: none; border-inline-start: 1px solid var(--md-outline-variant); overflow: auto; background: var(--md-surface); }
header { padding: 8px 8px 8px 20px; } .pad { padding: 16px 20px; }
.hero { display: grid; place-items: center; height: 120px; border-radius: var(--r-lg); background: var(--md-surface-container); color: var(--md-primary); }
dl { display: grid; grid-template-columns: 90px 1fr; gap: 8px 12px; margin: 0; } dt { color: var(--md-on-surface-variant); } dd { margin: 0; word-break: break-word; }
.vers { list-style: none; margin: 0; padding: 0; display: flex; flex-direction: column; gap: 8px; }
@media (max-width: 1100px) { .pane { position: absolute; inset-block: 0; inset-inline-end: 0; z-index: 20; box-shadow: -4px 0 16px rgba(0,0,0,.2); } }
</style>
