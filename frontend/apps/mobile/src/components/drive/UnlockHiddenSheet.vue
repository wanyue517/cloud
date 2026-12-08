<script setup lang="ts">
import CloudIllustration from '@repo/ui/CloudIllustration.vue'
import { computed, nextTick, onBeforeUnmount, ref, watch } from 'vue'
import { useRouter } from 'vue-router'
import IosButton from '@/components/ios/IosButton.vue'
import VaultPasscodeInput from '@/components/drive/VaultPasscodeInput.vue'
import VaultResetSheet from '@/components/drive/VaultResetSheet.vue'
import { BottomSheet } from '@/components/common'
import { showToast } from '@/lib/feedback'
import { Fingerprint, Loader2, Lock, ScanFace } from '@lucide/vue'
import { setVaultToken } from '@repo/session/request'
import { normalizeErrorMessage } from '@repo/drive-core/errors'
import { mobileDriveApi, type VaultPasswordStatus } from '@/api/drive'
import {
  isVaultBiometricEnrolled,
  supportsVaultBiometric,
  unlockVaultWithBiometric,
  unlockVaultWithPassword,
} from '@/native/vault-biometric'
import {
  checkBiometricAvailability,
  loadSecurityLockPrefs,
  type BiometricAvailability,
} from '@/native'

const props = defineProps<{
  open: boolean
  spaceId: string
  spaceName?: string
}>()

const emit = defineEmits<{
  'update:open': [value: boolean]
  unlocked: []
}>()

const router = useRouter()
const VAULT_UNLOCK_METHOD_KEY = 'cloudlane:vault-unlock-method'

function loadPreferredUnlockMethod(): 'biometric' | 'password' {
  try {
    return localStorage.getItem(VAULT_UNLOCK_METHOD_KEY) === 'password' ? 'password' : 'biometric'
  } catch {
    return 'biometric'
  }
}

const password = ref('')
const unlocking = ref(false)
const unlockError = ref('')
const passcodeShakeKey = ref(0)
const passcodeInputRef = ref<InstanceType<typeof VaultPasscodeInput> | null>(null)
const vaultStatus = ref<VaultPasswordStatus | null>(null)
const loadingStatus = ref(false)
const forcePasswordFallback = ref(false)
const resetSheetOpen = ref(false)
const preferredUnlockMethod = ref<'biometric' | 'password'>(loadPreferredUnlockMethod())
const lockoutNowTick = ref(Date.now())
let lockoutTimer: ReturnType<typeof setInterval> | undefined
let openSeq = 0

const biometricInfo = ref<BiometricAvailability>({
  available: false,
  biometryType: 'none',
  label: '面容 ID',
})
const biometricVaultEnabled = ref(loadSecurityLockPrefs().biometricVaultEnabled)

const canUseBiometric = computed(() =>
  biometricInfo.value.available
  && biometricVaultEnabled.value
  && supportsVaultBiometric()
  && isVaultBiometricEnrolled()
  && Boolean(vaultStatus.value?.configured)
  && !vaultStatus.value?.locked,
)

const activeUnlockMode = computed<'biometric' | 'password'>(() =>
  !forcePasswordFallback.value && canUseBiometric.value && preferredUnlockMethod.value === 'biometric'
    ? 'biometric'
    : 'password',
)

const lockoutRemainingSec = computed(() => {
  if (!vaultStatus.value?.locked || !vaultStatus.value.lockedUntil) return 0
  const untilMs = Date.parse(vaultStatus.value.lockedUntil)
  if (!Number.isFinite(untilMs)) return 0
  return Math.max(0, Math.ceil((untilMs - lockoutNowTick.value) / 1000))
})

const lockoutRemainingText = computed(() => {
  const sec = lockoutRemainingSec.value
  const min = Math.floor(sec / 60)
  const rem = sec % 60
  return min > 0 ? `${min} 分 ${String(rem).padStart(2, '0')} 秒` : `${rem} 秒`
})

function clearLockoutTimer() {
  if (lockoutTimer) {
    clearInterval(lockoutTimer)
    lockoutTimer = undefined
  }
}

function syncLockoutTimer() {
  clearLockoutTimer()
  if (!vaultStatus.value?.locked || !vaultStatus.value.lockedUntil) return
  lockoutNowTick.value = Date.now()
  lockoutTimer = setInterval(() => {
    lockoutNowTick.value = Date.now()
    if (lockoutRemainingSec.value <= 0) {
      clearLockoutTimer()
      void refreshVaultStatus()
    }
  }, 1000)
}

async function refreshVaultStatus() {
  try {
    vaultStatus.value = await mobileDriveApi.vaultPasswordStatus()
    syncLockoutTimer()
  } catch {
    if (!vaultStatus.value) {
      vaultStatus.value = { configured: true, failedAttempts: 0, maxAttempts: 5, locked: false, lockedUntil: null }
    }
  }
}

function focusUnlockPasscode() {
  void nextTick(() => {
    if (props.open && vaultStatus.value?.configured && !vaultStatus.value.locked && activeUnlockMode.value === 'password') {
      passcodeInputRef.value?.focus()
    }
  })
}

function switchUnlockMethod(method: 'biometric' | 'password') {
  preferredUnlockMethod.value = method
  forcePasswordFallback.value = method === 'password'
  unlockError.value = ''
  try { localStorage.setItem(VAULT_UNLOCK_METHOD_KEY, method) } catch { /* ignore */ }
  if (method === 'password') focusUnlockPasscode()
}

async function handleBiometricUnlock() {
  if (unlocking.value || !props.open) return
  const seq = openSeq
  unlocking.value = true
  unlockError.value = ''
  try {
    const idleMinutes = loadSecurityLockPrefs().vaultIdleMinutes
    const res = await unlockVaultWithBiometric(idleMinutes)
    if (!props.open || seq !== openSeq) {
      void mobileDriveApi.lockCurrentPrivateSession(res.privateToken).catch(() => {})
      return
    }
    forcePasswordFallback.value = false
    switchUnlockMethod('biometric')
    setVaultToken(res.privateToken, { expiresAt: res.expiresAt, idleMinutes: res.idleMinutes })
    showToast('已解锁隐藏项')
    emit('update:open', false)
    emit('unlocked')
  } catch (err) {
    if (props.open && seq === openSeq) {
      forcePasswordFallback.value = true
      unlockError.value = normalizeErrorMessage(err, `${biometricInfo.value.label}验证未通过，请输入私密密码`)
      focusUnlockPasscode()
    }
  } finally {
    unlocking.value = false
  }
}

async function handlePasswordUnlock() {
  if (unlocking.value || !password.value) return
  const seq = openSeq
  unlocking.value = true
  unlockError.value = ''
  try {
    const idleMinutes = loadSecurityLockPrefs().vaultIdleMinutes
    const res = await unlockVaultWithPassword(password.value, idleMinutes)
    if (!props.open || seq !== openSeq) {
      void mobileDriveApi.lockCurrentPrivateSession(res.privateToken).catch(() => {})
      return
    }
    biometricVaultEnabled.value = loadSecurityLockPrefs().biometricVaultEnabled
    forcePasswordFallback.value = false
    setVaultToken(res.privateToken, { expiresAt: res.expiresAt, idleMinutes: res.idleMinutes })
    password.value = ''
    showToast('已解锁隐藏项')
    emit('update:open', false)
    emit('unlocked')
  } catch (err) {
    if (props.open && seq === openSeq) {
      password.value = ''
      passcodeShakeKey.value++
      await refreshVaultStatus()
      unlockError.value = normalizeErrorMessage(err, '私密密码不正确，请重试')
      focusUnlockPasscode()
    }
  } finally {
    unlocking.value = false
  }
}

async function handleVaultPasswordResetSuccess(newPassword: string) {
  await refreshVaultStatus()
  unlockError.value = ''
  password.value = ''
  unlocking.value = true
  try {
    const idleMinutes = loadSecurityLockPrefs().vaultIdleMinutes
    const res = await unlockVaultWithPassword(newPassword, idleMinutes)
    biometricVaultEnabled.value = loadSecurityLockPrefs().biometricVaultEnabled
    forcePasswordFallback.value = false
    switchUnlockMethod(isVaultBiometricEnrolled() ? 'biometric' : 'password')
    setVaultToken(res.privateToken, { expiresAt: res.expiresAt, idleMinutes: res.idleMinutes })
    showToast('已解锁隐藏项')
    emit('update:open', false)
    emit('unlocked')
  } catch (err) {
    unlockError.value = normalizeErrorMessage(err, '密码已重置，请输入新私密密码验证')
    focusUnlockPasscode()
  } finally {
    unlocking.value = false
  }
}

function goSetupPrivatePassword() {
  emit('update:open', false)
  void router.push('/private')
}

watch(
  () => props.open,
  async opened => {
    openSeq++
    if (!opened) {
      clearLockoutTimer()
      return
    }
    const seq = openSeq
    password.value = ''
    unlockError.value = ''
    forcePasswordFallback.value = false
    preferredUnlockMethod.value = loadPreferredUnlockMethod()
    biometricVaultEnabled.value = loadSecurityLockPrefs().biometricVaultEnabled
    loadingStatus.value = true
    try {
      const [bio] = await Promise.all([
        checkBiometricAvailability().catch(() => biometricInfo.value),
        refreshVaultStatus(),
      ])
      if (!props.open || seq !== openSeq) return
      biometricInfo.value = bio
    } finally {
      if (seq === openSeq) loadingStatus.value = false
    }
    if (!props.open || seq !== openSeq) return
    if (canUseBiometric.value && activeUnlockMode.value === 'biometric') {
      void handleBiometricUnlock()
    } else {
      focusUnlockPasscode()
    }
  },
)

onBeforeUnmount(() => {
  openSeq++
  clearLockoutTimer()
})
</script>

<template>
  <BottomSheet
    :open="props.open"
    title="验证身份查看隐藏项"
    :subtitle="props.spaceName ? `空间：${props.spaceName}` : undefined"
    @update:open="emit('update:open', $event)"
  >
    <div v-if="loadingStatus" class="flex flex-col items-center justify-center py-10 gap-2.5 text-xs text-muted-foreground">
      <Loader2 :size="22" class="animate-spin text-primary" />
      <span>正在检查安全验证方式…</span>
    </div>

    <!-- 尚未设置私密密码 -->
    <div v-else-if="vaultStatus && !vaultStatus.configured" class="space-y-4 pb-2 text-center">
      <div class="flex flex-col items-center gap-2 pt-2">
        <CloudIllustration kind="vault" class="size-16" />
        <h3 class="text-base font-semibold text-foreground">尚未设置私密空间密码</h3>
        <p class="text-xs text-muted-foreground leading-relaxed">
          查看隐藏项与私密空间共用独立私密密码，请先前往私密空间完成设置。
        </p>
      </div>
      <div class="flex gap-2">
        <IosButton block round plain native-type="button" @click="emit('update:open', false)">
          取消
        </IosButton>
        <IosButton block round type="primary" native-type="button" @click="goSetupPrivatePassword">
          前往设置
        </IosButton>
      </div>
    </div>

    <!-- 尝试次数过多被临时锁定 -->
    <div v-else-if="vaultStatus?.locked" class="space-y-4 pb-2 text-center">
      <div class="flex flex-col items-center gap-2 pt-2">
        <span class="inline-flex h-14 w-14 items-center justify-center rounded-full bg-destructive/10 text-destructive">
          <Lock :size="24" />
        </span>
        <h3 class="text-base font-semibold text-foreground">私密密码尝试次数过多</h3>
        <p class="text-xs text-muted-foreground leading-relaxed">
          已连续输入错误 {{ vaultStatus.maxAttempts }} 次，请
          <span class="font-medium text-foreground tabular-nums">{{ lockoutRemainingText }}</span>
          后再试，或使用账号登录密码重置。
        </p>
      </div>
      <div class="space-y-2">
        <IosButton block round type="primary" native-type="button" @click="resetSheetOpen = true">
          使用登录密码重置私密密码
        </IosButton>
        <IosButton block round plain native-type="button" @click="emit('update:open', false)">
          取消
        </IosButton>
      </div>
    </div>

    <!-- 常规验证：优先面容/指纹，失败或手动切换后使用居中私密密码输入 -->
    <form
      v-else
      class="space-y-4 pb-2"
      @submit.prevent="activeUnlockMode === 'biometric' ? handleBiometricUnlock() : handlePasswordUnlock()"
    >
      <div class="flex flex-col items-center text-center gap-1.5 pt-1">
        <CloudIllustration kind="vault" class="size-16" />
        <p class="text-xs text-muted-foreground">
          {{ activeUnlockMode === 'biometric' ? `使用${biometricInfo.label}验证身份以查看隐藏项` : '输入私密空间密码以查看隐藏项' }}
        </p>
      </div>

      <div v-if="activeUnlockMode === 'biometric'" class="flex flex-col items-center py-2">
        <button
          type="button"
          class="group flex flex-col items-center gap-2.5 rounded-3xl px-6 py-3 transition-transform active:scale-95 disabled:opacity-60"
          :disabled="unlocking"
          @click="handleBiometricUnlock"
        >
          <span class="inline-flex h-20 w-20 items-center justify-center rounded-full border border-primary/25 bg-primary/10 text-primary shadow-sm transition-colors group-active:bg-primary/20">
            <Fingerprint v-if="biometricInfo.biometryType === 'fingerprint'" :size="36" :stroke-width="1.6" />
            <ScanFace v-else :size="36" :stroke-width="1.6" />
          </span>
          <span class="text-sm font-medium text-primary">
            {{ unlocking ? `正在验证${biometricInfo.label}…` : `轻点使用${biometricInfo.label}解锁` }}
          </span>
        </button>
      </div>

      <VaultPasscodeInput
        v-else
        ref="passcodeInputRef"
        v-model="password"
        placeholder="输入私密空间密码"
        :disabled="unlocking"
        :autofocus="true"
        :shake-key="passcodeShakeKey"
        @submit="handlePasswordUnlock"
      />

      <p v-if="unlockError" class="text-xs text-destructive text-center">{{ unlockError }}</p>
      <p
        v-else-if="activeUnlockMode === 'password' && vaultStatus && vaultStatus.failedAttempts > 0"
        class="text-xs text-amber-600 dark:text-amber-400 text-center"
      >
        已错误 {{ vaultStatus.failedAttempts }} 次，还可尝试 {{ Math.max(0, vaultStatus.maxAttempts - vaultStatus.failedAttempts) }} 次
      </p>

      <div class="space-y-2.5">
        <IosButton
          v-if="activeUnlockMode === 'password'"
          block
          round
          type="primary"
          native-type="submit"
          :loading="unlocking"
          :disabled="!password"
        >
          验证并显示
        </IosButton>

        <div class="flex items-center justify-center gap-4">
          <button
            v-if="canUseBiometric"
            type="button"
            class="px-2 py-1 text-xs text-muted-foreground active:text-foreground"
            :disabled="unlocking"
            @click="activeUnlockMode === 'biometric' ? switchUnlockMethod('password') : (forcePasswordFallback = false, handleBiometricUnlock())"
          >
            {{ activeUnlockMode === 'biometric' ? '改用私密密码验证' : `使用${biometricInfo.label}验证` }}
          </button>
          <button
            type="button"
            class="px-2 py-1 text-xs text-muted-foreground active:text-foreground"
            :disabled="unlocking"
            @click="resetSheetOpen = true"
          >
            忘记私密密码？
          </button>
        </div>
      </div>

      <p class="text-[11px] text-center text-muted-foreground/80">
        解锁后空闲 {{ loadSecurityLockPrefs().vaultIdleMinutes }} 分钟自动重新锁定
      </p>
    </form>

    <VaultResetSheet
      v-model:open="resetSheetOpen"
      @success="handleVaultPasswordResetSuccess"
    />
  </BottomSheet>
</template>
