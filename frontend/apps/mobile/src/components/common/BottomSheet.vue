<script setup lang="ts">
import { computed, nextTick, onBeforeUnmount, onDeactivated, onMounted, ref, watch } from 'vue'
import { X } from '@lucide/vue'
import { onKeyStroke } from '@vueuse/core'
import { useOverlayLock, sheetStack, registerSheet, unregisterSheet } from '@/lib/overlay'
import { feedback } from '@/lib/feedback'

const props = withDefaults(defineProps<{
  open: boolean
  title?: string
  subtitle?: string
  showClose?: boolean
  maxHeight?: string
  height?: string
  closeOnOverlay?: boolean
  initialFocus?: string
}>(), { showClose: true, maxHeight: '82dvh', closeOnOverlay: true })
const emit = defineEmits<{ 'update:open': [value: boolean]; close: [] }>()
const panel = ref<HTMLElement>()
const held = ref(false)
const sheetId = Symbol('sheet')
const index = computed(() => sheetStack.indexOf(sheetId))
const top = computed(() => index.value >= 0 && index.value === sheetStack.length - 1)
const reduced = typeof window !== 'undefined' && window.matchMedia('(prefers-reduced-motion: reduce)').matches
const duration = reduced ? 1 : { enter: 320, leave: 240 }
let returnFocus: HTMLElement | null = null
let generation = 0
useOverlayLock(held)

function close() {
  if (!props.open) return
  emit('update:open', false)
  emit('close')
}
function closeFromBackdrop() {
  if (top.value && props.closeOnOverlay && !feedback.dialogs.length) close()
}
function restoreFocus() {
  const target = returnFocus
  returnFocus = null
  if (!target?.isConnected || feedback.dialogs.length) return
  if (sheetStack.length && !target.closest('.ios-sheet-layer[data-sheet-top="true"]')) return
  // Do not reopen the software keyboard when dismissing a sheet.
  if (target.matches('input,textarea,[contenteditable="true"]')) return
  target.focus({ preventScroll: true })
}
watch(() => props.open, value => {
  generation++
  if (value) {
    if (!held.value) returnFocus = document.activeElement as HTMLElement | null
    held.value = true
    registerSheet(sheetId)
  } else if (panel.value?.contains(document.activeElement)) {
    ;(document.activeElement as HTMLElement | null)?.blur()
  }
}, { immediate: true, flush: 'sync' })
async function afterEnter() {
  const current = generation
  await nextTick()
  if (!props.open || !top.value || current !== generation || feedback.dialogs.length) return
  const target = props.initialFocus ? panel.value?.querySelector<HTMLElement>(props.initialFocus) : null
  // Focusing a translated panel before its animation ends can scroll WKWebView.
  // Only explicit input-focus requests may bring up the keyboard.
  ;(target ?? panel.value)?.focus({ preventScroll: true })
}
function afterLeave() {
  if (props.open) return
  keyboardInset.value = 0
  unregisterSheet(sheetId)
  held.value = false
  void nextTick(restoreFocus)
}
onDeactivated(() => { if (props.open) close() })
onBeforeUnmount(() => {
  generation++
  unregisterSheet(sheetId)
  held.value = false
})
onKeyStroke('Escape', closeFromBackdrop)
function trapFocus(event: KeyboardEvent) {
  if (event.key !== 'Tab' || !top.value || feedback.dialogs.length) return
  const nodes = Array.from(panel.value?.querySelectorAll<HTMLElement>(
    'button:not(:disabled),input:not(:disabled),select:not(:disabled),textarea:not(:disabled),a[href],[tabindex="0"]',
  ) ?? []).filter(node => node.getClientRects().length && !node.closest('[inert]'))
  if (!nodes.length) { event.preventDefault(); return }
  const first = nodes[0]!, last = nodes[nodes.length - 1]!
  if (event.shiftKey && (document.activeElement === first || document.activeElement === panel.value)) {
    event.preventDefault(); last.focus({ preventScroll: true })
  } else if (!event.shiftKey && document.activeElement === last) {
    event.preventDefault(); first.focus({ preventScroll: true })
  }
}

// Keep bottom anchoring in the layout viewport during entry. Only a real
// keyboard occlusion of an editable control adjusts the available sheet area.
const keyboardInset = ref(0)
let viewportFrame = 0
function updateViewport() {
  cancelAnimationFrame(viewportFrame)
  viewportFrame = requestAnimationFrame(() => {
    if (!props.open) return // freeze keyboard geometry during leave
    const viewport = window.visualViewport
    const active = document.activeElement
    const editing = Boolean(active && panel.value?.contains(active) && active.matches('input:not([type=checkbox]):not([type=radio]):not([type=range]),textarea,[contenteditable="true"]'))
    const occlusion = viewport ? Math.max(0, window.innerHeight - viewport.height - viewport.offsetTop) : 0
    keyboardInset.value = props.open && editing && occlusion > 100 ? Math.round(occlusion) : 0
  })
}
onMounted(() => {
  window.visualViewport?.addEventListener('resize', updateViewport)
  window.visualViewport?.addEventListener('scroll', updateViewport)
  document.addEventListener('focusin', updateViewport)
  document.addEventListener('focusout', updateViewport)
})
onBeforeUnmount(() => {
  cancelAnimationFrame(viewportFrame)
  window.visualViewport?.removeEventListener('resize', updateViewport)
  window.visualViewport?.removeEventListener('scroll', updateViewport)
  document.removeEventListener('focusin', updateViewport)
  document.removeEventListener('focusout', updateViewport)
})
</script>
<template>
  <Teleport to="body">
    <Transition name="ios-sheet-motion" :duration="duration" appear @after-enter="afterEnter" @after-leave="afterLeave">
      <div v-show="open" class="ios-sheet-layer k-ios" :data-sheet-top="top"
        :style="{ zIndex: 11000 + Math.max(0, index), '--sheet-keyboard-inset': keyboardInset + 'px' }">
        <div class="ios-sheet-backdrop" aria-hidden="true" @click="closeFromBackdrop" />
        <div class="ios-sheet-anchor">
          <div ref="panel" class="ios-sheet outline-none" role="dialog" aria-modal="true"
            :inert="!open || !top || Boolean(feedback.dialogs.length)"
            :aria-hidden="!open || !top || Boolean(feedback.dialogs.length)" :aria-label="title || '操作面板'"
            :style="{ '--sheet-max-height': maxHeight, '--sheet-height': height || 'auto' }"
            tabindex="-1" @keydown="trapFocus">
            <div class="flex justify-center pt-2.5 pb-2 shrink-0">
              <span class="w-9 h-1 rounded-full bg-muted-foreground/25" />
            </div>
            <div v-if="title || $slots.header" class="flex items-start justify-between gap-3 px-5 pt-1 pb-4 shrink-0">
              <slot name="header"><div class="min-w-0">
                <h2 class="text-xl font-semibold tracking-tight truncate">{{ title }}</h2>
                <p v-if="subtitle" class="text-xs text-muted-foreground mt-1">{{ subtitle }}</p>
              </div></slot>
              <button v-if="showClose" type="button" class="ios-close" aria-label="关闭" @click="close"><X :size="18" /></button>
            </div>
            <div class="ios-sheet-body min-h-0 overflow-y-auto overscroll-contain px-5 pb-3" :class="height ? 'flex-1' : 'flex-auto'"><slot /></div>
            <div v-if="$slots.footer" class="px-5 py-3 border-t border-border shrink-0"><slot name="footer" /></div>
          </div>
        </div>
      </div>
    </Transition>
  </Teleport>
</template>
