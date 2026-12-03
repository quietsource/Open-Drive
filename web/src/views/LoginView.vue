<script setup>
const location = window.location   // templates cannot see browser globals
import { ref, computed } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import Icon from '../components/Icon.vue'
import { useAuth } from '../stores/auth'
import { t, locale, setLocale, locales } from '../lib/i18n'
const route = useRoute(); const router = useRouter(); const auth = useAuth()
const tab = ref(route.name === 'invite' || route.query.code ? 'invite' : 'signin')
const email = ref(route.query.email || ''); const password = ref(''); const code = ref(route.query.code || ''); const totp = ref(''); const needTotp = ref(false)
// Opened from an emailed invite link: the address the admin invited is fixed and cannot be changed.
const fromLink = computed(() => tab.value === 'invite' && !!(route.query.email && route.query.code))
const err = ref(''); const busy = ref(false)
async function submit() {
  err.value = ''; busy.value = true
  try {
    if (tab.value === 'signin') await auth.login(email.value, password.value, totp.value)
    else await auth.redeem(email.value, code.value, password.value)
    router.replace(route.query.next && String(route.query.next).startsWith('/') ? String(route.query.next) : '/files')
  } catch (e) {
    if (e.status === 401 && /totp/i.test(e.message)) { needTotp.value = true } else err.value = e.message
  } finally { busy.value = false }
}
</script>
<template>
  <div class="wrap">
    <main class="card login">
      <div class="row head"><img src="/icon.svg" width="48" height="48" alt="" /><h1>{{ tab === 'invite' && fromLink ? t('auth.inviteTitle') : auth.instance }}</h1></div>
      <div class="tabs" role="tablist">
        <button role="tab" :aria-selected="tab === 'signin'" :class="{ sel: tab === 'signin' }" @click="tab = 'signin'; err = ''">{{ t('auth.signin') }}</button>
        <button role="tab" :aria-selected="tab === 'invite'" :class="{ sel: tab === 'invite' }" @click="tab = 'invite'; err = ''">{{ t('auth.redeem') }}</button>
      </div>
      <form class="col" @submit.prevent="submit">
        <label class="field"><input v-model="email" type="email" autocomplete="username" required placeholder=" " :autofocus="tab === 'signin'" :disabled="fromLink" :aria-disabled="fromLink" /><label>{{ t('auth.email') }}</label></label>
        <label v-if="tab === 'invite' && !fromLink" class="field"><input v-model="code" class="mono" autocomplete="one-time-code" required placeholder=" " autocapitalize="characters" spellcheck="false" /><label>{{ t('auth.code') }}</label></label>
        <label class="field"><input v-model="password" type="password" :autocomplete="tab === 'invite' ? 'new-password' : 'current-password'" required :minlength="tab === 'invite' ? 10 : 1" placeholder=" " /><label>{{ tab === 'invite' ? t('auth.newpassword') : t('auth.password') }}</label></label>
        <label v-if="needTotp" class="field"><input v-model="totp" inputmode="numeric" autocomplete="one-time-code" pattern="[0-9]{6}" required autofocus placeholder=" " /><label>{{ t('auth.totp') }}</label></label>
        <p v-if="tab === 'invite'" class="muted help">{{ fromLink ? t('auth.hint.linked') : t('auth.hint.invite') }} {{ t('auth.hint.password') }}</p>
        <p v-if="err" class="err-text" role="alert">{{ err }}</p>
        <button class="btn filled" :disabled="busy" type="submit">{{ tab === 'signin' ? t('auth.signin') : t('auth.create') }}</button>
      </form>
      <p class="muted help"><a :href="`http://${location.hostname}:7777/pair`">{{ t('cert.link') }}</a></p>
      <label class="lang muted"><Icon name="material-symbols:language" :size="18" />
        <select :value="locale" :aria-label="t('settings.language')" @change="setLocale($event.target.value)"><option v-for="[k, n] in locales" :key="k" :value="n">{{ n }}</option></select></label>
    </main>
  </div>
</template>
<style scoped>
.wrap { height: 100%; display: grid; place-items: center; padding: 16px; overflow: auto; background: linear-gradient(160deg, var(--md-primary-container), var(--md-surface) 60%); }
.login { width: min(440px, 100%); padding: 32px; background: var(--card-bg); display: flex; flex-direction: column; gap: 20px; box-shadow: 0 4px 24px rgba(0,0,0,.12); }
.tabs { display: flex; border-bottom: 1px solid var(--md-outline-variant); } .tabs button { flex: 1; height: 48px; border: 0; background: transparent; cursor: pointer; font-weight: 500; color: var(--md-on-surface-variant); border-bottom: 3px solid transparent; }
.tabs .sel { color: var(--md-primary); border-bottom-color: var(--md-primary); }
.lang { display: flex; gap: 8px; align-items: center; justify-content: center; } .lang select { border: 0; background: transparent; color: inherit; font: inherit; }
input:disabled { opacity: .65; }
</style>
