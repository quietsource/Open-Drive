<script setup>
import { onMounted, onBeforeUnmount, ref } from 'vue'
import { t } from '../lib/i18n'
const props = defineProps({ title: String, wide: Boolean, labelledby: { type: String, default: 'dlg-title' } })
const emit = defineEmits(['close'])
const el = ref(null); let prev = null
onMounted(() => { prev = document.activeElement; (el.value.querySelector('[autofocus]') || el.value.querySelector('input,button,select,textarea'))?.focus() })
onBeforeUnmount(() => prev?.focus?.())
function key(e) {
  if (e.key === 'Escape') { e.stopPropagation(); emit('close') }
  if (e.key === 'Tab') {   // focus trap
    const f = [...el.value.querySelectorAll('button,[href],input,select,textarea,[tabindex]:not([tabindex="-1"])')].filter((x) => !x.disabled)
    if (!f.length) return
    const first = f[0], last = f[f.length - 1]
    if (e.shiftKey && document.activeElement === first) { e.preventDefault(); last.focus() }
    else if (!e.shiftKey && document.activeElement === last) { e.preventDefault(); first.focus() }
  }
}
</script>
<template>
  <Teleport to="body">
    <div class="scrim" @click.self="emit('close')" />
    <div ref="el" class="dlg" :class="{ wide }" role="dialog" aria-modal="true" :aria-labelledby="labelledby" @keydown="key">
      <h2 :id="labelledby" class="dlg-title">{{ title }}</h2>
      <div class="dlg-body"><slot /></div>
      <div class="dlg-actions"><slot name="actions"><button class="btn" @click="emit('close')">{{ t('action.close') }}</button></slot></div>
    </div>
  </Teleport>
</template>
<style scoped>
.dlg { position: fixed; z-index: 41; inset-block-start: 50%; inset-inline-start: 50%; translate: -50% -50%; width: min(560px, calc(100vw - 32px)); max-height: calc(100vh - 48px); display: flex; flex-direction: column;
  background: var(--float-bg); border: 1px solid var(--float-border); border-radius: 28px; padding: 24px; box-shadow: var(--float-shadow); animation: rise .25s var(--ease-em); }
:dir(rtl).dlg { translate: 50% -50%; }
.dlg.wide { width: min(880px, calc(100vw - 32px)); }
.dlg-title { margin-bottom: 16px; } .dlg-body { overflow: auto; display: flex; flex-direction: column; gap: 16px; padding: 4px; margin: -4px; }
.dlg-actions { display: flex; justify-content: flex-end; gap: 8px; margin-top: 24px; flex-wrap: wrap; }
</style>
