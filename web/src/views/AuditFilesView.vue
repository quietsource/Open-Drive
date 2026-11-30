<script setup>
import { ref, onMounted } from 'vue'
import { useRouter } from 'vue-router'
import Icon from '../components/Icon.vue'
import { get } from '../lib/api'
import { useAuth } from '../stores/auth'
import { t } from '../lib/i18n'
const router = useRouter(); const auth = useAuth(); const users = ref([]); const err = ref(''); const loaded = ref(false)
onMounted(async () => { try { users.value = (await get('/api/v1/admin/users')).users.filter((u) => u.id !== auth.user.id && u.state !== 'invited') } catch (e) { err.value = e.message } finally { loaded.value = true } })
const open = (u) => router.push({ name: 'files', params: { path: [] }, query: { as: u.id, audit: '1', who: u.email } })
</script>
<template>
  <div class="page">
    <h1>{{ t('audit.title') }}</h1>
    <p class="muted intro"><Icon name="material-symbols:visibility" :size="20" /> {{ t('audit.intro') }}</p>
    <p v-if="err" class="err-text" role="alert">{{ err }}</p>
    <p v-if="loaded && !users.length && !err" class="muted">{{ t('audit.none') }}</p>
    <ul class="list" role="list">
      <li v-for="u in users" :key="u.id" class="card row">
        <div class="avatar">{{ u.email[0].toUpperCase() }}</div>
        <div class="grow"><b>{{ u.email }}</b> <span class="badge">{{ t('role.' + u.role) }}</span> <span v-if="!u.folder_online" class="badge warn">{{ t('admin.folder.offline') }}</span>
          <div class="muted mono">{{ u.folder }}</div></div>
        <button class="btn tonal" :disabled="!u.folder_online" @click="open(u)"><Icon name="material-symbols:folder-open" />{{ t('audit.browse') }}</button>
      </li>
    </ul>
  </div>
</template>
<style scoped>
.page { padding: 24px 32px 64px; height: 100%; overflow: auto; display: flex; flex-direction: column; gap: 16px; max-width: 920px; }
.intro { display: flex; gap: 8px; align-items: flex-start; } .list { list-style: none; margin: 0; padding: 0; display: flex; flex-direction: column; gap: 12px; }
.avatar { width: 40px; height: 40px; border-radius: 50%; background: var(--md-primary-container); color: var(--md-on-primary-container); display: grid; place-items: center; font-weight: 500; flex: none; }
</style>
