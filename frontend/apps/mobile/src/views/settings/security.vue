<script setup lang="ts">
import CloudIllustration from '@repo/ui/CloudIllustration.vue'
import { onMounted, reactive, ref } from 'vue'
import IosButton from '@/components/ios/IosButton.vue'
import IosSwitch from '@/components/ios/IosSwitch.vue'
import { showConfirmDialog } from '@/lib/feedback'
import { ChevronDown, ChevronRight, Clock, Eye, EyeOff, Fingerprint, KeyRound, Lock, Monitor, RefreshCw, Shield, Trash2 } from '@lucide/vue'
import { toast } from '@/lib/feedback'
import { normalizeErrorMessage } from '@repo/drive-core/errors'
import { formatDateTime } from '@repo/drive-core/format'
import { clearPrivateSpaceToken } from '@repo/session/request'
import { accountApi, type DeviceSessionItem } from '@/api/account'
import { mobileDriveApi, type VaultPasswordStatus } from '@/api/drive'
import VaultResetSheet from '@/components/drive/VaultResetSheet.vue'
import {
  checkBiometricAvailability,
  loadSecurityLockPrefs,
  mobileCapabilities,
  saveSecurityLockPrefs,
  VAULT_IDLE_LOCK_OPTIONS,
  type BiometricAvailability,
} from '@/native'
import { supportsVaultBiometric, revokeVaultEnrollment } from '@/native/vault-biometric'
import { BottomSheet, DirectoryLoading, EmptyState, MobileShell } from '@/components/common'

const pwdForm = reactive({
  currentPassword: '',
  newPassword: '',
  confirmPassword: '',
})
const passwordOpen = ref(false)
const devicesOpen = ref(false)
const showPwd = ref(false)
const pwdSaving = ref(false)

const vaultPwdStatus = ref<VaultPasswordStatus>({
  configured: false,
  failedAttempts: 0,
  maxAttempts: 5,
  locked: false,
  lockedUntil: null,
})
const vaultPwdStatusLoading = ref(true)
const vaultPwdOpen = ref(false)
const vaultResetOpen = ref(false)
const showVaultPwd = ref(false)
const vaultPwdSaving = ref(false)
const vaultPwdForm = reactive({
  currentPassword: '',
  newPassword: '',
  confirmPassword: '',
})

const sessions = ref<DeviceSessionItem[]>([])
const sessionsLoading = ref(true)
const revokingId = ref('')
const biometricInfo = ref<BiometricAvailability>({
  available: false,
  biometryType: 'none',
  label: '不支持',
})
const lockPrefs = reactive(loadSecurityLockPrefs())

function updateLockPref(key: 'biometricVaultEnabled' | 'appStartupLockEnabled' | 'backgroundBlurEnabled', val: boolean) {
  lockPrefs[key] = val
  if (key === 'biometricVaultEnabled') {
    lockPrefs.biometricVaultOptOut = !val
    saveSecurityLockPrefs({ biometricVaultEnabled: val, biometricVaultOptOut: !val })
    if (val) toast.success('已开启，下一次密码解锁时自动授权面容凭证')
    else void revokeVaultEnrollment().then(() => toast.success('已关闭面容解锁')).catch(() => toast.error('撤销凭证未完全成功，请检查网络'))
  } else {
    saveSecurityLockPrefs({ [key]: val })
    toast.success('安全锁设置已保存')
  }
}

function updateVaultIdleMinutes(minutes: number) {
  lockPrefs.vaultIdleMinutes = minutes
  saveSecurityLockPrefs({ vaultIdleMinutes: minutes })
  toast.success('私密空间空闲锁定时间已保存')
}

async function loadSessions() {
  sessionsLoading.value = true
  try {
    sessions.value = await accountApi.listSessions()
  } catch (err) {
    toast.error(normalizeErrorMessage(err, '加载活跃设备失败'))
  } finally {
    sessionsLoading.value = false
  }
}

async function loadVaultPasswordStatus() {
  vaultPwdStatusLoading.value = true
  try {
    vaultPwdStatus.value = await mobileDriveApi.vaultPasswordStatus()
  } catch {
    // ignore transient status fetch errors
  } finally {
    vaultPwdStatusLoading.value = false
  }
}

function openVaultPasswordEntry() {
  vaultPwdForm.currentPassword = ''
  vaultPwdForm.newPassword = ''
  vaultPwdForm.confirmPassword = ''
  showVaultPwd.value = false
  if (vaultPwdStatus.value.locked) {
    vaultResetOpen.value = true
    return
  }
  vaultPwdOpen.value = true
}

async function handleSaveVaultPassword() {
  if (vaultPwdSaving.value) return
  if (vaultPwdStatus.value.configured && !vaultPwdForm.currentPassword) {
    toast.error('请输入当前私密空间密码')
    return
  }
  if (vaultPwdForm.newPassword.length < 4 || vaultPwdForm.newPassword.length > 32) {
    toast.error('私密空间密码长度须为 4–32 位')
    return
  }
  if (vaultPwdForm.newPassword !== vaultPwdForm.confirmPassword) {
    toast.error('两次输入的私密空间密码不一致')
    return
  }
  vaultPwdSaving.value = true
  try {
    if (vaultPwdStatus.value.configured) {
      vaultPwdStatus.value = await mobileDriveApi.changeVaultPassword(
        vaultPwdForm.currentPassword,
        vaultPwdForm.newPassword,
      )
      clearPrivateSpaceToken()
      void revokeVaultEnrollment().catch(() => {})
      toast.success('私密空间密码已修改')
    } else {
      vaultPwdStatus.value = await mobileDriveApi.setupVaultPassword(vaultPwdForm.newPassword)
      toast.success('私密空间密码已设置')
    }
    vaultPwdOpen.value = false
    vaultPwdForm.currentPassword = ''
    vaultPwdForm.newPassword = ''
    vaultPwdForm.confirmPassword = ''
  } catch (err) {
    toast.error(normalizeErrorMessage(err, '保存私密空间密码失败'))
    void loadVaultPasswordStatus()
  } finally {
    vaultPwdSaving.value = false
  }
}

function handleVaultResetDone() {
  clearPrivateSpaceToken()
  void loadVaultPasswordStatus()
}

onMounted(() => {
  void loadSessions()
  void loadVaultPasswordStatus()
  void checkBiometricAvailability().then((info) => {
    biometricInfo.value = info
  })
})

async function handleChangePassword() {
  if (pwdSaving.value) return
  if (!pwdForm.currentPassword) {
    toast.error('请输入当前密码')
    return
  }
  if (pwdForm.newPassword.length < 8 || pwdForm.newPassword.length > 32) {
    toast.error('新密码长度须为 8–32 位')
    return
  }
  if (pwdForm.newPassword !== pwdForm.confirmPassword) {
    toast.error('两次输入的新密码不一致')
    return
  }

  pwdSaving.value = true
  try {
    await accountApi.changePassword({
      currentPassword: pwdForm.currentPassword,
      newPassword: pwdForm.newPassword,
    })
    void revokeVaultEnrollment().catch(() => {})
    pwdForm.currentPassword = ''
    pwdForm.newPassword = ''
    pwdForm.confirmPassword = ''
    passwordOpen.value = false
    toast.success('密码修改成功，旧设备会话已失效')
    await loadSessions()
  } catch (err) {
    toast.error(normalizeErrorMessage(err, '修改密码失败'))
  } finally {
    pwdSaving.value = false
  }
}

async function handleRevoke(item: DeviceSessionItem) {
  try {
    await showConfirmDialog({
      title: '下线设备',
      message: `确定要将「${item.deviceName}」强制下线吗？`,
      confirmButtonText: '确认下线',
      confirmButtonColor: 'var(--destructive)',
    })
  } catch {
    return
  }

  revokingId.value = item.id
  try {
    await accountApi.revokeSession(item.id)
    toast.success('已下线该设备')
    await loadSessions()
  } catch (err) {
    toast.error(normalizeErrorMessage(err, '下线设备失败'))
  } finally {
    revokingId.value = ''
  }
}

function isMobileClient(clientType: string): boolean {
  return clientType === 'MOBILE_H5' || clientType === 'IOS' || clientType === 'ANDROID'
}

function clientBadge(clientType: string): string {
  switch (clientType) {
    case 'IOS': return 'iOS App'
    case 'ANDROID': return 'Android App'
    case 'MOBILE_H5': return '移动 Web'
    default: return '桌面 Web'
  }
}
</script>

<template>
  <MobileShell title="账户与安全" fallback-path="/me" padded>
    <div class="ios-settings-content space-y-6 pb-2">
      <!-- 应用安全锁与防偷窥保护（M038：仅原生 App 显示，H5 浏览器自动隐藏） -->
      <section v-if="mobileCapabilities.appSecurityShield" class="m-panel space-y-3.5">
        <div class="flex items-center gap-2">
          <Shield :size="16" class="text-primary" />
          <h2 class="text-sm font-semibold text-foreground">应用安全锁与防偷窥</h2>
        </div>

        <div class="flex items-center justify-between gap-3 py-1">
          <div class="min-w-0">
            <p class="text-sm font-medium text-foreground">后台隐私保护</p>
            <p class="text-xs text-muted-foreground">切换后台时使用原生不透明遮罩；旧版 Android 开启后也会限制截图。</p>
          </div>
          <IosSwitch
            :model-value="lockPrefs.backgroundBlurEnabled"
            size="20px"
            @update:model-value="v => updateLockPref('backgroundBlurEnabled', Boolean(v))"
          />
        </div>

        <div class="flex items-center justify-between gap-3 py-1 border-t border-border pt-3">
          <div class="min-w-0">
            <p class="text-sm font-medium text-foreground">应用启动锁</p>
            <p class="text-xs text-muted-foreground">冷启动或从后台切回时要求身份验证</p>
          </div>
          <IosSwitch
            :model-value="lockPrefs.appStartupLockEnabled"
            size="20px"
            @update:model-value="v => updateLockPref('appStartupLockEnabled', Boolean(v))"
          />
        </div>

        <!-- 仅在支持生物识别的设备上展示此开关 -->
        <div
          v-if="biometricInfo.available && supportsVaultBiometric()"
          class="flex items-center justify-between gap-3 py-1 border-t border-border pt-3"
        >
          <div class="min-w-0 flex items-start gap-2">
            <Fingerprint :size="16" class="text-primary shrink-0 mt-0.5" />
            <div>
              <p class="text-sm font-medium text-foreground">{{ biometricInfo.label }}解锁</p>
              <p class="text-xs text-muted-foreground">首次使用密码授权本机，之后面容验证可解锁私密空间及隐藏项</p>
            </div>
          </div>
          <IosSwitch
            :model-value="lockPrefs.biometricVaultEnabled"
            size="20px"
            @update:model-value="v => updateLockPref('biometricVaultEnabled', Boolean(v))"
          />
        </div>
      </section>

      <section class="m-panel space-y-3.5">
        <div class="flex items-center gap-2">
          <Clock :size="16" class="text-primary" />
          <h2 class="text-sm font-semibold text-foreground">私密空间锁定策略</h2>
        </div>

        <div class="flex items-center justify-between gap-3 py-1">
          <div class="min-w-0">
            <label for="settings-vault-idle-select" class="text-sm font-medium text-foreground">空闲自动锁定</label>
            <p class="text-xs text-muted-foreground">进入私密空间后，无操作超过设定时长将自动锁定</p>
          </div>
          <div class="relative inline-flex items-center shrink-0">
            <select
              id="settings-vault-idle-select"
              :value="lockPrefs.vaultIdleMinutes"
              class="appearance-none rounded-xl border border-border bg-background pl-3 pr-7 py-1.5 text-xs font-medium text-foreground focus:outline-none"
              @change="updateVaultIdleMinutes(Number(($event.target as HTMLSelectElement).value))"
            >
              <option v-for="opt in VAULT_IDLE_LOCK_OPTIONS" :key="opt.value" :value="opt.value">
                {{ opt.label }}
              </option>
            </select>
            <ChevronDown :size="14" class="pointer-events-none absolute right-2 text-muted-foreground" />
          </div>
        </div>

        <div class="flex items-center justify-between gap-3 py-1 border-t border-border pt-3">
          <button
            type="button"
            class="flex w-full items-center justify-between gap-3 text-left"
            @click="openVaultPasswordEntry"
          >
            <div class="min-w-0 flex items-start gap-2">
              <Lock :size="16" class="text-primary shrink-0 mt-0.5" />
              <div>
                <p class="text-sm font-medium text-foreground">私密空间密码</p>
                <p class="text-xs text-muted-foreground">
                  {{
                    vaultPwdStatusLoading
                      ? '正在读取状态…'
                      : vaultPwdStatus.locked
                        ? '尝试次数过多已限制，点击通过登录密码重置'
                        : vaultPwdStatus.configured
                          ? '已设置独立密码，可修改或通过登录密码重置'
                          : '尚未设置独立密码，点击立即设置'
                  }}
                </p>
              </div>
            </div>
            <ChevronRight :size="16" class="shrink-0 text-muted-foreground" />
          </button>
        </div>
      </section>

      <section class="space-y-3">
        <h2 class="m-section-title">账户管理</h2>
        <div class="m-record-group divide-y divide-border">
          <button type="button" class="m-record-row w-full flex items-center gap-3 text-left" @click="passwordOpen = true">
            <span class="m-record-icon bg-primary/8 text-primary"><KeyRound :size="20" /></span><span class="flex-1"><span class="block text-sm font-semibold">修改登录密码</span><span class="block text-xs text-muted-foreground mt-1">定期更新，保护账户安全</span></span><ChevronRight :size="16" class="text-muted-foreground" />
          </button>
          <button type="button" class="m-record-row w-full flex items-center gap-3 text-left" @click="devicesOpen = true">
            <span class="m-record-icon bg-primary/8 text-primary"><Monitor :size="20" /></span><span class="flex-1"><span class="block text-sm font-semibold">登录设备</span><span class="block text-xs text-muted-foreground mt-1">{{ sessionsLoading ? '正在读取…' : `当前 ${sessions.length} 台设备在线` }}</span></span><ChevronRight :size="16" class="text-muted-foreground" />
          </button>
        </div>
      </section>
      <p class="m-page-description">管理密码与登录设备，及时下线不再使用的会话。</p>
    </div>
    <BottomSheet
      v-model:open="vaultPwdOpen"
      :title="vaultPwdStatus.configured ? '修改私密空间密码' : '设置私密空间密码'"
      initial-focus="input"
      max-height="88dvh"
    >
      <form class="m-panel space-y-3.5" @submit.prevent="handleSaveVaultPassword">
        <div class="flex items-center justify-between gap-2">
          <p class="text-xs text-muted-foreground">
            {{ vaultPwdStatus.configured ? '独立于账号登录密码，修改后需重新验证私密空间。' : '为私密空间设置独立密码（4–32 位），与登录密码相互独立。' }}
          </p>
          <button
            type="button"
            class="inline-flex shrink-0 items-center gap-1 text-xs text-muted-foreground"
            @click="showVaultPwd = !showVaultPwd"
          >
            <EyeOff v-if="showVaultPwd" :size="14" />
            <Eye v-else :size="14" />
            <span>{{ showVaultPwd ? '隐藏' : '显示' }}</span>
          </button>
        </div>

        <input
          v-if="vaultPwdStatus.configured"
          v-model="vaultPwdForm.currentPassword"
          aria-label="当前私密空间密码"
          :type="showVaultPwd ? 'text' : 'password'"
          autocomplete="off"
          placeholder="当前私密空间密码"
          class="w-full h-12 rounded-2xl border border-input bg-muted/40 px-3 text-sm text-foreground outline-none"
        />
        <input
          v-model="vaultPwdForm.newPassword"
          aria-label="新私密空间密码"
          :type="showVaultPwd ? 'text' : 'password'"
          autocomplete="new-password"
          placeholder="新私密空间密码（4–32 位）"
          class="w-full h-12 rounded-2xl border border-input bg-muted/40 px-3 text-sm text-foreground outline-none"
        />
        <input
          v-model="vaultPwdForm.confirmPassword"
          aria-label="确认新私密空间密码"
          :type="showVaultPwd ? 'text' : 'password'"
          autocomplete="new-password"
          placeholder="确认新私密空间密码"
          class="w-full h-12 rounded-2xl border border-input bg-muted/40 px-3 text-sm text-foreground outline-none"
        />

        <IosButton
          type="primary"
          block
          round
          native-type="submit"
          :loading="vaultPwdSaving"
          loading-text="正在保存…"
          class="!h-10 !text-sm"
        >
          {{ vaultPwdStatus.configured ? '更新私密空间密码' : '保存私密空间密码' }}
        </IosButton>

        <div v-if="vaultPwdStatus.configured" class="flex justify-center pt-1">
          <button
            type="button"
            class="text-xs text-muted-foreground active:text-foreground"
            @click="vaultPwdOpen = false; vaultResetOpen = true"
          >
            忘记私密密码？使用登录密码重置
          </button>
        </div>
      </form>
    </BottomSheet>

    <VaultResetSheet v-model:open="vaultResetOpen" @reset-success="handleVaultResetDone" />

    <BottomSheet v-model:open="passwordOpen" title="修改登录密码" initial-focus="input" max-height="88dvh">
            <!-- 修改密码 -->
      <section class="m-panel space-y-3.5">
        <div class="flex items-center justify-between">
          <h2 class="text-sm font-semibold text-foreground">修改登录密码</h2>
          <button
            type="button"
            class="inline-flex items-center gap-1 text-xs text-muted-foreground"
            @click="showPwd = !showPwd"
          >
            <EyeOff v-if="showPwd" :size="14" />
            <Eye v-else :size="14" />
            <span>{{ showPwd ? '隐藏' : '显示' }}</span>
          </button>
        </div>

        <input
          v-model="pwdForm.currentPassword"
          aria-label="当前密码"
          :type="showPwd ? 'text' : 'password'"
          autocomplete="current-password"
          placeholder="当前密码"
          class="w-full h-12 rounded-2xl border border-input bg-muted/40 px-3 text-sm text-foreground outline-none"
        />
        <input
          v-model="pwdForm.newPassword"
          aria-label="新密码"
          :type="showPwd ? 'text' : 'password'"
          autocomplete="new-password"
          placeholder="新密码（8–32 位）"
          class="w-full h-12 rounded-2xl border border-input bg-muted/40 px-3 text-sm text-foreground outline-none"
        />
        <input
          v-model="pwdForm.confirmPassword"
          aria-label="确认新密码"
          :type="showPwd ? 'text' : 'password'"
          autocomplete="new-password"
          placeholder="确认新密码"
          class="w-full h-12 rounded-2xl border border-input bg-muted/40 px-3 text-sm text-foreground outline-none"
        />

        <IosButton
          type="primary"
          block
          round
          :loading="pwdSaving"
          loading-text="正在更新…"
          class="!h-10 !text-sm"
          @click="handleChangePassword"
        >
          更新密码
        </IosButton>
      </section>


    </BottomSheet>
    <BottomSheet v-model:open="devicesOpen" title="登录设备" height="76dvh">
            <!-- 活跃登录设备 -->
      <section class="space-y-2.5">
        <div class="flex items-center justify-between px-1">
          <h2 class="text-sm font-semibold text-foreground">活跃登录设备 ({{ sessions.length }})</h2>
          <button
            type="button"
            class="inline-flex items-center gap-1 text-xs text-primary"
            :disabled="sessionsLoading"
            @click="loadSessions"
          >
            <RefreshCw :size="13" :class="{ 'animate-spin': sessionsLoading }" />
            <span>刷新</span>
          </button>
        </div>

        <DirectoryLoading v-if="sessionsLoading && sessions.length === 0" label="正在加载设备" />
        <EmptyState v-else-if="sessions.length === 0" title="暂无活跃会话" />

        <div v-else class="space-y-2.5">
          <div
            v-for="item in sessions"
            :key="item.id"
            class="m-record flex items-center gap-3"
          >
            <CloudIllustration :kind="isMobileClient(item.clientType) ? 'phone' : 'device'" class="size-11" />
            <div class="flex-1 min-w-0">
              <div class="flex items-center gap-1.5 flex-wrap">
                <p class="text-sm font-medium text-foreground truncate">{{ item.deviceName }}</p>
                <span class="rounded bg-muted px-1.5 py-0.5 text-[12px] text-muted-foreground">
                  {{ clientBadge(item.clientType) }}
                </span>
                <span
                  v-if="item.current"
                  class="rounded bg-primary/15 px-1.5 py-0.5 text-[12px] font-medium text-primary"
                >
                  当前设备
                </span>
              </div>
              <p class="mt-1 text-xs text-muted-foreground">
                IP：{{ item.ipAddress || '未知' }}
              </p>
              <p class="text-xs text-muted-foreground">
                最近活跃：{{ formatDateTime(item.lastUsedAt || item.createdAt) }}
              </p>
            </div>
            <button
              v-if="!item.current"
              type="button"
              :disabled="revokingId === item.id"
              class="m-text-action text-destructive"
              @click="handleRevoke(item)"
            >
              <Trash2 :size="13" />
              <span>{{ revokingId === item.id ? '下线中' : '下线' }}</span>
            </button>
          </div>
        </div>
      </section>
    </BottomSheet>
  </MobileShell>
</template>
