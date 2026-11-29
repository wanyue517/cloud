import { onBeforeUnmount, watch, type Ref } from 'vue'
let locks = 0
let previousOverflow = ''
export function useOverlayLock(open: Ref<boolean>) {
  let held = false
  function update(value: boolean) {
    if (value === held) return
    held = value
    if (value) {
      if (locks++ === 0) {
        previousOverflow = document.body.style.overflow
        document.body.style.overflow = 'hidden'
      }
    } else if (--locks === 0) document.body.style.overflow = previousOverflow
  }
  watch(open, update, { immediate: true })
  onBeforeUnmount(() => update(false))
}
