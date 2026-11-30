<script setup lang="ts">
import { kListItem } from 'konsta/vue'
import { onDeactivated, ref } from 'vue'
import { useRouter } from 'vue-router'
const props = defineProps<{
  title?: string
  label?: string
  value?: string | number
  to?: string
  isLink?: boolean
  clickable?: boolean
  center?: boolean
}>()
const router = useRouter()
const pressed = ref(false)
const release = () => { pressed.value = false }
onDeactivated(release)
function press(event: PointerEvent) {
  if (event.isPrimary && event.button === 0 && (props.to || props.isLink || props.clickable)) pressed.value = true
}
function navigate(event: MouseEvent) {
  release()
  if (event.detail > 0) (event.target as HTMLElement | null)?.closest<HTMLElement>('button,a')?.blur()
  if (props.to) void router.push(props.to)
}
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
    :class="{ 'ios-settings-row-pressed': pressed }"
    media-class="ios-settings-media"
    @pointerdown="press"
    @pointerup="release"
    @pointercancel="release"
    @pointerleave="release"
    @click="navigate"
  >
    <template v-if="$slots.icon" #media
      ><span class="ios-settings-icon"><slot name="icon" /></span
    ></template>
    <template v-if="$slots.title" #title><slot name="title" /></template>
    <template v-if="$slots.default" #after><slot /></template>
    <template v-if="$slots['right-icon']" #inner><slot name="right-icon" /></template>
  </k-list-item>
</template>
