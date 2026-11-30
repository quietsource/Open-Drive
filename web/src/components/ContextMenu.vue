<script setup>
import { onMounted, onBeforeUnmount, ref, nextTick } from 'vue'
import Icon from './Icon.vue'
const props = defineProps({ x: Number, y: Number, items: Array })
const emit = defineEmits(['close', 'pick'])
const el = ref(null); const pos = ref({ left: props.x + 'px', top: props.y + 'px' }); const idx = ref(0)
const rows = () => props.items.filter((i) => !i.sep)
onMounted(async () => {
  await nextTick()
  const r = el.value.getBoundingClientRect()
  pos.value = { left: Math.max(8, Math.min(props.x, innerWidth - r.width - 8)) + 'px', top: Math.max(8, Math.min(props.y, innerHeight - r.height - 8)) + 'px' }
  el.value.focus()
  addEventListener('pointerdown', away, true); addEventListener('blur', () => emit('close'))
})
onBeforeUnmount(() => removeEventListener('pointerdown', away, true))
function away(e) { if (!el.value?.contains(e.target)) emit('close') }
function key(e) {
  const n = rows().length
  if (e.key === 'Escape') emit('close')
  else if (e.key === 'ArrowDown') { idx.value = (idx.value + 1) % n; e.preventDefault() }
  else if (e.key === 'ArrowUp') { idx.value = (idx.value - 1 + n) % n; e.preventDefault() }
  else if (e.key === 'Enter' || e.key === ' ') { emit('pick', rows()[idx.value].id); e.preventDefault() }
}
</script>
<template>
  <Teleport to="body">
    <div ref="el" class="menu" role="menu" tabindex="-1" :style="pos" @keydown="key">
      <template v-for="(it, i) in items" :key="it.id || i">
        <hr v-if="it.sep" />
        <button v-else role="menuitem" class="mi" :class="{ act: rows()[idx]?.id === it.id, danger: it.danger }" @click="emit('pick', it.id)" @pointermove="idx = rows().findIndex((r) => r.id === it.id)">
          <Icon :name="it.icon" :size="20" /><span class="grow">{{ it.label }}</span><kbd v-if="it.key">{{ it.key }}</kbd>
        </button>
      </template>
    </div>
  </Teleport>
</template>
<style scoped>
.menu { position: fixed; z-index: 50; min-width: 240px; padding: 8px; background: var(--float-bg); border: 1px solid var(--float-border); border-radius: 20px; box-shadow: var(--float-shadow); outline: 0; animation: rise .15s var(--ease-em); }
.mi { display: flex; align-items: center; gap: 12px; width: 100%; height: 44px; padding: 0 14px; border-radius: 12px; border: 0; background: transparent; cursor: pointer; text-align: start; color: var(--md-on-surface); }
.mi.act, .mi:hover { background: color-mix(in srgb, var(--md-on-surface) 8%, transparent); } .mi.danger { color: var(--md-error); }
.mi :deep(.ico) { color: var(--md-on-surface-variant); } .mi.danger :deep(.ico) { color: var(--md-error); }
kbd { font: 12px var(--font); color: var(--md-on-surface-variant); }
hr { border: 0; border-top: 1px solid var(--md-outline-variant); margin: 6px 8px; }
</style>
