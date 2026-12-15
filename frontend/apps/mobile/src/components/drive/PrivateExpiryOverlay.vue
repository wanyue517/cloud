<script setup lang="ts">
import { computed, nextTick, onBeforeUnmount, reactive, ref, watch } from 'vue'
import { Eye, EyeOff, Fingerprint, KeyRound, Lock, ScanFace } from '@lucide/vue'
import CloudIllustration from '@repo/ui/CloudIllustration.vue'
import { setVaultToken } from '@repo/session/private-session'
import { normalizeErrorMessage } from '@repo/drive-core/errors'
import { mobileDriveApi, type VaultPasswordStatus } from '@/api/drive'
import VaultPasscodeInput from '@/components/drive/VaultPasscodeInput.vue'
import IosButton from '@/components/ios/IosButton.vue'
import { toast } from '@/lib/feedback'
import { useOverlayLock } from '@/lib/overlay'
import { loadSecurityLockPrefs, checkBiometricAvailability, type BiometryKind } from '@/native/biometric'
import {
  isVaultBiometricEnrolled,
  revokeVaultEnrollment,
  supportsVaultBiometric,
  unlockVaultWithBiometric,
  unlockVaultWithPassword,
} from '@/native/vault-biometric'

const props = defineProps<{ open: boolean }>()
const emit = defineEmits<{ unlocked: []; leave: [] }>()

const password = ref('')
const busy = ref(false)
const error = ref('')
const shakeKey = ref(0)
const panel = ref<HTMLElement>()
const passcodeRef = ref<InstanceType<typeof VaultPasscodeInput> | null>(null)

const biometricAvailable = ref(false)
const biometricLabel = ref('面容 ID')
const biometryType = ref<BiometryKind>('none')
const mode = ref<'biometric' | 'password' | 'reset'>('password')

const vaultStatus = ref<VaultPasswordStatus>({
  configured: true,
  failedAttempts: 0,
  maxAttempts: 5,
  locked: false,
  lockedUntil: null,
})
const nowTick = ref(Date.now())
let countdownTimer: ReturnType<typeof setInterval> | undefined

const resetForm = reactive({
  loginPassword: '',
  newPassword: '',
  confirmPassword: '',
})
const showResetPwd = ref(false)

const canUseBiometric = computed(() =>
  biometricAvailable.value && supportsVaultBiometric() && isVaultBiometricEnrolled() && !vaultStatus.value.locked,
)

const lockoutRemainingSec = computed(() => {
  if (!vaultStatus.value.locked || !vaultStatus.value.lockedUntil) return 0
  const untilMs = Date.parse(vaultStatus.value.lockedUntil)
  if (!Number.isFinite(untilMs)) return 0
  return Math.max(0, Math.ceil((untilMs - nowTick.value) / 1000))
})

const lockoutRemainingText = computed(() => {
  const sec = lockoutRemainingSec.value
  const min = Math.floor(sec / 60)
  const rem = sec % 60
  return min > 0 ? `${min} 分 ${String(rem).padStart(2, '0')} 秒` : `${rem} 秒`
})

function startCountdownIfNeeded() {
  if (countdownTimer) {
    clearInterval(countdownTimer)
    countdownTimer = undefined
  }
  if (!vaultStatus.value.locked || !vaultStatus.value.lockedUntil) return
  nowTick.value = Date.now()
  countdownTimer = setInterval(() => {
    nowTick.value = Date.now()
    if (lockoutRemainingSec.value <= 0) {
      if (countdownTimer) {
        clearInterval(countdownTimer)
        countdownTimer = undefined
      }
      void refreshStatus()
    }
  }, 1000)
}

async function refreshStatus() {
  try {
    vaultStatus.value = await mobileDriveApi.vaultPasswordStatus()
    startCountdownIfNeeded()
  } catch {
    // keep current status
  }
}

let generation = 0
let app: HTMLElement | null = null
let previousInert = false
useOverlayLock(computed(() => props.open))
function release() {
  if (app) {
    app.inert = previousInert
    app = null
  }
  if (countdownTimer) {
    clearInterval(countdownTimer)
    countdownTimer = undefined
  }
}

function focusPasscode() {
  void nextTick(() => {
    if (props.open && mode.value === 'password' && !vaultStatus.value.locked) {
      passcodeRef.value?.focus()
    }
  })
}

watch(
  () => props.open,
  async (opened) => {
    const current = ++generation
    password.value = ''
    error.value = ''
    busy.value = false
    resetForm.loginPassword = ''
    resetForm.newPassword = ''
    resetForm.confirmPassword = ''
    if (!opened) {
      release()
      return
    }
    biometricAvailable.value = false
    mode.value = 'password'
    await refreshStatus()
    if (current !== generation || !props.open) return

    // 过期锁定时绝不自动触发人脸识别：仅探测可用性，由用户主动点击触发
    if (supportsVaultBiometric() && loadSecurityLockPrefs().biometricVaultEnabled) {
      try {
        const info = await checkBiometricAvailability()
        if (generation !== current || !props.open) return
        biometricAvailable.value = info.available
        biometricLabel.value = info.label || '面容 ID'
        biometryType.value = info.biometryType
        if (info.available && isVaultBiometricEnrolled() && !vaultStatus.value.locked) {
          mode.value = 'biometric'
        }
      } catch {
        // fall back to password mode
      }
    }

    app = document.getElementById('app')
    if (app) {
      previousInert = app.inert
      app.inert = true
    }
    await nextTick()
    if (current === generation && props.open) {
      if (mode.value === 'password' && !vaultStatus.value.locked) {
        passcodeRef.value?.focus()
      } else {
        panel.value?.focus({ preventScroll: true })
      }
    }
  },
  { immediate: true, flush: 'post' },
)

onBeforeUnmount(() => {
  generation++
  release()
})

async function unlock(biometric = false) {
  if (!props.open || busy.value) return
  if (!biometric && !password.value) return
  const current = generation
  busy.value = true
  error.value = ''
  try {
    const idleMinutes = loadSecurityLockPrefs().vaultIdleMinutes
    const result = biometric
      ? await unlockVaultWithBiometric(idleMinutes)
      : await unlockVaultWithPassword(password.value, idleMinutes)
    if (current !== generation || !props.open) {
      void mobileDriveApi.lockCurrentPrivateSession(result.privateToken).catch(() => {})
      return
    }
    setVaultToken(result.privateToken, { expiresAt: result.expiresAt, idleMinutes: result.idleMinutes })
    password.value = ''
    emit('unlocked')
  } catch (e) {
    if (current !== generation) return
    error.value = normalizeErrorMessage(e, biometric ? `${biometricLabel.value}验证未通过，请使用私密密码解锁` : '私密密码验证失败')
    if (biometric) {
      mode.value = 'password'
      focusPasscode()
    } else {
      password.value = ''
      shakeKey.value++
      await refreshStatus()
      focusPasscode()
    }
  } finally {
    if (current === generation) busy.value = false
  }
}

async function handleResetSubmit() {
  if (busy.value) return
  error.value = ''
  if (!resetForm.loginPassword) {
    error.value = '请输入账号登录密码'
    return
  }
  if (resetForm.newPassword.length < 4 || resetForm.newPassword.length > 32) {
    error.value = '私密空间密码长度须为 4–32 位'
    return
  }
  if (resetForm.newPassword !== resetForm.confirmPassword) {
    error.value = '两次输入的新私密密码不一致'
    return
  }
  const current = generation
  busy.value = true
  try {
    const nextStatus = await mobileDriveApi.resetVaultPassword(resetForm.loginPassword, resetForm.newPassword)
    void revokeVaultEnrollment().catch(() => {})
    if (current !== generation || !props.open) return
    vaultStatus.value = nextStatus
    startCountdownIfNeeded()
    const idleMinutes = loadSecurityLockPrefs().vaultIdleMinutes
    const res = await unlockVaultWithPassword(resetForm.newPassword, idleMinutes)
    if (current !== generation || !props.open) {
      void mobileDriveApi.lockCurrentPrivateSession(res.privateToken).catch(() => {})
      return
    }
    setVaultToken(res.privateToken, { expiresAt: res.expiresAt, idleMinutes: res.idleMinutes })
    toast.success('私密空间密码已重置并解锁')
    emit('unlocked')
  } catch (e) {
    if (current === generation) error.value = normalizeErrorMessage(e, '重置私密空间密码失败')
  } finally {
    if (current === generation) busy.value = false
  }
}

function switchToPassword() {
  mode.value = 'password'
  error.value = ''
  focusPasscode()
}

function switchToReset() {
  mode.value = 'reset'
  error.value = ''
  resetForm.loginPassword = ''
  resetForm.newPassword = ''
  resetForm.confirmPassword = ''
}

function trap(event: KeyboardEvent) {
  if (event.key !== 'Tab') return
  const focusable = panel.value?.querySelectorAll<HTMLElement>('input:not(:disabled),select:not(:disabled),button:not(:disabled)')
  if (!focusable?.length) {
    event.preventDefault()
    return
  }
  const first = focusable[0]!
  const last = focusable[focusable.length - 1]!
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
    <div v-if="open" class="private-expiry-cover" role="dialog" aria-modal="true" aria-label="私密会话已锁定" @keydown="trap">
      <!-- 模式 1：使用登录密码重置私密空间密码 -->
      <form
        v-if="mode === 'reset'"
        ref="panel"
        tabindex="-1"
        class="private-expiry-panel ios-sheet ios-sheet-open flex flex-col gap-3.5"
        @submit.prevent="handleResetSubmit"
      >
        <div class="flex flex-col items-center text-center gap-1.5">
          <span class="inline-flex h-12 w-12 items-center justify-center rounded-2xl bg-primary/10 text-primary">
            <KeyRound :size="22" />
          </span>
          <h2 class="text-lg font-semibold">重置私密空间密码</h2>
          <p class="text-xs text-muted-foreground">验证账号登录密码后可重新设置并立即解锁。</p>
        </div>

        <div class="flex justify-end">
          <button type="button" class="inline-flex items-center gap-1 text-xs text-muted-foreground" @click="showResetPwd = !showResetPwd">
            <EyeOff v-if="showResetPwd" :size="14" />
            <Eye v-else :size="14" />
            <span>{{ showResetPwd ? '隐藏' : '显示' }}</span>
          </button>
        </div>

        <input
          v-model="resetForm.loginPassword"
          :type="showResetPwd ? 'text' : 'password'"
          autocomplete="current-password"
          placeholder="账号登录密码"
          class="h-11 rounded-xl border border-input bg-background px-3 text-sm"
          :disabled="busy"
        />
        <input
          v-model="resetForm.newPassword"
          :type="showResetPwd ? 'text' : 'password'"
          autocomplete="new-password"
          placeholder="新私密空间密码（4–32 位）"
          class="h-11 rounded-xl border border-input bg-background px-3 text-sm"
          :disabled="busy"
        />
        <input
          v-model="resetForm.confirmPassword"
          :type="showResetPwd ? 'text' : 'password'"
          autocomplete="new-password"
          placeholder="确认新私密空间密码"
          class="h-11 rounded-xl border border-input bg-background px-3 text-sm"
          :disabled="busy"
        />

        <p v-if="error" role="alert" class="text-xs text-destructive text-center">{{ error }}</p>

        <IosButton block round type="primary" native-type="submit" :loading="busy">验证并重置解锁</IosButton>
        <IosButton block variant="ghost" :disabled="busy" @click="switchToPassword">返回解锁</IosButton>
      </form>

      <!-- 模式 2：已触发 5 次错误限制 -->
      <div
        v-else-if="vaultStatus.locked"
        ref="panel"
        tabindex="-1"
        class="private-expiry-panel ios-sheet ios-sheet-open flex flex-col items-center gap-4 text-center"
      >
        <span class="inline-flex h-16 w-16 items-center justify-center rounded-full bg-destructive/10 text-destructive">
          <Lock :size="28" />
        </span>
        <div class="space-y-1.5">
          <h2 class="text-lg font-semibold">私密密码已限制尝试</h2>
          <p class="text-xs text-muted-foreground leading-relaxed">
            连续输入错误已达 {{ vaultStatus.maxAttempts }} 次，请
            <span class="font-medium text-foreground tabular-nums">{{ lockoutRemainingText }}</span>
            后再试，或使用账号登录密码重置。
          </p>
        </div>
        <IosButton block round type="primary" @click="switchToReset">使用登录密码重置</IosButton>
        <IosButton block variant="ghost" @click="emit('leave')">返回普通内容</IosButton>
      </div>

      <!-- 模式 3：过期锁定 -> 手动点击触发人脸解锁（绝不自动弹出） -->
      <div
        v-else-if="mode === 'biometric' && canUseBiometric"
        ref="panel"
        tabindex="-1"
        class="private-expiry-panel ios-sheet ios-sheet-open flex flex-col items-center gap-5 text-center"
      >
        <div class="flex flex-col items-center gap-2">
          <CloudIllustration kind="vault" class="size-16" />
          <h2 class="text-lg font-semibold">私密内容已锁定</h2>
          <p class="text-xs text-muted-foreground">会话已过期，已清除本页私密内容。请点击下方验证身份。</p>
        </div>

        <button
          type="button"
          class="group flex flex-col items-center gap-2.5 rounded-3xl px-6 py-4 transition-transform active:scale-95 disabled:opacity-60"
          :disabled="busy"
          @click="unlock(true)"
        >
          <span class="inline-flex h-20 w-20 items-center justify-center rounded-full border border-primary/25 bg-primary/10 text-primary shadow-sm transition-colors group-active:bg-primary/20">
            <Fingerprint v-if="biometryType === 'fingerprint'" :size="36" :stroke-width="1.6" />
            <ScanFace v-else :size="36" :stroke-width="1.6" />
          </span>
          <span class="text-sm font-medium text-primary">
            {{ busy ? `正在验证${biometricLabel}…` : `轻点使用${biometricLabel}解锁` }}
          </span>
        </button>

        <p v-if="error" role="alert" class="text-xs text-destructive">{{ error }}</p>

        <div class="flex w-full flex-col gap-2">
          <button
            type="button"
            class="py-1.5 text-xs text-muted-foreground active:text-foreground"
            :disabled="busy"
            @click="switchToPassword"
          >
            改用私密密码解锁
          </button>
          <IosButton block variant="ghost" :disabled="busy" @click="emit('leave')">返回普通内容</IosButton>
        </div>
      </div>

      <!-- 模式 4：密码解锁（专用居中向外扩散输入，自动聚焦） -->
      <form
        v-else
        ref="panel"
        tabindex="-1"
        class="private-expiry-panel ios-sheet ios-sheet-open flex flex-col gap-4"
        @submit.prevent="unlock(false)"
      >
        <div class="flex flex-col items-center text-center gap-1.5">
          <CloudIllustration kind="vault" class="size-16" />
          <h2 class="text-lg font-semibold">私密内容已锁定</h2>
          <p class="text-xs text-muted-foreground">请输入私密空间独立密码以重新解锁。</p>
        </div>

        <VaultPasscodeInput
          ref="passcodeRef"
          v-model="password"
          placeholder="输入私密空间密码"
          :disabled="busy"
          :autofocus="true"
          :shake-key="shakeKey"
          @submit="unlock(false)"
        />

        <p v-if="error" role="alert" class="text-xs text-destructive text-center">{{ error }}</p>
        <p v-else-if="vaultStatus.failedAttempts > 0" class="text-xs text-amber-600 dark:text-amber-400 text-center">
          已错误 {{ vaultStatus.failedAttempts }} 次，还可尝试 {{ Math.max(0, vaultStatus.maxAttempts - vaultStatus.failedAttempts) }} 次
        </p>

        <IosButton block round type="primary" native-type="submit" :loading="busy" :disabled="!password">
          验证并解锁
        </IosButton>

        <div class="flex items-center justify-center gap-4 text-xs text-muted-foreground">
          <button
            v-if="canUseBiometric"
            type="button"
            class="py-1 active:text-foreground"
            :disabled="busy"
            @click="mode = 'biometric'; error = ''"
          >
            改用{{ biometricLabel }}
          </button>
          <button
            type="button"
            class="py-1 active:text-foreground"
            :disabled="busy"
            @click="switchToReset"
          >
            忘记私密密码？
          </button>
        </div>

        <IosButton block variant="ghost" :disabled="busy" @click="emit('leave')">返回普通内容</IosButton>
      </form>
    </div>
  </Teleport>
</template>

<style scoped>
.private-expiry-cover {
  position: fixed;
  inset: 0;
  z-index: 2147483000;
  display: grid;
  place-items: center;
  overflow-y: auto;
  padding: calc(20px + var(--safe-top)) 20px calc(20px + var(--safe-bottom));
  background: var(--m-page-bg);
  color: var(--foreground);
}
.private-expiry-panel.ios-sheet {
  position: relative;
  inset: auto;
  translate: none;
  transform: none;
  width: min(100%, 360px);
  margin: auto;
  padding: 24px;
  border-radius: 28px !important;
  box-shadow: var(--soft-shadow-float);
}
</style>
