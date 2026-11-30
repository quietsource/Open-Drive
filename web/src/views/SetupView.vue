<script setup>
import { ref, onMounted } from 'vue'
import { useRouter } from 'vue-router'
import { useAuth } from '../stores/auth'
import { get, post } from '../lib/api'
import { t } from '../lib/i18n'
const router = useRouter(); const auth = useAuth()
const email = ref(''); const password = ref(''); const code = ref(''); const folder = ref(''); const defaultFolder = ref(''); const err = ref(''); const busy = ref(false)
onMounted(async () => { try { defaultFolder.value = (await get('/api/v1/setup')).defaultFolder || '' } catch {} })
async function submit() {
  err.value = ''; busy.value = true
  try { await post('/api/v1/setup', { email: email.value, password: password.value, code: code.value, folder: folder.value }); auth.setupNeeded = false; await auth.refresh(); router.replace('/files') }
  catch (e) { err.value = e.message } finally { busy.value = false }
}
</script>
<template>
  <div class="wrap">
    <main class="card login">
      <div class="row"><img src="/icon.svg" width="48" height="48" alt="" /><h1>{{ t('setup.title') }}</h1></div>
      <p class="muted">{{ t('setup.intro') }}</p>
      <form class="col" @submit.prevent="submit">
        <label class="field"><input v-model="email" type="email" autocomplete="username" required autofocus placeholder=" " /><label>{{ t('auth.email') }}</label></label>
        <label class="field"><input v-model="password" type="password" autocomplete="new-password" minlength="10" required placeholder=" " /><label>{{ t('auth.newpassword') }}</label></label>
        <label v-if="!auth.admin" class="field"><input v-model="code" class="mono" required placeholder=" " autocapitalize="characters" spellcheck="false" /><label>{{ t('setup.code') }}</label></label>
        <p v-if="!auth.admin" class="muted help">{{ t('setup.code.hint') }}</p>
        <label class="field"><input v-model="folder" class="mono" placeholder=" " spellcheck="false" /><label>{{ t('setup.folder') }}</label></label>
        <p class="muted help">{{ t('setup.folder.hint', { path: defaultFolder }) }}</p>
        <p v-if="err" class="err-text" role="alert">{{ err }}</p>
        <button class="btn filled" :disabled="busy" type="submit">{{ t('setup.create') }}</button>
      </form>
    </main>
  </div>
</template>
<style scoped>
.wrap { height: 100%; display: grid; place-items: center; padding: 16px; overflow: auto; background: linear-gradient(160deg, var(--md-primary-container), var(--md-surface) 60%); }
.login { width: min(460px, 100%); padding: 32px; background: var(--card-bg); display: flex; flex-direction: column; gap: 18px; box-shadow: 0 4px 24px rgba(0,0,0,.12); }
</style>
