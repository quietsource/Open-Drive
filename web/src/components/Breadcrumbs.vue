<script setup>
import { computed } from 'vue'
import Icon from './Icon.vue'
import { t } from '../lib/i18n'
const props = defineProps({ path: String, root: String })
const emit = defineEmits(['go', 'drop'])
const crumbs = computed(() => {
  const parts = props.path.split('/').filter(Boolean); let acc = ''
  return [{ name: props.root || t('nav.files'), path: '/' }, ...parts.map((p) => ({ name: p, path: (acc += '/' + p) }))]
})
</script>
<template>
  <nav class="crumbs" aria-label="Breadcrumb">
    <ol>
      <li v-for="(c, i) in crumbs" :key="c.path" @dragover.prevent @drop.prevent="emit('drop', $event, c.path)">
        <Icon v-if="i" name="material-symbols:chevron-right" :size="20" class="sep" />
        <button class="crumb" :aria-current="i === crumbs.length - 1 ? 'page' : undefined" @click="emit('go', c.path)">{{ c.name }}</button>
      </li>
    </ol>
  </nav>
</template>
<style scoped>
ol { display: flex; align-items: center; list-style: none; margin: 0; padding: 0; flex-wrap: wrap; } li { display: flex; align-items: center; min-width: 0; }
.crumb { border: 0; background: transparent; cursor: pointer; font: 400 20px/28px var(--font); padding: 6px 10px; border-radius: var(--r-full); color: var(--md-on-surface-variant); max-width: 28ch; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
.crumb:hover { background: color-mix(in srgb, var(--md-on-surface) 8%, transparent); } .crumb[aria-current] { color: var(--md-on-surface); }
.sep { color: var(--md-on-surface-variant); } :dir(rtl) .sep { transform: scaleX(-1); }
</style>
