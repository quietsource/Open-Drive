<script setup>
import { ref, watch, computed, onMounted, onBeforeUnmount } from 'vue'
import Icon from './Icon.vue'
import { fileUrl } from '../lib/api'
import { t } from '../lib/i18n'
import { bytes, previewKind } from '../lib/format'
const props = defineProps({ items: Array, index: Number, owner: Number })
const emit = defineEmits(['close', 'nav'])
const node = computed(() => props.items[props.index])
const kind = computed(() => previewKind(node.value))
const url = computed(() => fileUrl(node.value.path, props.owner))
const text = ref(''); const truncated = ref(false); const lines = computed(() => text.value.split('\n'))
let ctl
watch(node, async (n) => {
  text.value = ''; truncated.value = false; ctl?.abort()
  if (previewKind(n) === 'text') {
    ctl = new AbortController()
    try {
      const r = await fetch(fileUrl(n.path, props.owner), { headers: { Range: 'bytes=0-1048575' }, signal: ctl.signal })
      text.value = await r.text(); truncated.value = n.size > 1048576
    } catch {}
  }
}, { immediate: true })
function key(e) {
  if (e.key === 'Escape') emit('close')
  else if (e.key === 'ArrowRight' || e.key === 'ArrowLeft') { const d = (e.key === 'ArrowRight') !== (document.dir === 'rtl') ? 1 : -1; emit('nav', d) }
}
onMounted(() => { addEventListener('keydown', key); document.body.style.overflow = 'hidden' })
onBeforeUnmount(() => { removeEventListener('keydown', key); ctl?.abort() })
</script>
<template>
  <Teleport to="body">
    <div class="pv" role="dialog" aria-modal="true" :aria-label="node.name">
      <header class="row">
        <button class="icon-btn" :aria-label="t('action.close')" @click="emit('close')" autofocus><Icon name="material-symbols:close" /></button>
        <h3 class="grow ellipsis">{{ node.name }}</h3><span class="muted">{{ bytes(node.size) }}</span>
        <button class="icon-btn" :aria-label="'‹'" :disabled="index === 0" @click="emit('nav', -1)"><Icon name="material-symbols:chevron-left" /></button>
        <button class="icon-btn" :aria-label="'›'" :disabled="index === items.length - 1" @click="emit('nav', 1)"><Icon name="material-symbols:chevron-right" /></button>
        <a class="icon-btn" :href="fileUrl(node.path, owner, 'download=1')" :aria-label="t('action.download')" download><Icon name="material-symbols:download" /></a>
      </header>
      <div class="stage" @click.self="emit('close')">
        <img v-if="kind === 'image'" :src="url" :alt="node.name" />
        <video v-else-if="kind === 'video'" :src="url" controls autoplay playsinline />
        <audio v-else-if="kind === 'audio'" :src="url" controls autoplay />
        <iframe v-else-if="kind === 'pdf'" :src="url" :title="node.name" />
        <div v-else-if="kind === 'text'" class="code" tabindex="0"><table><tbody><tr v-for="(l, i) in lines" :key="i"><td class="ln">{{ i + 1 }}</td><td><pre>{{ l }}</pre></td></tr></tbody></table>
          <p v-if="truncated" class="muted trunc">{{ t('preview.truncated') }}</p></div>
        <div v-else class="none"><Icon name="material-symbols:draft" :size="64" /><p>{{ t('preview.unsupported') }}</p>
          <a class="btn filled" :href="fileUrl(node.path, owner, 'download=1')" download>{{ t('action.download') }}</a></div>
      </div>
    </div>
  </Teleport>
</template>
<style scoped>
.pv { position: fixed; inset: 0; z-index: 55; display: flex; flex-direction: column; background: color-mix(in srgb, var(--md-scrim) 88%, transparent); color: #fff; animation: fade .2s; }
header { padding: 8px 16px; background: linear-gradient(#0008, transparent); } header .icon-btn, header a { color: #fff; } header .muted { color: #ddd; }
.stage { flex: 1; min-height: 0; display: grid; place-items: center; padding: 8px 16px 16px; }
img, video { max-width: 100%; max-height: 100%; object-fit: contain; border-radius: var(--r-sm); } iframe { width: min(1000px, 100%); height: 100%; border: 0; background: #fff; border-radius: var(--r-sm); }
.code { width: min(1000px, 100%); height: 100%; overflow: auto; background: var(--md-surface); color: var(--md-on-surface); border-radius: var(--r-md); padding: 12px; font: 13px/20px ui-monospace, Menlo, Consolas, monospace; }
.code pre { margin: 0; white-space: pre-wrap; word-break: break-word; font: inherit; } .ln { color: var(--md-outline); text-align: end; padding-inline-end: 12px; user-select: none; vertical-align: top; width: 1%; } .trunc { padding: 12px; }
.none { display: flex; flex-direction: column; align-items: center; gap: 16px; }
</style>
