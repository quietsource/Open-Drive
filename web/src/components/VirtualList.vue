<script setup>
// Windowed list/grid: only the rows in view are in the DOM, so 100k+ entries stay smooth.
import { ref, computed, onMounted, onBeforeUnmount, watch, nextTick } from 'vue'
const props = defineProps({ items: Array, rowHeight: { type: Number, default: 52 }, cellWidth: { type: Number, default: 0 }, cellHeight: { type: Number, default: 0 }, overscan: { type: Number, default: 6 }, keyFn: Function })
const emit = defineEmits(['scroll'])
const box = ref(null); const top = ref(0); const w = ref(800); const h = ref(600)
const grid = computed(() => props.cellWidth > 0)
const cols = computed(() => (grid.value ? Math.max(1, Math.floor(w.value / props.cellWidth)) : 1))
const rowH = computed(() => (grid.value ? props.cellHeight : props.rowHeight))
const rowCount = computed(() => Math.ceil(props.items.length / cols.value))
const first = computed(() => Math.max(0, Math.floor(top.value / rowH.value) - props.overscan))
const last = computed(() => Math.min(rowCount.value, Math.ceil((top.value + h.value) / rowH.value) + props.overscan))
const visible = computed(() => { const out = []; for (let r = first.value; r < last.value; r++) for (let c = 0; c < cols.value; c++) { const i = r * cols.value + c; if (i < props.items.length) out.push({ i, item: props.items[i], r, c }) } return out })
let ro
onMounted(() => { ro = new ResizeObserver(() => { w.value = box.value.clientWidth; h.value = box.value.clientHeight }); ro.observe(box.value); w.value = box.value.clientWidth; h.value = box.value.clientHeight })
onBeforeUnmount(() => ro?.disconnect())
function onScroll() { top.value = box.value.scrollTop; emit('scroll') }
async function scrollToIndex(i) {
  await nextTick()
  const y = Math.floor(i / cols.value) * rowH.value
  if (y < box.value.scrollTop) box.value.scrollTop = y
  else if (y + rowH.value > box.value.scrollTop + h.value) box.value.scrollTop = y + rowH.value - h.value
}
watch(() => props.items.length, () => { if (box.value && top.value > rowCount.value * rowH.value) box.value.scrollTop = 0 })
defineExpose({ scrollToIndex, cols })
</script>
<template>
  <div ref="box" class="vl" @scroll.passive="onScroll">
    <div class="spacer" :style="{ height: rowCount * rowH + 'px' }">
      <div v-for="v in visible" :key="keyFn ? keyFn(v.item) : v.i" class="cell"
           :style="grid ? { insetBlockStart: v.r * rowH + 'px', insetInlineStart: v.c * (100 / cols) + '%', width: 100 / cols + '%', height: rowH + 'px' } : { insetBlockStart: v.r * rowH + 'px', height: rowH + 'px', insetInline: 0 }">
        <slot :item="v.item" :index="v.i" />
      </div>
    </div>
  </div>
</template>
<style scoped>
.vl { position: relative; overflow: auto; height: 100%; contain: strict; }
.spacer { position: relative; width: 100%; } .cell { position: absolute; }
</style>
