<script setup lang="ts">
import { nextTick, onBeforeUnmount, onMounted, ref } from 'vue'
import { hasVaultToken, getPrivateSpaceToken, clearPrivateSpaceToken, onPrivateSessionChange } from '@repo/session/private-session'
import { acknowledgeNativePrivacy, syncNativePrivacy } from '@/native/privacy'
import { lockNativePrivateManualUploads } from '@/native/live-photo'
import IosButton from '@/components/ios/IosButton.vue'
import { Fingerprint, ShieldCheck } from '@lucide/vue'
import CloudIllustration from '@repo/ui/CloudIllustration.vue'
import { getAccessToken } from '@repo/session/auth'
import { normalizeErrorMessage } from '@repo/drive-core/errors'
import { mobileDriveApi } from '@/api/drive'
import {
  authenticateBiometric,
  getNativePlatform,
  checkBiometricAvailability,
  loadSecurityLockPrefs,
  mobileCapabilities,
  onAppStateChange,
  type BiometricAvailability,
} from '@/native'

const brandLogoUrl = `${import.meta.env.BASE_URL}brand/icon-180.png`
const privacyBlurActive = ref(false)
const startupLocked = ref(Boolean(loadSecurityLockPrefs().appStartupLockEnabled && getAccessToken()))
const biometricInfo = ref<BiometricAvailability>({
  available: false,
  biometryType: 'none',
  label: '不支持',
})
const password = ref('')
const verifying = ref(false)
const errorText = ref('')

let stopStateWatch: (() => void) | null = null
let stopPrivateWatch: (() => void) | undefined
function updateNativePolicy() { const p = loadSecurityLockPrefs(); void syncNativePrivacy(p.backgroundBlurEnabled || p.appStartupLockEnabled) }
function lockAfterBackground() {
  const latest = loadSecurityLockPrefs()
  if (latest.appStartupLockEnabled && getAccessToken()) startupLocked.value = true
  if (hasVaultToken()) {
    const token = getPrivateSpaceToken()
    clearPrivateSpaceToken()
    if (token) void mobileDriveApi.lockCurrentPrivateSession(token).catch(() => {})
  }
  void lockNativePrivateManualUploads().catch(() => {})
}
async function onActive(event?: Event) {
  if ((event as CustomEvent<{ backgrounded?: boolean }> | undefined)?.detail?.backgrounded) lockAfterBackground()
  privacyBlurActive.value = false
  // Expiry is checked before uncovering; private sessions are locked on background.
  hasVaultToken()
  await nextTick()
  await acknowledgeNativePrivacy()
}

async function tryBiometricUnlock() {
  errorText.value = ''
  const res = await authenticateBiometric('解锁 挽月云盘 应用')
  if (res.ok) {
    startupLocked.value = false
    password.value = ''
    return
  }
  errorText.value = res.message || '生物识别未通过，请使用登录密码解锁'
}

async function handlePasswordUnlock() {
  if (!password.value.trim() || verifying.value) return
  verifying.value = true
  errorText.value = ''
  try {
    // The application lock verifies the password; do not grant access to the private vault as a side effect.
    const result = await mobileDriveApi.unlockVault(password.value, 15)
    void mobileDriveApi.lockCurrentPrivateSession(result.privateToken).catch(() => {})
    startupLocked.value = false
    password.value = ''
  } catch (err) {
    errorText.value = normalizeErrorMessage(err, '密码验证失败，请重试')
  } finally {
    verifying.value = false
  }
}

onMounted(() => {
  if (typeof window !== 'undefined') {
    ;(window as Window & { __cloudlanePrivacyMounted?: boolean }).__cloudlanePrivacyMounted = true
  }
  if (!mobileCapabilities.appSecurityShield) {
    void acknowledgeNativePrivacy()
    return
  }
  updateNativePolicy()
  stopPrivateWatch = onPrivateSessionChange(updateNativePolicy)
  window.addEventListener('cloudlane-native-active', onActive)
  window.addEventListener('cloudlane-native-background', lockAfterBackground)
  stopStateWatch = onAppStateChange((isActive) => {
    // Native foreground event owns the unlock handshake; a permission sheet or native
    // video player modal is not a background transition.
    if (isActive) {
      privacyBlurActive.value = false
      // Android uses the Capacitor event as a fallback; iOS waits for the native background flag.
      if (getNativePlatform() !== 'ios') void onActive()
      return
    }
    // On iOS, SceneDelegate owns the native privacy cover for real background transitions.
    // Never trap the WebView in a web-layer blur overlay when native views are presented.
    if (getNativePlatform() === 'ios') return
    const latest = loadSecurityLockPrefs()
    privacyBlurActive.value = latest.backgroundBlurEnabled || latest.appStartupLockEnabled || hasVaultToken()
  })
  void checkBiometricAvailability().then(info => { biometricInfo.value = info }).catch(() => {})
  void onActive()
})
onBeforeUnmount(() => {
  if (typeof window !== 'undefined') {
    ;(window as Window & { __cloudlanePrivacyMounted?: boolean }).__cloudlanePrivacyMounted = false
  }
  stopStateWatch?.()
  stopPrivateWatch?.()
  window.removeEventListener('cloudlane-native-active', onActive)
  window.removeEventListener('cloudlane-native-background', lockAfterBackground)
})
</script>

<template>
  <Teleport to="body">
  <!-- 后台防偷窥隐私保护遮罩 -->
  <div
    v-if="privacyBlurActive"
    class="fixed inset-0 z-[2147483647] flex flex-col items-center justify-center bg-background/95 backdrop-blur-xl select-none"
    aria-label="后台隐私保护遮罩"
  >
    <div class="flex h-[88px] w-[88px] items-center justify-center rounded-[22px] bg-white p-1.5 shadow-[0_10px_28px_rgba(15,23,42,0.1)]">
      <img :src="brandLogoUrl" alt="挽月云盘" class="h-full w-full rounded-[16px] object-contain" />
    </div>
    <p class="mt-4 text-xl font-semibold tracking-wide text-foreground">挽月云盘</p>
    <div class="mt-2.5 inline-flex items-center gap-1.5 rounded-full bg-muted/80 px-3 py-1 text-xs font-medium text-muted-foreground">
      <ShieldCheck :size="14" />
      <span>隐私保护中</span>
    </div>
  </div>

  <!-- 应用启动锁界面（生物识别优先，失败/取消平滑降级密码输入） -->
  <div
    v-else-if="startupLocked"
    class="fixed inset-0 z-[2147483646] flex flex-col items-center justify-center bg-background px-6"
    role="dialog"
    aria-modal="true"
    aria-label="应用安全锁"
  >
    <div class="w-full max-w-xs space-y-5 text-center">
      <CloudIllustration kind="vault" class="mx-auto size-24" />
      <div class="space-y-1">
        <h2 class="text-lg font-semibold text-foreground">挽月云盘 已锁定</h2>
        <p class="text-xs text-muted-foreground">请验证身份以继续访问您的云端文件</p>
      </div>

      <p
        v-if="errorText"
        class="rounded-xl bg-destructive/10 px-3 py-2 text-xs text-destructive"
      >
        {{ errorText }}
      </p>

      <IosButton
        v-if="biometricInfo.available"
        block
        round
        type="primary"
        class="!h-11"
        @click="tryBiometricUnlock"
      >
        <span class="inline-flex items-center gap-2">
          <Fingerprint :size="18" />
          <span>使用{{ biometricInfo.label }}解锁</span>
        </span>
      </IosButton>

      <form class="space-y-3 pt-1" @submit.prevent="handlePasswordUnlock">
        <input
          v-model="password"
          type="password"
          autocomplete="current-password"
          placeholder="输入登录密码解锁"
          class="w-full h-11 rounded-xl border border-input bg-card px-3.5 text-sm text-foreground outline-none"
        />
        <IosButton
          block
          round
          :plain="biometricInfo.available"
          type="primary"
          native-type="submit"
          :loading="verifying"
          class="!h-10"
        >
          使用密码解锁
        </IosButton>
      </form>
    </div>
  </div>
  </Teleport>
</template>
