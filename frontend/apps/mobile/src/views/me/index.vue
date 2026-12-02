<script setup lang="ts">
import LoadingSurface from '@/components/ios/LoadingSurface.vue'
import { computed, onActivated, onDeactivated, ref } from 'vue'
import { useRouter } from 'vue-router'
import IosCell from '@/components/ios/IosCell.vue'
import IosCellGroup from '@/components/ios/IosCellGroup.vue'
import { showConfirmDialog } from '@/lib/feedback'
import {
  Bell,
  ChevronRight,
  CloudUpload,
  DownloadCloud,
  FileScan,
  HardDrive,
  Image as ImageIcon,
  LockKeyhole,
  LogOut,
  Monitor,
  Palette,
  QrCode,
  Shield,
  Trash2,
  UploadCloud,
  Settings2,
  User,
} from '@lucide/vue'
import { toast } from '@/lib/feedback'
import { logout as endSession } from '@repo/session/session'
import { clearPrivateSpaceToken } from '@repo/session/request'
import { formatBytes } from '@repo/drive-core/format'
import { mapMobilePathToWeb, saveClientModePreference } from '@repo/drive-core/client-mode'
import { MobileShell, PullRefresh } from '@/components/common'
import { mobileCapabilities } from '@/native'
import { resolveServerAssetUrl } from '@/native/server-config'
import { mobileMediaCache } from '@/lib/media-cache'
import { mobileUi } from '@/stores/mobile-ui'
import { clearUserProfile, computeQuotaState, fetchUserProfile, userState } from '@/stores/user'

const router = useRouter()
defineOptions({ name: 'TabMe' })
const refreshing = ref(false)
const profilePressed = ref(false)
onDeactivated(() => { profilePressed.value = false })
const loggingOut = ref(false)
const shortcuts = computed(() => [
  { label: '相册', icon: ImageIcon, tone: 'violet', to: '/photos' },
  mobileCapabilities.photoAutoBackup ? { label: '照片备份', icon: CloudUpload, tone: 'mint', to: '/settings/photo-backup' } : { label: '文件', icon: HardDrive, tone: 'mint', to: '/files' },
  { label: '传输任务', icon: UploadCloud, tone: '', to: '/tasks' },
  { label: '消息', icon: Bell, tone: 'amber', to: '/messages' },
])
const avatarSrc = computed(() => resolveServerAssetUrl(userState.profile?.avatarUrl))

onActivated(() => {
  void fetchUserProfile(true)
})

async function onRefresh() {
  refreshing.value = true
  try {
    await fetchUserProfile(true)
  } finally {
    refreshing.value = false
  }
}

const quota = computed(() =>
  computeQuotaState(userState.profile?.usedBytes, userState.profile?.quotaBytes),
)


const initials = computed(() => {
  const name = userState.profile?.displayName?.trim() || 'U'
  return name.slice(0, 1).toUpperCase()
})

function switchToDesktop() {
  saveClientModePreference('desktop')
  window.location.assign(resolveServerAssetUrl(mapMobilePathToWeb('/m/home')))
}

async function handleLogout() {
  if (loggingOut.value) return
  try {
    await showConfirmDialog({
      title: '退出登录',
      message: '确定要退出当前账号吗？',
      confirmButtonText: '退出登录',
      confirmButtonColor: 'var(--destructive)',
    })
  } catch {
    return
  }

  loggingOut.value = true
  try {
    await endSession()
  } catch {
    // Even if server logout fails, local tokens are cleared
  } finally {
    clearPrivateSpaceToken()
    clearUserProfile()
    void mobileMediaCache.clearAll()
    loggingOut.value = false
    toast.success('已退出登录')
    await router.replace('/auth/login')
  }
}
</script>

<template>
  <MobileShell title="我的" :show-back="false">
    <template #right>
      <button type="button" class="m-icon-action m-icon-action-plain text-muted-foreground" aria-label="设置" @click="router.push('/settings')"><Settings2 :size="21" /></button>
      <button
        v-if="mobileCapabilities.isNative"
        type="button"
        class="inline-flex h-10 w-10 items-center justify-center rounded-full text-foreground"
        aria-label="扫一扫登录 PC"
        @click="router.push('/qr-confirm')"
      >
        <QrCode :size="23" />
      </button>
    </template>
    <PullRefresh v-model="refreshing" @refresh="onRefresh">
      <div class="flex flex-col gap-4 px-4 py-4 pb-10">
        <LoadingSurface :loading="userState.loading && !userState.profile">
        <!-- 用户资料卡片 -->
        <button
          type="button"
          class="me-profile-button w-full flex items-center gap-3.5 m-panel text-left"
          :class="{ 'me-profile-pressed': profilePressed }"
          @pointerdown="profilePressed = true"
          @pointerup="profilePressed = false"
          @pointercancel="profilePressed = false"
          @pointerleave="profilePressed = false"
          @click="profilePressed = false; router.push('/settings/profile')"
        >
          <div class="m-profile-avatar h-14 w-14 flex items-center justify-center text-lg font-semibold overflow-hidden shrink-0">
            <img
              v-if="userState.profile?.avatarUrl"
              :src="avatarSrc"
              :alt="userState.profile.displayName"
              class="h-full w-full object-cover"
            />
            <span v-else>{{ initials }}</span>
          </div>
          <div class="flex-1 min-w-0">
            <div class="flex items-center gap-2">
              <p class="text-base font-semibold truncate text-foreground">
                {{ userState.profile?.displayName || (userState.loading ? '加载中…' : '个人用户') }}
              </p>
              <span
                v-if="userState.profile?.admin"
                class="rounded-full bg-primary/15 px-2 py-0.5 text-[12px] font-medium text-primary shrink-0"
              >
                管理员
              </span>
            </div>
            <p class="mt-0.5 text-xs text-muted-foreground">点击编辑昵称与头像</p>
          </div>
          <ChevronRight :size="18" class="text-muted-foreground shrink-0" />
        </button>

        <section class="m-panel m-quota-card flex items-center justify-between gap-4 mt-4">
          <div class="min-w-0">
            <p class="text-xs text-muted-foreground">我的云端容量</p>
            <p class="m-quota-value">{{ userState.profile ? formatBytes(userState.profile.usedBytes) : '—' }}</p>
            <p class="text-xs text-muted-foreground mt-1">总容量 {{ userState.profile ? formatBytes(userState.profile.quotaBytes) : '正在读取…' }}</p>
            <p v-if="quota.level === 'danger'" class="text-xs text-destructive mt-2">空间即将耗尽，请及时清理</p>
            <p v-else-if="quota.level === 'warning'" class="text-xs text-amber-600 dark:text-amber-400 mt-2">空间使用率较高</p>
          </div>
          <div class="m-quota-ring" :style="{'--quota-percent': quota.percent}" :aria-label="`已使用 ${quota.percent}%`"><span>{{ quota.percent }}%</span></div>
        </section>

        </LoadingSurface>
        <nav class="m-shortcuts my-2" aria-label="常用功能">
          <button v-for="item in shortcuts" :key="item.to" type="button" class="m-shortcut relative" @click="router.push(item.to)">
            <span class="m-shortcut-icon" :class="item.tone"><component :is="item.icon" /></span><span>{{ item.label }}</span>
            <span v-if="item.to === '/messages' && mobileUi.unreadMessageCount" class="absolute top-0 right-2 rounded-full bg-destructive text-white px-1 text-[10px]">{{ Math.min(mobileUi.unreadMessageCount,99) }}</span>
          </button>
        </nav>
        <h2 class="m-section-title mt-2">文件与工具</h2>
        <IosCellGroup inset class="me-menu-group !mx-0 border border-border overflow-hidden !rounded-2xl">
          <IosCell title="私密空间" is-link to="/private">
            <template #icon>
              <LockKeyhole :size="22" class="text-indigo-600 dark:text-indigo-400" />
            </template>
          </IosCell>
          <IosCell v-if="mobileCapabilities.offlineCache" title="离线文件" label="无网也能阅读" is-link to="/offline"><template #icon><DownloadCloud :size="20" class="text-teal-600 dark:text-teal-400" /></template></IosCell>
          <IosCell v-if="mobileCapabilities.documentScanner" title="文档扫描" label="拍照、裁切并保存为 PDF" is-link to="/tools/doc-scan"><template #icon><FileScan :size="20" class="text-orange-600 dark:text-orange-400" /></template></IosCell>
          <IosCell title="回收站" is-link to="/trash">
            <template #icon>
              <Trash2 :size="22" class="text-slate-500 dark:text-slate-400" />
            </template>
          </IosCell>
        </IosCellGroup>

        <h2 class="m-section-title mt-2">偏好与安全</h2>
        <IosCellGroup inset class="me-menu-group !mx-0 border border-border overflow-hidden !rounded-2xl">
          <IosCell title="个人资料" is-link to="/settings/profile">
            <template #icon>
              <User :size="22" class="text-blue-600 dark:text-blue-400" />
            </template>
          </IosCell>
          <IosCell title="账户与安全" is-link to="/settings/security">
            <template #icon>
              <Shield :size="22" class="text-emerald-600 dark:text-emerald-400" />
            </template>
          </IosCell>
          <IosCell title="主题与外观" is-link to="/settings/appearance">
            <template #icon>
              <Palette :size="22" class="text-fuchsia-600 dark:text-fuchsia-400" />
            </template>
          </IosCell>
          <IosCell title="更多设置" label="文件偏好、网络、缓存与系统" is-link to="/settings"><template #icon><Settings2 :size="20" class="text-primary" /></template></IosCell>
        </IosCellGroup>

        <!-- 切换与退出 -->
        <IosCellGroup inset class="me-menu-group !mx-0 border border-border overflow-hidden !rounded-2xl">
          <IosCell title="切换到桌面版" is-link @click="switchToDesktop">
            <template #icon>
              <Monitor :size="22" class="text-slate-600 dark:text-slate-400" />
            </template>
          </IosCell>
          <IosCell title="退出登录" clickable @click="handleLogout">
            <template #icon>
              <LogOut :size="22" class="text-destructive" />
            </template>
            <template #title>
              <span class="text-destructive font-medium">{{ loggingOut ? '正在退出…' : '退出登录' }}</span>
            </template>
          </IosCell>
        </IosCellGroup>
      </div>
    </PullRefresh>
  </MobileShell>
</template>
