<script setup lang="ts">
import { nextTick, onActivated, onBeforeUnmount, onDeactivated, onMounted, ref, watch } from 'vue'
import { kPreloader } from 'konsta/vue'
const props = withDefaults(
  defineProps<{
    loading: boolean
    finished: boolean
    error?: boolean
    finishedText?: string
    errorText?: string
    immediateCheck?: boolean
  }>(),
  { finishedText: '没有更多了', errorText: '加载失败，点击重试', immediateCheck: false },
)
const emit = defineEmits<{ 'update:loading': [value: boolean]; 'update:error': [value: boolean]; load: [] }>()
const sentinel = ref<HTMLElement>()
let observer: IntersectionObserver | undefined
let visible = false
let armed = props.immediateCheck
let requested = false
let active = true
function load(retry = false) {
  if (!active || props.loading || props.finished || requested || (props.error && !retry)) return
  requested = true
  emit('update:error', false)
  emit('update:loading', true)
  emit('load')
}
function scroll() {
  if (!active) return
  armed = true
  if (visible) load()
}
watch(
  () => props.loading,
  async (value, previous) => {
    if (value) {
      armed = true
      return
    }
    requested = false
    if (previous && armed) {
      await nextTick()
      observer?.disconnect()
      if (sentinel.value) observer?.observe(sentinel.value)
    }
  },
)
onMounted(() => {
  observer = new IntersectionObserver(
    (entries) => {
      visible = entries.some((e) => e.isIntersecting)
      if (visible && armed) load()
    },
    { rootMargin: '120px' },
  )
  if (sentinel.value) observer.observe(sentinel.value)
  window.addEventListener('scroll', scroll, { passive: true, capture: true })
})
onBeforeUnmount(() => {
  observer?.disconnect()
  window.removeEventListener('scroll', scroll, true)
})
onActivated(() => {
  active = true
  if (sentinel.value) observer?.observe(sentinel.value)
})
onDeactivated(() => {
  active = false
  visible = false
  observer?.disconnect()
})
</script>
<template>
  <div>
    <slot />
    <div
      ref="sentinel"
      class="flex items-center justify-center gap-2 text-xs text-muted-foreground"
      :class="loading || error || (finished && finishedText) ? 'h-14' : 'h-px'"
      role="status"
      aria-live="polite"
    >
      <template v-if="loading"><k-preloader class="!w-4 !h-4" /><span>加载中…</span></template>
      <button v-else-if="error" class="min-h-11 px-4 text-primary" @click="load(true)">
        {{ errorText }}
      </button>
      <span v-else-if="finished">{{ finishedText }}</span>
    </div>
  </div>
</template>
