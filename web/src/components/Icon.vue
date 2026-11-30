<script setup>
import { Icon } from '@iconify/vue'
defineProps({ name: { type: String, required: true }, size: { type: [Number, String], default: 24 } })
</script>
<template><Icon class="ico" :icon="name" :width="size" :height="size" aria-hidden="true" /></template>
