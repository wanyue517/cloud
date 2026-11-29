<script setup lang="ts">
import { ref } from 'vue'
import { kPreloader } from 'konsta/vue'
const props = defineProps<{ modelValue: boolean; disabled?: boolean }>()
const emit = defineEmits<{ 'update:modelValue': [value: boolean]; refresh: [] }>()
const distance = ref(0)
let startY = 0
let tracking = false
function start(e: TouchEvent) {
  let el = e.target as HTMLElement | null
  while (el && el !== document.documentElement) {
    if (el.scrollTop > 0) {
      tracking = false
      return
    }
    el = el.parentElement
  }
  tracking = !props.disabled && !props.modelValue && window.scrollY <= 0 && e.touches.length === 1
  startY = e.touches[0]?.clientY ?? 0
}
function move(e: TouchEvent) {
  if (!tracking) return
  distance.value = Math.min(88, Math.max(0, ((e.touches[0]?.clientY ?? startY) - startY) * 0.45))
}
function end() {
  if (tracking && distance.value >= 60 && !props.modelValue && !props.disabled) {
    emit('update:modelValue', true)
    emit('refresh')
  }
  tracking = false
  distance.value = 0
}
function cancel() {
  tracking = false
  distance.value = 0
}
</script>
<template>
  <div
    class="relative flex-1 min-h-0"
    @touchstart.passive="start"
    @touchmove.passive="move"
    @touchend="end"
    @touchcancel="cancel"
  >
    <div
      v-if="modelValue || distance > 8"
      role="status"
      aria-label="正在刷新"
      class="ios-refresh"
      :style="{ opacity: modelValue ? 1 : Math.min(distance / 60, 1) }"
    >
      <k-preloader class="!w-5 !h-5" />
    </div>
    <slot />
  </div>
</template>
