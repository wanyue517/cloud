<script setup lang="ts">
import { kListItem } from 'konsta/vue'
import { ChevronRight } from '@lucide/vue'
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
let pressStartY = 0
let pressStartX = 0
const release = () => { pressed.value = false }
onDeactivated(release)
function press(event: PointerEvent) {
  if (event.isPrimary && event.button === 0 && (props.to || props.isLink || props.clickable)) {
    pressStartX = event.clientX
    pressStartY = event.clientY
    pressed.value = true
  }
}
function move(event: PointerEvent) {
  if (!pressed.value) return
  if (Math.abs(event.clientX - pressStartX) > 8 || Math.abs(event.clientY - pressStartY) > 8) {
    release()
  }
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
    :after="value !== undefined && value !== '' ? String(value) : undefined"
    :strong-title="false"
    :chevron="false"
    :link="Boolean(to || isLink || clickable)"
    link-component="button"
    class="ios-settings-row"
    :class="{ 'ios-settings-row-pressed': pressed }"
    media-class="ios-settings-media"
    inner-class="ios-settings-inner"
    @pointerdown="press"
    @pointermove="move"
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
    <template v-if="to || isLink" #content>
      <ChevronRight :size="17" class="ios-settings-chevron" aria-hidden="true" />
    </template>
  </k-list-item>
</template>
