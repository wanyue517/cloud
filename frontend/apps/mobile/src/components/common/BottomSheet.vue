<script setup lang="ts">
import { computed, nextTick, onBeforeUnmount, onDeactivated, onMounted, ref, watch } from 'vue'
import { kSheet } from 'konsta/vue'
import { X } from '@lucide/vue'
import { onKeyStroke } from '@vueuse/core'
import { useOverlayLock } from '@/lib/overlay'
const props = withDefaults(
  defineProps<{
    open: boolean
    title?: string
    subtitle?: string
    showClose?: boolean
    maxHeight?: string
    closeOnOverlay?: boolean
    initialFocus?: string
  }>(),
  { showClose: true, maxHeight: '82dvh', closeOnOverlay: true },
)
const emit = defineEmits<{ 'update:open': [value: boolean]; close: [] }>()
const panel = ref<HTMLElement>()
const animatedOpen = ref(false)
let mounted = false
let openingFrame = 0
onMounted(() => {
  mounted = true
  // Paint the closed position first, including sheets mounted already open.
  openingFrame = requestAnimationFrame(() => {
    openingFrame = requestAnimationFrame(() => { animatedOpen.value = props.open })
  })
})
watch(() => props.open, (value) => {
  if (mounted) animatedOpen.value = value
})
onBeforeUnmount(() => cancelAnimationFrame(openingFrame))
let returnFocus: HTMLElement | null = null
useOverlayLock(computed(() => props.open))
function close() {
  emit('update:open', false)
  emit('close')
}
onDeactivated(() => {
  if (props.open) close()
})
onKeyStroke('Escape', () => {
  if (props.open && props.closeOnOverlay) close()
})
watch(
  () => props.open,
  async (value) => {
    if (value) {
      returnFocus = document.activeElement as HTMLElement
      await nextTick()
      if (!props.open) return
      const target = props.initialFocus ? panel.value?.querySelector<HTMLElement>(props.initialFocus) : null
      ;(target ?? panel.value)?.focus({ preventScroll: true })
    } else returnFocus?.focus({ preventScroll: true })
  },
)
function trapFocus(event: KeyboardEvent) {
  if (event.key !== 'Tab') return
  const nodes = panel.value?.querySelectorAll<HTMLElement>(
    'button:not(:disabled),input:not(:disabled),select:not(:disabled),textarea:not(:disabled),a[href],[tabindex="0"]',
  )
  if (!nodes?.length) {
    event.preventDefault()
    return
  }
  const first = nodes[0]!,
    last = nodes[nodes.length - 1]!
  if (event.shiftKey && (document.activeElement === first || document.activeElement === panel.value)) {
    event.preventDefault()
    last.focus()
  } else if (!event.shiftKey && document.activeElement === last) {
    event.preventDefault()
    first.focus()
  }
}
</script>
<template>
  <Teleport to="body">
    <div class="ios-sheet-layer" :inert="!open">
      <k-sheet
        :opened="animatedOpen"
        class="ios-sheet"
        :class="{ 'ios-sheet-open': animatedOpen }"
        @backdropclick="closeOnOverlay && close()"
      >
        <div
          ref="panel"
          role="dialog"
          aria-modal="true"
          :aria-hidden="!open"
          :aria-label="title || '操作面板'"
          :style="{ maxHeight }"
          :inert="!open"
          tabindex="-1"
          class="flex min-h-0 flex-col outline-none"
          @keydown="trapFocus"
        >
          <div class="flex justify-center pt-2.5 pb-2 shrink-0">
            <span class="w-9 h-1 rounded-full bg-muted-foreground/25" />
          </div>
          <div
            v-if="title || $slots.header"
            class="flex items-start justify-between gap-3 px-5 pt-1 pb-4 shrink-0"
          >
            <slot name="header"
              ><div class="min-w-0">
                <h2 class="text-xl font-semibold tracking-tight truncate">{{ title }}</h2>
                <p v-if="subtitle" class="text-xs text-muted-foreground mt-1">{{ subtitle }}</p>
              </div></slot
            >
            <button v-if="showClose" type="button" class="ios-close" aria-label="关闭" @click="close">
              <X :size="18" />
            </button>
          </div>
          <div class="flex-1 min-h-0 overflow-y-auto overscroll-contain px-5 pb-4"><slot /></div>
          <div v-if="$slots.footer" class="px-5 py-3 border-t border-border shrink-0">
            <slot name="footer" />
          </div>
        </div>
      </k-sheet>
    </div>
  </Teleport>
</template>
