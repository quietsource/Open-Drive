<script setup>
import { ref, computed } from 'vue'
import Icon from './Icon.vue'
import { useUploads } from '../stores/uploads'
import { t } from '../lib/i18n'
import { bytes } from '../lib/format'
const up = useUploads(); const open = ref(true)
const pct = computed(() => { const x = up.totals; return x.size ? Math.min(100, Math.round((x.loaded / x.size) * 100)) : 0 })
const failed = computed(() => up.stats.failed)
const finished = computed(() => up.stats.done + up.stats.failed)
const more = computed(() => Math.max(0, up.stats.queued + up.stats.uploading + up.stats.failed - up.view.length))
</script>
<template>
  <section v-if="up.has" class="tray" aria-live="polite" :aria-label="t('upload.title', { n: up.active })">
    <header class="row" @click="open = !open">
      <h3 class="grow">{{ up.active ? t('upload.title', { n: up.active }) : failed ? t('upload.failed') : t('upload.done') }}</h3>
      <span class="muted">{{ pct }}%</span>
      <button v-if="failed" class="btn sm" @click.stop="up.retryAll()">{{ t('upload.retryAll') }}</button>
      <button v-if="finished && !up.active || failed" class="btn sm" @click.stop="up.clear()">{{ t('upload.clear') }}</button>
      <button class="icon-btn" :aria-label="open ? '−' : '+'"><Icon :name="open ? 'material-symbols:keyboard-arrow-down' : 'material-symbols:keyboard-arrow-up'" /></button>
    </header>
    <div class="prog"><i :style="{ width: pct + '%' }" /></div>
    <ul v-if="open">
      <li v-for="i in up.view" :key="i.id" class="row">
        <Icon :name="i.status === 'done' ? 'material-symbols:check-circle' : i.status === 'failed' ? 'material-symbols:error' : 'material-symbols:upload'" :size="20" :class="i.status" />
        <span class="grow ellipsis" :title="i.path">{{ i.name }}</span>
        <span v-if="i.status === 'failed'" class="err-text ellipsis" :title="i.error">{{ i.error }}</span>
        <button v-if="i.status === 'failed'" class="btn sm" @click="up.retry(i)">{{ t('upload.retry') }}</button>
        <span v-else class="muted">{{ i.status === 'queued' ? t('upload.queued') : bytes(i.size) }}</span>
      </li>
      <li v-if="more" class="muted">{{ t('upload.more', { n: more }) }}</li>
    </ul>
  </section>
</template>
<style scoped>
.tray { position: fixed; inset-block-end: 16px; inset-inline-end: 16px; z-index: 35; width: min(400px, calc(100vw - 32px)); background: var(--float-bg); border: 1px solid var(--float-border); border-radius: 24px; box-shadow: var(--float-shadow); overflow: hidden; }
header { padding: 8px 8px 8px 20px; cursor: pointer; }
.prog { height: 4px; background: var(--md-surface-container-highest); } .prog i { display: block; height: 100%; background: var(--md-primary); transition: width .2s linear; }
ul { list-style: none; margin: 0; padding: 4px 0; max-height: 240px; overflow: auto; } li { padding: 6px 20px; font-size: 13px; }
.done { color: #2e9e5b; } .failed { color: var(--md-error); }
</style>
