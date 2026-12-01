<script setup lang="ts">
import LoadingSurface from '@/components/ios/LoadingSurface.vue'
import { computed, onActivated, onDeactivated, ref } from 'vue'
import { useRouter } from 'vue-router'
import IosCell from '@/components/ios/IosCell.vue'
import IosCellGroup from '@/components/ios/IosCellGroup.vue'
import { showConfirmDialog } from '@/lib/feedback'
import {
  Activity,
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
  SlidersHorizontal,
  Trash2,
  UploadCloud,
  User,
  Wifi,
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
const localCacheBytes = ref(0)
onDeactivated(() => { profilePressed.value = false })
const loggingOut = ref(false)
const avatarSrc = computed(() => resolveServerAssetUrl(userState.profile?.avatarUrl))

async function refreshCacheBytes() {
  const s = await mobileMediaCache.getStats()
  localCacheBytes.value = s.totalBytes
}

void refreshCacheBytes()

onActivated(() => {
  void fetchUserProfile(true)
  void refreshCacheBytes()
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

const quotaBarClass = computed(() => {
  if (quota.value.level === 'danger') return 'bg-destructive'
  if (quota.value.level === 'warning') return 'bg-amber-500'
  return 'bg-primary'
})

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
          <div class="h-14 w-14 rounded-full bg-primary/15 text-primary flex items-center justify-center text-lg font-semibold overflow-hidden shrink-0">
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

        <!-- 存储空间概览 -->
        <section class="m-panel">
          <div class="flex items-center justify-between text-xs">
            <span class="font-medium text-foreground">存储空间</span>
            <span class="text-muted-foreground">
              {{ formatBytes(userState.profile?.usedBytes) }} / {{ formatBytes(userState.profile?.quotaBytes) }}
            </span>
          </div>
          <div class="mt-2.5 h-2 w-full overflow-hidden rounded-full bg-muted">
            <div
              class="h-full rounded-full transition-[width] duration-300"
              :class="quotaBarClass"
              :style="{ width: `${quota.percent}%` }"
            />
          </div>
          <div class="mt-1.5 flex items-center justify-between text-xs text-muted-foreground">
            <span>已使用 {{ quota.percent }}%</span>
            <span v-if="quota.level === 'danger'" class="text-destructive font-medium">空间即将耗尽，请及时清理</span>
            <span v-else-if="quota.level === 'warning'" class="text-amber-600 dark:text-amber-400 font-medium">空间使用率较高</span>
          </div>
        </section>

        </LoadingSurface>
        <!-- 常用功能 -->
        <IosCellGroup inset class="me-menu-group !mx-0 border border-border overflow-hidden !rounded-2xl">
          <IosCell title="云端相册" label="按拍摄时间浏览照片与视频" is-link to="/photos">
            <template #icon>
              <ImageIcon :size="22" class="text-violet-600 dark:text-violet-400" />
            </template>
          </IosCell>
          <IosCell
            v-if="mobileCapabilities.photoAutoBackup"
            title="相册自动增量备份"
            label="Wi-Fi / 充电自动备份并秒传去重"
            is-link
            to="/settings/photo-backup"
          >
            <template #icon>
              <CloudUpload :size="22" class="text-sky-600 dark:text-sky-400" />
            </template>
          </IosCell>
          <IosCell
            v-if="mobileCapabilities.offlineCache"
            title="离线文件"
            label="无网飞行模式下直接阅读已缓存文件"
            is-link
            to="/offline"
          >
            <template #icon>
              <DownloadCloud :size="22" class="text-teal-600 dark:text-teal-400" />
            </template>
          </IosCell>
          <IosCell
            v-if="mobileCapabilities.documentScanner"
            title="文档扫描转 PDF"
            label="多页拍照增强并合成 PDF 上传"
            is-link
            to="/tools/doc-scan"
          >
            <template #icon>
              <FileScan :size="22" class="text-orange-600 dark:text-orange-400" />
            </template>
          </IosCell>
          <IosCell
            title="传输任务中心"
            :value="mobileUi.activeUploadCount > 0 ? `${mobileUi.activeUploadCount} 项进行中` : ''"
            is-link
            to="/tasks"
          >
            <template #icon>
              <UploadCloud :size="22" class="text-blue-600 dark:text-blue-400" />
            </template>
          </IosCell>
          <IosCell
            title="消息中心"
            :value="mobileUi.unreadMessageCount > 0 ? `${mobileUi.unreadMessageCount} 条未读` : ''"
            is-link
            to="/messages"
          >
            <template #icon>
              <Bell :size="22" class="text-amber-600 dark:text-amber-400" />
            </template>
          </IosCell>
          <IosCell title="私密空间" is-link to="/private">
            <template #icon>
              <LockKeyhole :size="22" class="text-indigo-600 dark:text-indigo-400" />
            </template>
          </IosCell>
          <IosCell title="回收站" is-link to="/trash">
            <template #icon>
              <Trash2 :size="22" class="text-slate-500 dark:text-slate-400" />
            </template>
          </IosCell>
        </IosCellGroup>

        <!-- 设置分组 -->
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
          <IosCell title="文件与版本偏好" is-link to="/settings/files">
            <template #icon>
              <SlidersHorizontal :size="22" class="text-slate-600 dark:text-slate-400" />
            </template>
          </IosCell>
          <IosCell title="网络与流量保护" is-link to="/settings/network">
            <template #icon>
              <Wifi :size="22" class="text-cyan-600 dark:text-cyan-400" />
            </template>
          </IosCell>
          <IosCell
            title="存储与缓存"
            :value="localCacheBytes > 0 ? formatBytes(localCacheBytes) : '0 B'"
            is-link
            to="/settings/cache"
          >
            <template #icon>
              <HardDrive :size="22" class="text-sky-600 dark:text-sky-400" />
            </template>
          </IosCell>
          <IosCell v-if="userState.profile?.admin" title="系统管理概览" is-link to="/admin-overview">
            <template #icon>
              <Activity :size="22" class="text-rose-600 dark:text-rose-400" />
            </template>
          </IosCell>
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
