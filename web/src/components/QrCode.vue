<script setup>
import { ref, watch, onMounted } from 'vue'
const props = defineProps({ value: String, size: { type: Number, default: 220 } })
const url = ref('')
async function draw() {
  if (!props.value) { url.value = ''; return }
  const QR = (await import('qrcode')).default
  // always black on white: scanners need the contrast regardless of theme
  url.value = await QR.toDataURL(props.value, { width: props.size * 2, margin: 2, errorCorrectionLevel: 'M', color: { dark: '#000000', light: '#ffffff' } })
}
onMounted(draw); watch(() => props.value, draw)
</script>
<template><img v-if="url" :src="url" :width="size" :height="size" alt="QR code" style="border-radius: 12px; background: #fff" /></template>
