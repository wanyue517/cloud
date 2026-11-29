import { reactive } from 'vue'

export interface DialogOptions {
  title?: string
  message?: string
  confirmButtonText?: string
  cancelButtonText?: string
  confirmButtonColor?: string
  closeOnClickOverlay?: boolean
  beforeClose?: (action: string) => boolean | Promise<boolean>
}
interface DialogEntry {
  id: number
  options: DialogOptions
  confirm: boolean
  resolve: () => void
  reject: (reason: unknown) => void
}
export const feedback = reactive<{
  message: string
  toastVisible: boolean
  dialogs: DialogEntry[]
  settling: boolean
}>({ message: '', toastVisible: false, dialogs: [], settling: false })
let serial = 0
let timer: ReturnType<typeof setTimeout> | undefined
export function showToast(input: string | { message?: string; duration?: number; type?: string }) {
  clearTimeout(timer)
  feedback.message = typeof input === 'string' ? input : (input.message ?? '')
  feedback.toastVisible = true
  const duration = typeof input === 'string' ? 2600 : (input.duration ?? 2600)
  if (duration > 0)
    timer = setTimeout(() => {
      feedback.toastVisible = false
    }, duration)
  return {
    close: () => {
      feedback.toastVisible = false
      clearTimeout(timer)
    },
  }
}
export const toast = { success: showToast, error: showToast, info: showToast, warning: showToast }
function dialog(options: DialogOptions, confirm: boolean): Promise<void> {
  return new Promise((resolve, reject) => {
    feedback.dialogs.push({ id: ++serial, options, confirm, resolve, reject })
  })
}
export function showConfirmDialog(options: DialogOptions) {
  return dialog(options, true)
}
export function showDialog(options: DialogOptions) {
  return dialog(options, false)
}
export async function settleDialog(accepted: boolean) {
  const current = feedback.dialogs[0]
  if (!current || feedback.settling) return
  feedback.settling = true
  try {
    if (current.options.beforeClose && !(await current.options.beforeClose(accepted ? 'confirm' : 'cancel')))
      return
    feedback.dialogs.shift()
    if (accepted) current.resolve()
    else current.reject(new Error('cancel'))
  } finally {
    feedback.settling = false
  }
}
export function clearFeedback() {
  clearTimeout(timer)
  feedback.toastVisible = false
  for (const entry of feedback.dialogs.splice(0)) entry.reject(new Error('cancel'))
}
