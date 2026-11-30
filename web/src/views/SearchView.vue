<script setup>
import { ref, watch } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import Icon from '../components/Icon.vue'
import { get } from '../lib/api'
import { t } from '../lib/i18n'
import { bytes, when, kindIcon, parentOf } from '../lib/format'
const route = useRoute(); const router = useRouter()
const results = ref([]); const loading = ref(false)
watch(() => route.query.q, async (q) => { if (!q) return; loading.value = true; try { results.value = (await get('/api/v1/search?q=' + encodeURIComponent(q))).results } finally { loading.value = false } }, { immediate: true })
const open = (n) => router.push({ name: 'files', params: { path: (n.kind === 'dir' ? n.path : parentOf(n.path)).split('/').filter(Boolean) } })
</script>
<template>
  <div class="page">
    <h2>{{ t('search.results', { n: results.length, q: route.query.q }) }}</h2>
    <ul class="list" role="list">
      <li v-for="n in results" :key="n.id"><button class="res" @click="open(n)"><Icon :name="kindIcon(n)" /><span class="grow col0"><b class="ellipsis">{{ n.name }}</b><span class="muted ellipsis mono">{{ parentOf(n.path) }}</span></span>
        <span class="muted">{{ n.kind === 'dir' ? '' : bytes(n.size) }}</span><span class="muted">{{ when(n.mtime) }}</span></button></li>
    </ul>
  </div>
</template>
<style scoped>
.page { padding: 24px; height: 100%; overflow: auto; display: flex; flex-direction: column; gap: 16px; } .list { list-style: none; margin: 0; padding: 0; }
.res { display: flex; align-items: center; gap: 16px; width: 100%; padding: 10px 16px; border: 0; background: transparent; border-radius: var(--r-md); cursor: pointer; text-align: start; } .res:hover { background: var(--md-surface-container); }
.col0 { display: flex; flex-direction: column; min-width: 0; }
</style>
