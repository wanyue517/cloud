<script setup lang="ts">
import { createApp, nextTick, onBeforeUnmount, ref, watch } from 'vue'
import { hasPrivateSpaceToken, hasVaultToken, onPrivateSessionChange, setPrivateSpaceToken, setVaultToken, trackPrivateSpace } from '@/utils/request'
import { opsApi } from '@/api/ops'
import { installPrivateGuardLayer } from '@/lib/private-guard-layer'
import PrivateLockPanel from './PrivateLockPanel.vue'
import styles from './private-lock.css?inline'

const props = defineProps<{ active: boolean; spaceId: string; vault: boolean }>()
const emit = defineEmits<{ locked: []; unlocked: []; leave: [] }>()
const locked = ref(false)
let stopLayer: (() => void) | undefined
let revision = 0
let disposed = false
function check() {
  if (props.active && props.spaceId && !props.vault) trackPrivateSpace(props.spaceId)
  const next = props.active && !(props.vault ? hasVaultToken() : hasPrivateSpaceToken(props.spaceId))
  if (next === locked.value) return
  locked.value = next
  if (next) emit('locked')
  else if (props.active) emit('unlocked')
}
const stopSession = onPrivateSessionChange(check)
async function unlock(password: string, minutes: number) {
  const current = revision, scope = props.spaceId, vault = props.vault
  const result = vault ? await opsApi.unlockVault(password, minutes) : await opsApi.unlockPrivate(scope, password, minutes)
  if (disposed || current !== revision || !props.active || scope !== props.spaceId || vault !== props.vault) return
  if (vault) setVaultToken(result.privateToken, result)
  else setPrivateSpaceToken(scope, result.privateToken, result)
}
watch(() => [props.active, props.spaceId, props.vault], check, { immediate: true })
watch(locked, async (value) => {
  const current = ++revision
  stopLayer?.(); stopLayer = undefined
  if (!value) return
  // Let the parent remove previews and dialogs before protecting the application root.
  await nextTick()
  if (disposed || current !== revision || !locked.value) return
  const app = document.getElementById('app')
  if (!app) return
  stopLayer = installPrivateGuardLayer(() => {
    const element = document.createElement('div')
    element.dataset.privateLock = 'true'
    const root = element.attachShadow({ mode: 'closed' })
    const style = document.createElement('style'); style.textContent = styles
    const container = document.createElement('div')
    root.append(style, container)
    const panel = createApp(PrivateLockPanel, { unlock, leave: () => emit('leave') })
    panel.mount(container)
    const form = container.querySelector('form')!
    const password = container.querySelector<HTMLInputElement>('input[type=password]')!
    const submit = container.querySelector<HTMLButtonElement>('button[type=submit]')!
    return { element, root,
      intact: () => root.contains(style) && root.contains(container) && container.contains(form) && form.contains(password) && form.contains(submit)
        && password.type === 'password' && form.getBoundingClientRect().width > 0
        && getComputedStyle(form).opacity !== '0' && getComputedStyle(form).visibility !== 'hidden'
        && getComputedStyle(submit).display !== 'none' && getComputedStyle(submit).visibility !== 'hidden',
      dispose: () => { panel.unmount() },
    }
  }, app)
}, { immediate: true })
function onVisible() { if (!document.hidden) check() }
document.addEventListener('visibilitychange', onVisible)
window.addEventListener('focus', check)
onBeforeUnmount(() => {
  disposed = true; revision++
  stopSession(); stopLayer?.()
  document.removeEventListener('visibilitychange', onVisible)
  window.removeEventListener('focus', check)
})
</script>
<template><span v-if="false" /></template>
