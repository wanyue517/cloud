<script setup lang="ts">
import { computed, nextTick, onBeforeUnmount, ref, watch } from 'vue'
import CloudIllustration from '@repo/ui/CloudIllustration.vue'
import { setVaultToken } from '@repo/session/private-session'
import { normalizeErrorMessage } from '@repo/drive-core/errors'
import { mobileDriveApi } from '@/api/drive'
import IosButton from '@/components/ios/IosButton.vue'
import { useOverlayLock } from '@/lib/overlay'
import { loadSecurityLockPrefs, checkBiometricAvailability } from '@/native/biometric'
import { supportsVaultBiometric, unlockVaultWithBiometric, unlockVaultWithPassword } from '@/native/vault-biometric'

const props = defineProps<{ open: boolean }>()
const emit = defineEmits<{ unlocked: []; leave: [] }>()
const VAULT_UNLOCK_METHOD_KEY = 'cloudlane:vault-unlock-method'
const IDLE_LOCK_OPTIONS = [
  { value: 1, label: '1 分钟' },
  { value: 3, label: '3 分钟' },
  { value: 5, label: '5 分钟' },
  { value: 10, label: '10 分钟' },
  { value: 15, label: '15 分钟' },
  { value: 30, label: '30 分钟' },
  { value: 60, label: '1 小时' },
  { value: 120, label: '2 小时' },
] as const
function loadPreferredMethod(): 'biometric' | 'password' {
  try {
    return localStorage.getItem(VAULT_UNLOCK_METHOD_KEY) === 'password' ? 'password' : 'biometric'
  } catch {
    return 'biometric'
  }
}
function savePreferredMethod(method: 'biometric' | 'password') {
  preferredMethod.value = method
  try { localStorage.setItem(VAULT_UNLOCK_METHOD_KEY, method) } catch { /* ignore */ }
}
const password = ref('')
const minutes = ref(15)
const busy = ref(false)
const error = ref('')
const panel = ref<HTMLElement>()
const biometricAvailable = ref(false)
const preferredMethod = ref<'biometric' | 'password'>(loadPreferredMethod())
const activeMethod = computed<'biometric' | 'password'>(() =>
  biometricAvailable.value && preferredMethod.value === 'biometric' ? 'biometric' : 'password',
)
let generation = 0
let app: HTMLElement | null = null
let previousInert = false
useOverlayLock(computed(() => props.open))
function release() { if (app) { app.inert = previousInert; app = null } }
watch(() => props.open, async opened => {
  const current = ++generation
  password.value = ''; error.value = ''; busy.value = false
  if (!opened) { release(); return }
  biometricAvailable.value = false
  if (supportsVaultBiometric() && loadSecurityLockPrefs().biometricVaultEnabled) {
    void checkBiometricAvailability().then(info => { if (generation === current) biometricAvailable.value = info.available })
  }
  app = document.getElementById('app')
  if (app) { previousInert = app.inert; app.inert = true }
  await nextTick()
  if (current === generation && props.open) panel.value?.focus({ preventScroll: true })
}, { immediate: true, flush: 'post' })
onBeforeUnmount(() => { generation++; release() })
async function unlock(biometric = false) {
  if (!props.open || busy.value || (!biometric && !password.value)) return
  const current = generation
  busy.value = true; error.value = ''
  try {
    const result = biometric ? await unlockVaultWithBiometric(minutes.value) : await unlockVaultWithPassword(password.value, minutes.value)
    if (current !== generation || !props.open) { void mobileDriveApi.lockCurrentPrivateSession(result.privateToken).catch(() => {}); return }
    savePreferredMethod(biometric ? 'biometric' : 'password')
    setVaultToken(result.privateToken, { expiresAt: result.expiresAt, idleMinutes: result.idleMinutes })
    password.value = ''
    emit('unlocked')
  } catch (e) { if (current === generation) error.value = normalizeErrorMessage(e, '身份验证失败') }
  finally { if (current === generation) busy.value = false }
}
function trap(event: KeyboardEvent) {
  if (event.key !== 'Tab') return
  const focusable = panel.value?.querySelectorAll<HTMLElement>('input:not(:disabled),select:not(:disabled),button:not(:disabled)')
  if (!focusable?.length) { event.preventDefault(); return }
  const first = focusable[0]!, last = focusable[focusable.length - 1]!
  if (event.shiftKey && (document.activeElement === first || document.activeElement === panel.value)) { event.preventDefault(); last.focus() }
  else if (!event.shiftKey && document.activeElement === last) { event.preventDefault(); first.focus() }
}
</script>
<template>
  <Teleport to="body">
    <div v-if="open" class="private-expiry-cover" role="dialog" aria-modal="true" aria-label="私密会话已锁定" @keydown="trap">
      <form ref="panel" tabindex="-1" class="private-expiry-panel ios-sheet ios-sheet-open flex flex-col gap-4" @submit.prevent="unlock()">
        <div class="flex flex-col items-center text-center gap-2">
          <CloudIllustration kind="vault" class="size-20" />
          <h2 class="text-lg font-semibold">私密内容已锁定</h2>
          <p class="text-sm text-muted-foreground">会话已过期，已清除本页私密内容。请重新验证身份。</p>
        </div>
        <label v-if="activeMethod === 'password'" class="grid gap-1.5 text-sm">登录密码
          <input v-model="password" type="password" autocomplete="current-password" class="h-11 rounded-xl border border-input bg-background px-3 text-base" :disabled="busy" />
        </label>
        <label class="grid gap-1.5 text-sm">空闲自动锁定
          <select v-model.number="minutes" class="h-11 rounded-xl border border-input bg-background px-3 text-sm" :disabled="busy">
            <option v-for="opt in IDLE_LOCK_OPTIONS" :key="opt.value" :value="opt.value">{{ opt.label }}</option>
          </select>
        </label>
        <p v-if="error" role="alert" class="text-sm text-destructive">{{ error }}</p>
        <IosButton v-if="activeMethod === 'biometric'" block type="primary" :loading="busy" @click="unlock(true)">使用面容 ID 解锁</IosButton>
        <IosButton v-else block type="primary" native-type="submit" :loading="busy" :disabled="!password">验证并解锁</IosButton>
        <div v-if="biometricAvailable" class="flex justify-center">
          <button
            type="button"
            class="text-xs text-muted-foreground active:text-foreground py-1"
            :disabled="busy"
            @click="savePreferredMethod(activeMethod === 'biometric' ? 'password' : 'biometric')"
          >
            {{ activeMethod === 'biometric' ? '改用账号密码验证' : '改用面容 ID 验证' }}
          </button>
        </div>
        <IosButton block variant="ghost" :disabled="busy" @click="emit('leave')">返回普通内容</IosButton>
      </form>
    </div>
  </Teleport>
</template>
<style scoped>
.private-expiry-cover {
  position:fixed; inset:0; z-index:2147483000; display:grid; place-items:center; overflow-y:auto;
  padding:calc(20px + var(--safe-top)) 20px calc(20px + var(--safe-bottom)); background:var(--m-page-bg); color:var(--foreground);
}
.private-expiry-panel.ios-sheet {
  position:relative; inset:auto; translate:none; transform:none; width:min(100%,360px); margin:auto; padding:24px;
  border:1px solid var(--border); border-radius:var(--m-radius-sheet)!important; background:var(--card)!important; outline:none;
  visibility:visible; pointer-events:auto; box-shadow:var(--soft-shadow-card); backdrop-filter:none;
}
</style>
