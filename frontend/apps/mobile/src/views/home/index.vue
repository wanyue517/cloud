<script setup lang="ts">
import { kPage } from 'konsta/vue'
import { computed, onActivated, onBeforeUnmount, ref } from 'vue'
import { useRouter } from 'vue-router'
import {
  Bell,
  Clock,
  Pin,
  Search,
  Star,
  UploadCloud,
  X,
  Image as ImageIcon,
  CloudUpload,
  DownloadCloud,
  LockKeyhole,
  ShieldCheck,
  ChevronRight,
  FolderOpen,
} from '@lucide/vue'
import { toast } from '@/lib/feedback'
import NodeThumb from '@/components/drive/NodeThumb.vue'
import { formatBytes, formatRelativeTime } from '@repo/drive-core/format'
import { normalizeErrorMessage } from '@repo/drive-core/errors'
import {
  mobileDriveApi,
  type DriveNode,
  type QuickAccessItem,
  type RecentAccessItem,
} from '@/api/drive'
import { DirectoryLoading, EmptyState, PullRefresh } from '@/components/common'
import { mobileUi } from '@/stores/mobile-ui'
import { fetchSpaces } from '@/stores/spaces'
import { HOME_FAVORITE_LIMIT } from '@/lib/favorites'
import { computeQuotaState, fetchUserProfile, userState } from '@/stores/user'
import { loadSiteConfig, siteConfig } from '@/composables/useSiteConfig'
import { mobileCapabilities, resolveServerAssetUrl } from '@/native'
import moonlightCloud from '@/assets/illustrations/moonlight-cloud.webp'

const router = useRouter()
defineOptions({ name: 'TabHome' })

const loading = ref(true)
const refreshing = ref(false)
const quickItems = ref<QuickAccessItem[]>([])
const favoriteItems = ref<DriveNode[]>([])
const recentItems = ref<RecentAccessItem[]>([])
const quota = computed(() => computeQuotaState(userState.profile?.usedBytes, userState.profile?.quotaBytes))
const avatarSrc = computed(() => resolveServerAssetUrl(userState.profile?.avatarUrl))
const greeting = computed(() => {
  const hour = new Date().getHours()
  return hour < 6 ? '夜深了' : hour < 12 ? '早安' : hour < 18 ? '午后好' : '晚上好'
})
const shortcuts = computed(() => [
  { label: '云端相册', icon: ImageIcon, tone: 'violet', to: '/photos' },
  mobileCapabilities.photoAutoBackup ? { label: '照片备份', icon: CloudUpload, tone: 'mint', to: '/settings/photo-backup' } : { label: '文件管理', icon: FolderOpen, tone: 'mint', to: '/files' },
  mobileCapabilities.offlineCache ? { label: '离线文件', icon: DownloadCloud, tone: '', to: '/offline' } : { label: '传输任务', icon: UploadCloud, tone: '', to: '/tasks' },
  { label: '私密空间', icon: LockKeyhole, tone: 'amber', to: '/private' },
])

const favoriteTotal = ref<number | null>(null)
const favoriteError = ref('')
const favoriteLoading = ref(false)
const favoritePending = ref(new Set<string>())
let favoriteSeq = 0
let pinSeq = 0
const pinPending = ref(new Set<string>())
const quickError = ref('')
const recentError = ref('')
async function loadPins() {
  if (pinPending.value.size) return
  const seq = ++pinSeq
  try {
    const items = await mobileDriveApi.listQuickAccess()
    if (alive && seq === pinSeq) { quickItems.value = items; quickError.value = '' }
  } catch (err) {
    if (alive && seq === pinSeq) { quickItems.value = []; quickError.value = normalizeErrorMessage(err,'加载快捷访问失败') }
  }
}
let loadSeq = 0
let alive = true
onBeforeUnmount(() => { alive = false; loadSeq++; favoriteSeq++ })

async function loadFavorites() {
  if (!alive || favoritePending.value.size) return
  const seq = ++favoriteSeq
  favoriteLoading.value = true
  favoriteError.value = ''
  try {
    const result = await mobileDriveApi.allFavorites({ page: 1, pageSize: HOME_FAVORITE_LIMIT, sort: 'updated' })
    if (seq !== favoriteSeq || !alive) return
    favoriteItems.value = result.items
    favoriteTotal.value = result.total
  } catch (err) {
    if (seq !== favoriteSeq || !alive) return
    // An incomplete result must not be presented as the user's actual collection.
    favoriteItems.value = []
    favoriteTotal.value = null
    favoriteError.value = normalizeErrorMessage(err, '加载收藏失败')
  } finally {
    if (seq === favoriteSeq) favoriteLoading.value = false
  }
}

async function loadHomeData(forceSpaces = false) {
  const seq = ++loadSeq
  try {
    await Promise.all([
      fetchSpaces(forceSpaces), fetchUserProfile(forceSpaces), loadSiteConfig(), loadPins(), loadFavorites(),
      mobileDriveApi.listRecent().then(items => {
        if (alive && seq === loadSeq) { recentItems.value = items; recentError.value = '' }
      }).catch(err => {
        if (alive && seq === loadSeq) { recentItems.value = []; recentError.value = normalizeErrorMessage(err,'加载最近使用失败') }
      }),
    ])
  } finally {
    if (seq === loadSeq) {
      loading.value = false
      refreshing.value = false
    }
  }
}

onActivated(() => {
  void loadHomeData(true)
})

async function onRefresh() {
  refreshing.value = true
  await loadHomeData(true)
}

function openNode(spaceId: string, nodeId: string, nodeType: string, parentId = '0') {
  if (nodeType === 'FOLDER') {
    void router.push(`/files/${spaceId}/folders/${nodeId}`)
  } else {
    const base = parentId && parentId !== '0' ? `/files/${spaceId}/folders/${parentId}` : `/files/${spaceId}`
    void router.push({ path: base, query: { preview: nodeId } })
  }
}

async function unpinItem(item: QuickAccessItem) {
  if (pinPending.value.has(item.id)) return
  pinPending.value.add(item.id)
  pinSeq++
  try {
    await mobileDriveApi.setPin(item.spaceId, item.nodeId, false)
    quickItems.value = quickItems.value.filter(i => i.id !== item.id)
    toast.success('已取消快捷访问')
  } catch (err) {
    toast.error(normalizeErrorMessage(err, '操作失败'))
  } finally {
    pinPending.value.delete(item.id)
    if (!pinPending.value.size && alive) await loadPins()
  }
}

async function unfavoriteItem(node: DriveNode) {
  if (favoritePending.value.has(node.id)) return
  favoritePending.value.add(node.id)
  // A read started before this write must never restore the old list.
  favoriteSeq++
  try {
    await mobileDriveApi.setFavorite(node.spaceId, node.id, false)
    if (!alive) return
    favoriteItems.value = favoriteItems.value.filter(i => i.id !== node.id)
    if (favoriteTotal.value !== null) favoriteTotal.value = Math.max(0, favoriteTotal.value - 1)
    toast.success('已取消收藏')
  } catch (err) {
    if (alive) toast.error(normalizeErrorMessage(err, '操作失败'))
  } finally {
    favoritePending.value.delete(node.id)
    if (alive && !favoritePending.value.size) await loadFavorites()
  }
}
</script>

<template>
  <k-page class="ios-page flex-1 min-h-0 flex flex-col bg-background text-foreground">
    <header class="home-search-header sticky top-0 z-20 safe-top">
      <div class="m-home-brandbar">
        <div class="flex items-center gap-2 min-w-0">
          <img :src="siteConfig.siteLogoUrl" alt="" class="size-8 object-contain" />
          <span class="text-sm font-semibold truncate">{{ siteConfig.siteName }}</span>
        </div>
        <div class="flex items-center">
          <button type="button" class="m-icon-action m-icon-action-plain relative text-muted-foreground" aria-label="传输任务" @click="router.push('/tasks')">
            <UploadCloud :size="21" />
            <span v-if="mobileUi.activeUploadCount" class="m-status-dot" />
          </button>
          <button type="button" class="m-icon-action m-icon-action-plain relative text-muted-foreground" aria-label="消息中心" @click="router.push('/messages')">
            <Bell :size="21" />
            <span v-if="mobileUi.unreadMessageCount" class="m-status-dot" />
          </button>
        </div>
      </div>
    </header>

    <PullRefresh v-model="refreshing" @refresh="onRefresh">
      <DirectoryLoading v-if="loading" label="正在加载文件" />

      <div v-else class="home-content space-y-6 m-page pt-3 pb-8">
        <section class="m-home-welcome">
          <div class="flex items-center justify-between gap-4 mb-5">
            <div class="min-w-0">
              <p class="m-eyebrow">你的私人云端</p>
              <h1 class="m-page-heading !mb-0">{{ greeting }}，{{ userState.profile?.displayName || '欢迎回来' }}</h1>
            </div>
            <button type="button" class="m-profile-avatar size-12 shrink-0 overflow-hidden flex items-center justify-center text-lg font-semibold" aria-label="个人资料" @click="router.push('/settings/profile')">
              <img v-if="userState.profile?.avatarUrl" :src="avatarSrc" alt="" class="size-full object-cover" />
              <span v-else>{{ (userState.profile?.displayName || '挽').slice(0,1) }}</span>
            </button>
          </div>
          <button type="button" class="m-home-search" @click="router.push('/search')">
            <Search :size="18" /><span>搜索文件、照片和文档</span>
          </button>
          <div class="m-home-hero m-panel mt-5">
            <div class="m-home-hero-copy">
              <h2>每一份珍贵，<br />都安心收好。</h2>
              <p>照片、灵感与日常，在自己的云端井然有序。</p>
              <span class="inline-flex items-center gap-1 text-primary"><ShieldCheck :size="13" /> 私有存储 · 安全同步</span>
            </div>
            <img :src="moonlightCloud" alt="" class="m-home-hero-art" width="140" height="140" />
            <div class="m-home-quota">
              <div class="flex justify-between gap-2 mb-2"><span>云端空间</span><span v-if="userState.profile">{{ formatBytes(userState.profile.usedBytes) }} / {{ formatBytes(userState.profile.quotaBytes) }}</span><span v-else>{{ userState.error ? '暂时无法获取' : '正在读取…' }}</span></div>
              <div class="m-progress"><div class="h-full rounded-full" :class="quota.level === 'danger' ? 'bg-destructive' : 'bg-primary'" :style="{width: `${quota.percent}%`}" /></div>
            </div>
          </div>
        </section>
        <nav class="m-shortcuts" aria-label="常用功能">
          <button v-for="item in shortcuts" :key="item.to" type="button" class="m-shortcut" @click="router.push(item.to)">
            <span class="m-shortcut-icon" :class="item.tone"><component :is="item.icon" /></span><span>{{ item.label }}</span>
          </button>
        </nav>
        <!-- 最近使用 -->
        <section class="space-y-2.5">
          <div class="flex items-center justify-between">
            <h2 class="text-lg font-semibold flex items-center gap-1.5 text-foreground">
              <Clock :size="15" class="text-primary" />
              <span>继续浏览</span>
            </h2>
            <button type="button" class="m-text-action text-primary" @click="router.push('/files')">查看全部 <ChevronRight :size="14" /></button>
          </div>

          <p v-if="recentError" class="text-xs text-muted-foreground">{{ recentError }} <button class="text-primary" @click="loadHomeData(true)">重试</button></p>
          <div v-else-if="recentItems.length > 0" class="m-record-group divide-y divide-border">
            <button
              v-for="item in recentItems"
              :key="item.id"
              type="button"
              class="w-full m-record-row flex items-center gap-3 text-left active:bg-accent/50"
              @click="openNode(item.spaceId, item.id, item.nodeType, item.parentId)"
            >
              <NodeThumb :node="item" variant="list" />
              <div class="flex-1 min-w-0">
                <p class="text-[15px] leading-[22px] font-medium truncate text-foreground">{{ item.name }}</p>
                <p class="text-xs text-muted-foreground mt-0.5 truncate">
                  {{ item.spaceName }} · {{ formatBytes(item.size) }} · {{ formatRelativeTime(item.accessedAt) }}
                </p>
              </div>
            </button>
          </div>

          <EmptyState
            v-else
            title="暂无最近访问记录"
            description="浏览或预览过的文件会自动出现在这里"
            action-text="前往文件"
            @action="router.push('/files')"
          />
        </section>
        <!-- 快捷访问 -->
        <section class="space-y-2.5">
          <div class="flex items-center justify-between">
            <h2 class="text-lg font-semibold flex items-center gap-1.5 text-foreground">
              <Pin :size="15" class="text-primary" />
              <span>快捷访问</span>
            </h2>
            <span class="text-xs text-muted-foreground">{{ quickItems.length }} 项</span>
          </div>

          <p v-if="quickError" class="text-xs text-muted-foreground">{{ quickError }} <button class="text-primary" @click="loadPins">重试</button></p>
          <div v-else-if="quickItems.length > 0" class="flex gap-2.5 overflow-x-auto pb-1 -mx-4 px-4">
            <div
              v-for="item in quickItems"
              :key="item.id"
              class="relative w-40 shrink-0 rounded-[22px] border border-transparent bg-card p-4 flex flex-col gap-1.5"
            >
              <button
                type="button"
                class="absolute top-2 right-2 p-1 rounded-full text-muted-foreground active:bg-accent"
                aria-label="取消固定"
                :disabled="pinPending.has(item.id)"
                @click.stop="unpinItem(item)"
              >
                <X :size="13" />
              </button>
              <button
                type="button"
                class="text-left space-y-1.5"
                @click="openNode(item.spaceId, item.nodeId, item.nodeType, item.parentId)"
              >
                <NodeThumb
                  :node="{ id: item.nodeId, spaceId: item.spaceId, name: item.name, nodeType: item.nodeType, currentVersionId: item.currentVersionId, revision: item.revision, mimeType: item.mimeType }"
                  variant="list"
                />
                <p class="text-[15px] leading-[22px] font-medium text-foreground truncate">{{ item.name }}</p>
                <p class="text-xs text-muted-foreground truncate">{{ item.spaceName }}</p>
              </button>
            </div>
          </div>

          <div
            v-else
            class="rounded-xl border border-dashed border-border bg-card/50 px-4 py-4 text-xs text-muted-foreground text-center"
          >
            在文件菜单中选择「固定到快捷访问」，常用目录和文档会出现在这里
          </div>
        </section>

        <!-- 我的收藏 -->
        <section class="space-y-2.5">
          <div class="flex items-center justify-between">
            <h2 class="text-lg font-semibold flex items-center gap-1.5 text-foreground">
              <Star :size="15" class="text-amber-500" />
              <span>我的收藏</span>
            </h2>
            <span class="text-xs text-muted-foreground">{{ favoriteTotal === null ? (favoriteLoading ? '加载中' : '未获取') : favoriteTotal > favoriteItems.length ? `显示 ${favoriteItems.length} / ${favoriteTotal} 项` : `${favoriteTotal} 项` }}</span>
          </div>

          <div v-if="favoriteError" class="rounded-xl border border-dashed border-border px-4 py-4 text-xs text-muted-foreground text-center">
            <p>{{ favoriteError }}</p>
            <button type="button" class="mt-2 text-primary" @click="loadHomeData(true)">重新加载</button>
          </div>
          <div v-else-if="favoriteLoading && !favoriteItems.length" class="py-4 text-xs text-muted-foreground text-center">正在加载收藏…</div>
          <div v-else-if="favoriteItems.length > 0" class="m-record-group divide-y divide-border">
            <div
              v-for="node in favoriteItems"
              :key="node.id"
              class="m-record-row flex items-center gap-3"
            >
              <button
                type="button"
                class="flex flex-1 items-center gap-3 min-w-0 text-left"
                @click="openNode(node.spaceId, node.id, node.nodeType, node.parentId)"
              >
                <NodeThumb :node="node" variant="list" />
                <div class="flex-1 min-w-0">
                  <p class="text-[15px] leading-[22px] font-medium truncate text-foreground">{{ node.name }}</p>
                  <p class="text-xs text-muted-foreground mt-0.5">
                    {{ node.nodeType === 'FOLDER' ? '文件夹' : formatBytes(node.size) }} · {{ formatRelativeTime(node.updatedAt) }}
                  </p>
                </div>
              </button>
              <button
                type="button"
                class="m-icon-action text-amber-500"
                aria-label="取消收藏"
                :disabled="favoritePending.has(node.id)"
                @click="unfavoriteItem(node)"
              >
                <Star :size="16" class="fill-current" />
              </button>
            </div>
          </div>

          <div
            v-else
            class="rounded-xl border border-dashed border-border bg-card/50 px-4 py-4 text-xs text-muted-foreground text-center"
          >
            暂无收藏内容，可在文件列表中收藏重要文件
          </div>
        </section>


      </div>
    </PullRefresh>
  </k-page>
</template>
