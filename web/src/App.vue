<script setup>
import { computed } from 'vue'
import { useRoute } from 'vue-router'
import AppShell from './components/AppShell.vue'
import Toasts from './components/Toasts.vue'
import { useAuth } from './stores/auth'
const route = useRoute(); const auth = useAuth()
const bare = computed(() => route.meta.public || !auth.authed)
</script>
<template>
  <router-view v-if="bare" />
  <AppShell v-else><router-view /></AppShell>
  <Toasts />
</template>
