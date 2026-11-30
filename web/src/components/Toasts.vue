<script setup>
import { useUi } from '../stores/ui'
const ui = useUi()
</script>
<template>
  <div class="toasts" role="status" aria-live="polite">
    <div v-for="t in ui.toasts" :key="t.id" class="toast" :class="t.kind" @click="ui.dismiss(t.id)">{{ t.text }}</div>
  </div>
</template>
<style scoped>
.toasts { position: fixed; inset-block-end: 16px; inset-inline-start: 50%; translate: -50% 0; z-index: 60; display: flex; flex-direction: column; gap: 8px; align-items: center; pointer-events: none; }
.toast { pointer-events: auto; background: var(--md-inverse-surface); color: var(--md-inverse-on-surface); padding: 14px 16px; border-radius: var(--r-xs); min-width: 240px; max-width: min(560px, 92vw); box-shadow: 0 3px 8px rgba(0,0,0,.3); animation: rise .25s var(--ease-em); cursor: pointer; }
.toast.error { background: var(--md-error); color: var(--md-on-error); }
</style>
