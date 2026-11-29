<script setup lang="ts">
import { kListItem } from 'konsta/vue'
import { useRouter } from 'vue-router'
defineProps<{
  title?: string
  label?: string
  value?: string | number
  to?: string
  isLink?: boolean
  clickable?: boolean
  center?: boolean
}>()
const router = useRouter()
</script>
<template>
  <k-list-item
    :title="$slots.title ? undefined : title"
    :subtitle="label"
    :after="String(value ?? '')"
    :strong-title="false"
    :link="Boolean(to || isLink || clickable)"
    link-component="button"
    class="ios-settings-row"
    media-class="ios-settings-media"
    @click="to && router.push(to)"
  >
    <template v-if="$slots.icon" #media
      ><span class="ios-settings-icon"><slot name="icon" /></span
    ></template>
    <template v-if="$slots.title" #title><slot name="title" /></template>
    <template v-if="$slots.default" #after><slot /></template>
    <template v-if="$slots['right-icon']" #inner><slot name="right-icon" /></template>
  </k-list-item>
</template>
