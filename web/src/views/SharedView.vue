<script setup>
import { ref, onMounted } from 'vue'
import { useRouter } from 'vue-router'
import Icon from '../components/Icon.vue'
import { get, del } from '../lib/api'
import { useUi } from '../stores/ui'
import { t } from '../lib/i18n'
const router = useRouter(); const ui = useUi(); const d = ref({ by_me: [], with_me: [] })
const load = async () => { d.value = await get('/api/v1/share') }
onMounted(load)
const open = (s) => router.push({ name: 'files', params: { path: s.path.split('/').filter(Boolean) }, query: { as: s.owner } })
async function remove(s) { await del(`/api/v1/share?id=${s.id}`); ui.toast(t('toast.saved')); load() }
</script>
<template>
  <div class="page">
    <section><h2>{{ t('shares.withMe') }}</h2>
      <p v-if="!d.with_me.length" class="muted">{{ t('shares.none') }}</p>
      <ul class="list" role="list"><li v-for="s in d.with_me" :key="s.id" class="row it"><Icon name="material-symbols:folder-shared" />
        <button class="link grow" @click="open(s)"><b>{{ s.path }}</b> <span class="muted">· {{ s.email }}</span></button><span class="badge">{{ t('perm.' + s.perm) }}</span></li></ul></section>
    <section><h2>{{ t('shares.byMe') }}</h2>
      <p v-if="!d.by_me.length" class="muted">{{ t('shares.none') }}</p>
      <ul class="list" role="list"><li v-for="s in d.by_me" :key="s.id" class="row it"><Icon name="material-symbols:person" />
        <div class="grow"><b>{{ s.path }}</b> <span class="muted">→ {{ s.email }}</span></div><span class="badge">{{ t('perm.' + s.perm) }}</span>
        <button class="btn sm" @click="remove(s)">{{ t('shares.remove') }}</button></li></ul></section>
  </div>
</template>
<style scoped>
.page { padding: 24px; height: 100%; overflow: auto; display: flex; flex-direction: column; gap: 32px; } .list { list-style: none; margin: 8px 0 0; padding: 0; } .it { padding: 12px 16px; border-bottom: 1px solid var(--md-outline-variant); }
.link { border: 0; background: transparent; cursor: pointer; text-align: start; font: inherit; color: inherit; }
</style>
