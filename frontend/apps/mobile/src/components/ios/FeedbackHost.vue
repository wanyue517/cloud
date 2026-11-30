<script setup lang="ts">
import { computed, nextTick, onBeforeUnmount, ref, watch } from 'vue'
import { kDialog, kDialogButton, kToast } from 'konsta/vue'
import { onKeyStroke } from '@vueuse/core'
import { useOverlayLock } from '@/lib/overlay'
import { clearFeedback, feedback, settleDialog } from '@/lib/feedback'
const current = computed(() => feedback.dialogs[0])
const confirmButtonColor = ref<string>()
const host = ref<HTMLElement>()
let returnFocus: HTMLElement | null = null
useOverlayLock(computed(() => Boolean(current.value)))
watch(current, async (dialog, previous) => {
  if (dialog) {
    confirmButtonColor.value = dialog.options.confirmButtonColor
    if (!previous) returnFocus = document.activeElement as HTMLElement
    await nextTick()
    if (current.value !== dialog) return
    host.value?.querySelector<HTMLElement>('.ios-confirm button')?.focus({ preventScroll: true })
  } else if (returnFocus?.isConnected && !returnFocus.closest('[inert]') && !returnFocus.matches('input,textarea,[contenteditable="true"]')) {
    returnFocus.focus({ preventScroll: true })
  }
}, { immediate: true })
function trapFocus(event: KeyboardEvent) {
  if (event.key !== 'Tab' || !current.value) return
  const nodes = host.value?.querySelectorAll<HTMLElement>('.ios-confirm button:not(:disabled)')
  if (!nodes?.length) return
  const first = nodes[0]!,
    last = nodes[nodes.length - 1]!
  if (event.shiftKey && document.activeElement === first) {
    event.preventDefault()
    last.focus()
  } else if (!event.shiftKey && document.activeElement === last) {
    event.preventDefault()
    first.focus()
  }
}
onKeyStroke('Escape', () => {
  if (current.value?.confirm) void settleDialog(false)
})
onBeforeUnmount(clearFeedback)
</script>
<template>
  <Teleport to="body">
    <div ref="host" class="mobile-feedback k-ios" @keydown="trapFocus">
      <k-dialog
        :opened="Boolean(current)"
        class="ios-confirm"
        @backdropclick="current?.options.closeOnClickOverlay && settleDialog(false)"
      >
        <template #title>{{ current?.options.title || '提示' }}</template>
        <p
          role="alertdialog"
          :aria-label="current?.options.title || '提示'"
          :aria-hidden="!current"
          class="whitespace-pre-wrap"
        >
          {{ current?.options.message }}
        </p>
        <template #buttons>
          <k-dialog-button
            v-if="current?.confirm"
            class="ios-dialog-cancel"
            :disabled="feedback.settling"
            @click="settleDialog(false)"
            >{{ current.options.cancelButtonText || '取消' }}</k-dialog-button
          >
          <k-dialog-button
            class="ios-dialog-confirm"
            :disabled="feedback.settling"
            :style="confirmButtonColor ? { backgroundColor: confirmButtonColor, color: '#fff' } : undefined"
            strong
            @click="settleDialog(true)"
            >{{ current?.options.confirmButtonText || '确定' }}</k-dialog-button
          >
        </template>
      </k-dialog>
      <k-toast
        :opened="feedback.toastVisible"
        position="center"
        class="ios-toast"
        role="status"
        aria-live="polite"
        >{{ feedback.message }}</k-toast
      >
    </div>
  </Teleport>
</template>
