import { onBeforeUnmount, shallowReactive, watch, type Ref } from 'vue'
export const sheetStack = shallowReactive<symbol[]>([])
export function registerSheet(id: symbol) {
  unregisterSheet(id)
  sheetStack.push(id)
}
export function unregisterSheet(id: symbol) {
  const index = sheetStack.indexOf(id)
  if (index >= 0) sheetStack.splice(index, 1)
}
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
        document.documentElement.classList.add('ios-overlay-locked')
      }
    } else if (--locks === 0) {
      document.body.style.overflow = previousOverflow
      document.documentElement.classList.remove('ios-overlay-locked')
    }
  }
  watch(open, update, { immediate: true })
  onBeforeUnmount(() => update(false))
}
