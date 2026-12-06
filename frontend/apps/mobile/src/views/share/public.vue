<script setup lang="ts">
import { DEFAULT_LOGO_URL } from '@repo/ui/lib/brand'
import LivePhotoOverlay from '@repo/ui/LivePhotoOverlay.vue'
import { saveNativeLivePhotoFromParts, supportsNativeLivePhoto } from '@/native/live-photo'
import { openNativeVideoPlayer, supportsNativeVideoPlayer } from '@/native/video-player'
import { kPage } from 'konsta/vue'
import { computed, onBeforeUnmount, onMounted, ref } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import IosButton from '@/components/ios/IosButton.vue'
import { showToast } from '@/lib/feedback'
import {
  ChevronRight,
  CloudDownload,
  Download,
  LayoutGrid,
  List,
  FolderPlus,
  Lock,
  Play,
} from '@lucide/vue'
import { normalizeErrorMessage } from '@repo/drive-core/errors'
import { formatBytes, formatDateTime, formatRelativeTime } from '@repo/drive-core/format'
import { resolvePreviewKind } from '@repo/drive-core/preview-registry'
import { getAccessToken } from '@repo/session/auth'
import { mobileShareApi, type PublicNode, type PublicShareMeta } from '@/api/share'
import { triggerBlobDownload, loadFileViewMode, type FileViewMode } from '@/lib/file-actions'
import DirectoryLoading from '@/components/common/DirectoryLoading.vue'
import NodeThumb from '@/components/drive/NodeThumb.vue'
import { fetchSpaces } from '@/stores/spaces'
import { BottomSheet, EmptyState, ErrorState } from '@/components/common'
import FolderPickerSheet from '@/components/drive/FolderPickerSheet.vue'

const route = useRoute()
const router = useRouter()

const token = computed(() => String(route.params.token || ''))
const pwdStorageKey = computed(() => `cloudlane.mobile.sharepwd.${token.value}`)

const meta = ref<PublicShareMeta | null>(null)
const loading = ref(true)
const error = ref('')
const password = ref('')
const unlockedPassword = ref('')
const verifying = ref(false)
const verifyError = ref('')

// Folder browsing state
const folderNodes = ref<PublicNode[]>([])
const viewMode = ref<FileViewMode>(loadFileViewMode())
try {
  const saved = localStorage.getItem('cloudlane.mobile.share.view')
  if (saved === 'list' || saved === 'grid') viewMode.value = saved
} catch { /* storage unavailable */ }
function toggleViewMode() {
  viewMode.value = viewMode.value === 'list' ? 'grid' : 'list'
  try { localStorage.setItem('cloudlane.mobile.share.view', viewMode.value) } catch { /* storage unavailable */ }
}
function loadThumb(id: string, width: number) {
  return mobileShareApi.publicShareThumbnail(token.value, id, unlockedPassword.value || undefined, width)
}
function thumbNode(node: Pick<PublicNode, 'id' | 'name' | 'nodeType' | 'mimeType'>) {
  return { ...node, spaceId: '', nodeType: node.nodeType === 'FOLDER' ? 'FOLDER' as const : 'FILE' as const }
}
const folderLoading = ref(false)
const folderLoadingMore = ref(false)
const folderPage = ref(1)
const folderTotal = ref(0)
const FOLDER_PAGE_SIZE = 60
const folderHasMore = computed(() => folderNodes.value.length < folderTotal.value)
const breadcrumbs = ref<{ id: string; name: string }[]>([])

// Inline preview state
const previewOpen = ref(false)
const previewItem = ref<{ id?: string; name: string; size: number; mimeType: string } | null>(null)
const previewLoading = ref(false)
const previewError = ref('')
const previewBlobUrl = ref<string | null>(null)
const previewMediaUrl = ref('')
const nativeVideoAvailable = supportsNativeVideoPlayer()
const launchingNativeVideo = ref(false)
let previewRequest = 0
const previewText = ref<string | null>(null)
const previewKind = computed(() =>
  previewItem.value ? resolvePreviewKind(previewItem.value.name, previewItem.value.mimeType) : 'unsupported',
)

// Save-to-drive state
const pickerOpen = ref(false)
const saving = ref(false)
const saveTargetNodeId = ref<string | undefined>(undefined)

function revokePreviewUrl() {
  previewRequest++
  previewMediaUrl.value = ''
  if (previewBlobUrl.value) {
    URL.revokeObjectURL(previewBlobUrl.value)
    previewBlobUrl.value = null
  }
  previewText.value = null
}

function readStoredPassword(): string {
  try {
    return sessionStorage.getItem(pwdStorageKey.value) || ''
  } catch {
    return ''
  }
}

function storePassword(pwd: string) {
  try {
    if (pwd) sessionStorage.setItem(pwdStorageKey.value, pwd)
  } catch {
    // ignore storage errors
  }
}

async function loadFolder(parentId?: string, append = false) {
  const nextPage = append ? folderPage.value + 1 : 1
  if (append) {
    if (folderLoadingMore.value || !folderHasMore.value) return
    folderLoadingMore.value = true
  } else {
    folderLoading.value = true
  }
  try {
    const res = await mobileShareApi.publicShareNodes(
      token.value,
      unlockedPassword.value || undefined,
      parentId,
      nextPage,
      FOLDER_PAGE_SIZE,
    )
    folderNodes.value = append ? [...folderNodes.value, ...res.items] : res.items
    folderTotal.value = typeof res.total === 'number' ? res.total : folderNodes.value.length
    folderPage.value = typeof res.page === 'number' ? res.page : nextPage
  } catch (err) {
    showToast(normalizeErrorMessage(err, '加载分享目录失败'))
  } finally {
    folderLoading.value = false
    folderLoadingMore.value = false
  }
}

function loadMoreFolderNodes() {
  const currentParent = breadcrumbs.value[breadcrumbs.value.length - 1]?.id
  void loadFolder(currentParent, true)
}

async function loadMeta() {
  loading.value = true
  error.value = ''
  const cachedPwd = readStoredPassword()
  try {
    const res = await mobileShareApi.publicShareMeta(token.value, cachedPwd || undefined)
    meta.value = res
    if (res.unlocked) {
      unlockedPassword.value = cachedPwd
      if (res.nodeType === 'FOLDER') {
        breadcrumbs.value = [{ id: res.nodeId, name: res.nodeName }]
        await loadFolder(res.nodeId)
      }
    }
  } catch (err) {
    error.value = normalizeErrorMessage(err, '分享链接无效、已过期或已停用')
  } finally {
    loading.value = false
  }
}

onMounted(() => {
  void loadMeta()
})

onBeforeUnmount(() => {
  revokePreviewUrl()
})

async function submitPassword() {
  const pwd = password.value.trim()
  if (!pwd) {
    verifyError.value = '请输入提取码'
    return
  }
  verifying.value = true
  verifyError.value = ''
  try {
    await mobileShareApi.verifySharePassword(token.value, pwd)
    unlockedPassword.value = pwd
    storePassword(pwd)
    await loadMeta()
  } catch (err) {
    verifyError.value = normalizeErrorMessage(err, '提取码错误，请重新输入')
  } finally {
    verifying.value = false
  }
}

function enterSubfolder(node: PublicNode) {
  breadcrumbs.value = [...breadcrumbs.value, { id: node.id, name: node.name }]
  void loadFolder(node.id)
}

function jumpBreadcrumb(idx: number) {
  const target = breadcrumbs.value[idx]
  if (!target) return
  breadcrumbs.value = breadcrumbs.value.slice(0, idx + 1)
  void loadFolder(target.id)
}

async function launchNativeShareVideo() {
  if (!nativeVideoAvailable || launchingNativeVideo.value || !previewMediaUrl.value || !previewItem.value) return
  launchingNativeVideo.value = true
  previewError.value = ''
  try {
    const res = await openNativeVideoPlayer({
      url: previewMediaUrl.value,
      mimeType: previewItem.value.mimeType || 'video/mp4',
    })
    if (res.failed) {
      previewError.value = res.error?.trim() || '系统播放器无法播放该视频，请重试或下载原件'
    }
  } catch (err) {
    previewError.value = normalizeErrorMessage(err, '无法打开系统播放器')
  } finally {
    launchingNativeVideo.value = false
  }
}

async function openInlinePreview(item: { id?: string; name: string; size: number; mimeType: string }) {
  revokePreviewUrl()
  previewItem.value = item
  previewError.value = ''
  previewOpen.value = true

  const kind = resolvePreviewKind(item.name, item.mimeType)
  if (!['image', 'pdf', 'video', 'audio', 'markdown', 'code', 'text'].includes(kind)) {
    previewLoading.value = false
    return
  }

  if (kind === 'video' || kind === 'audio') {
    previewMediaUrl.value = mobileShareApi.publicMediaUrl(token.value, unlockedPassword.value || undefined, item.id)
    previewLoading.value = false
    if (kind === 'video' && nativeVideoAvailable) {
      void launchNativeShareVideo()
    }
    return
  }
  const requestId = previewRequest
  previewLoading.value = true
  try {
    const blob = kind === 'image'
      ? await mobileShareApi.publicImage(token.value, unlockedPassword.value || undefined, item.id)
      : await mobileShareApi.publicShareContent(token.value, { password: unlockedPassword.value || undefined, nodeId: item.id, download: false })
    if (requestId !== previewRequest) return
    if (kind === 'markdown' || kind === 'code' || kind === 'text') {
      previewText.value = await blob.text()
    } else {
      previewBlobUrl.value = URL.createObjectURL(blob)
    }
  } catch (err) {
    if (requestId === previewRequest) previewError.value = normalizeErrorMessage(err, '在线预览加载失败')
  } finally {
    if (requestId === previewRequest) previewLoading.value = false
  }
}

async function downloadItem(item: { id?: string; name: string }) {
  if (!meta.value?.allowDownload) {
    showToast('分享者已禁止下载该资源')
    return
  }
  try {
    showToast('正在准备下载…')
    let live = /\.(jpe?g|hei[cf])$/i.test(item.name)
      ? await mobileShareApi.publicLivePhoto(token.value, unlockedPassword.value || undefined, item.id)
      : null
    if (live?.livePhoto && supportsNativeLivePhoto()) {
      const grant = await mobileShareApi.publicLiveDownloadTicket(token.value, unlockedPassword.value || undefined, item.id)
      await saveNativeLivePhotoFromParts(async () => ({
        photo: await mobileShareApi.publicLivePart(grant.ticket, 'photo'),
        video: await mobileShareApi.publicLivePart(grant.ticket, 'video'),
      }))
      showToast('已保存到系统相册')
      return
    }
    if (live?.livePhoto && /Android/i.test(navigator.userAgent)) {
      for (let attempt = 0; live.status !== 'READY' && attempt < 90; attempt++) {
        if (live.status === 'FAILED') throw new Error(live.errorMessage || '实况处理失败')
        await new Promise(resolve => setTimeout(resolve, 1500))
        live = await mobileShareApi.publicLivePhoto(token.value, unlockedPassword.value || undefined, item.id)
      }
    }
    const blob = await mobileShareApi.publicShareContent(token.value, {
      password: unlockedPassword.value || undefined,
      nodeId: item.id,
      download: true,
    })
    const name = live?.livePhoto && /Android/i.test(navigator.userAgent) && blob.type.includes('jpeg')
      ? item.name.replace(/\.[^.]+$/, '') + 'MP.jpg'
      : blob.type.includes('zip') && !/\.zip$/i.test(item.name) ? item.name.replace(/\.[^.]+$/, '') + '.zip' : item.name
    await triggerBlobDownload(blob, name)
  } catch (err) {
    showToast(normalizeErrorMessage(err, '下载失败'))
  }
}

async function startSaveToDrive(nodeId?: string) {
  if (!getAccessToken()) {
    storePassword(unlockedPassword.value)
    showToast('请先登录后转存到我的网盘')
    await router.push({
      path: '/auth/login',
      query: { redirect: route.fullPath },
    })
    return
  }
  saveTargetNodeId.value = nodeId
  await fetchSpaces()
  pickerOpen.value = true
}

async function handleSaveConfirm(payload: { targetSpaceId: string; targetParentId: string; targetLabel: string }) {
  saving.value = true
  try {
    const saved = await mobileShareApi.savePublicShare(token.value, {
      targetSpaceId: payload.targetSpaceId,
      targetParentId: payload.targetParentId,
      nodeId: saveTargetNodeId.value || undefined,
      password: unlockedPassword.value || undefined,
    })
    pickerOpen.value = false
    previewOpen.value = false
    showToast(`已转存「${saved.name}」到 ${payload.targetLabel}`)
  } catch (err) {
    showToast(normalizeErrorMessage(err, '转存失败'))
  } finally {
    saving.value = false
  }
}
</script>

<template>
  <k-page class="m-shell-fixed ios-page min-h-dvh flex flex-col bg-background text-foreground">
    <!-- 极简公开页顶栏 -->
    <header class="sticky top-0 z-20 border-b border-border bg-background/95 backdrop-blur px-4 py-3 safe-top flex items-center justify-between gap-2">
      <div class="flex items-center gap-2 min-w-0">
        <span class="flex h-8 w-8 items-center justify-center rounded-xl bg-primary/10 text-primary shrink-0">
          <img :src="DEFAULT_LOGO_URL" alt="挽月云盘" class="size-full rounded-xl object-contain" />
        </span>
        <div class="min-w-0">
          <p class="text-sm font-semibold truncate text-foreground">挽月云盘 公开分享</p>
          <p v-if="meta?.ownerName" class="text-xs text-muted-foreground truncate">
            来自 {{ meta.ownerName }}
          </p>
        </div>
      </div>

      <button
        type="button"
        class="rounded-full border border-border px-3 py-1 text-xs font-medium text-foreground active:bg-accent shrink-0"
        @click="router.push(getAccessToken() ? '/home' : '/auth/login')"
      >
        {{ getAccessToken() ? '进入网盘' : '登录' }}
      </button>
    </header>

    <main class="flex-1 min-h-0 flex flex-col" data-page-scroll>
      <DirectoryLoading v-if="loading" label="正在加载分享" />

      <ErrorState v-else-if="error || !meta" :message="error || '分享链接已失效'" @retry="loadMeta" />

      <!-- 提取码解锁卡片 -->
      <div
        v-else-if="meta.requiresPassword && !meta.unlocked"
        class="flex-1 flex items-center justify-center px-5 py-10"
      >
        <form
          class="w-full max-w-sm rounded-3xl border border-border bg-card p-6 shadow-xs space-y-4"
          @submit.prevent="submitPassword"
        >
          <div class="flex flex-col items-center text-center gap-2">
            <span class="flex h-12 w-12 items-center justify-center rounded-2xl bg-primary/10 text-primary">
              <Lock :size="22" />
            </span>
            <h2 class="text-base font-semibold text-foreground break-all">{{ meta.nodeName }}</h2>
            <p class="text-xs text-muted-foreground">
              {{ meta.ownerName ? `${meta.ownerName} 加密分享了此资源` : '此分享受提取码保护' }}
            </p>
          </div>

          <div>
            <input
              v-model="password"
              type="text"
              maxlength="32"
              placeholder="请输入提取码"
              class="w-full rounded-xl border border-input bg-background px-3.5 py-2.5 text-center text-base tracking-widest text-foreground focus:outline-none"
            />
            <p v-if="verifyError" class="text-xs text-destructive text-center mt-1.5">{{ verifyError }}</p>
          </div>

          <IosButton block round type="primary" native-type="submit" :loading="verifying">
            提取文件
          </IosButton>
        </form>
      </div>

      <!-- 已解锁：单文件展示 -->
      <div v-else-if="meta.nodeType !== 'FOLDER'" class="flex-1 flex flex-col items-center px-4 py-6">
        <div class="w-full max-w-sm rounded-3xl border border-border bg-card p-6 space-y-4 shadow-xs text-center">
          <div class="mx-auto w-40">
            <NodeThumb :node="thumbNode({ id: meta.nodeId, name: meta.nodeName, nodeType: meta.nodeType, mimeType: meta.mimeType })" variant="grid" public-share :load-public-thumbnail="width => loadThumb(meta!.nodeId, width)" />
          </div>

          <div class="space-y-1">
            <h2 class="text-base font-semibold text-foreground break-all">{{ meta.nodeName }}</h2>
            <p class="text-xs text-muted-foreground">
              {{ formatBytes(meta.size) }}
              <template v-if="meta.expiresAt"> · 有效期至 {{ formatDateTime(meta.expiresAt) }}</template>
            </p>
          </div>

          <div class="space-y-2 pt-1">
            <IosButton
              block
              round
              type="primary"
              @click="openInlinePreview({ id: meta.nodeId, name: meta.nodeName, size: meta.size, mimeType: meta.mimeType })"
            >
              在线预览
            </IosButton>

            <div class="grid gap-2" :class="meta.allowDownload ? 'grid-cols-2' : 'grid-cols-1'">
              <IosButton
                block
                round
                plain
                type="primary"
                v-if="meta.allowDownload"
                @click="downloadItem({ id: meta.nodeId, name: meta.nodeName })"
              >
                <span class="inline-flex items-center gap-1">
                  <Download :size="14" />
                  <span>下载</span>
                </span>
              </IosButton>
              <IosButton block round plain type="primary" @click="startSaveToDrive()">
                <span class="inline-flex items-center gap-1">
                  <FolderPlus :size="14" />
                  <span>一键转存</span>
                </span>
              </IosButton>
            </div>
          </div>
        </div>
      </div>

      <!-- 已解锁：文件夹层级浏览 -->
      <div v-else class="flex-1 flex flex-col">
        <div class="mx-4 mt-4 rounded-2xl border border-border bg-card p-4 flex items-center justify-between gap-2">
          <div class="min-w-0">
            <p class="text-sm font-semibold truncate text-foreground">{{ meta.nodeName }}</p>
            <p class="text-xs text-muted-foreground">
              {{ meta.expiresAt ? `有效期至 ${formatDateTime(meta.expiresAt)}` : '永久有效' }}
            </p>
          </div>
          <button type="button" class="m-icon-action text-muted-foreground shrink-0" :aria-label="viewMode === 'list' ? '切换网格视图' : '切换列表视图'" @click="toggleViewMode">
            <LayoutGrid v-if="viewMode === 'list'" :size="16" /><List v-else :size="16" />
          </button>
          <IosButton v-if="meta.allowDownload" size="small" round type="primary" @click="startSaveToDrive()">
            <span class="inline-flex items-center gap-1">
              <CloudDownload :size="14" />
              <span>转存全部</span>
            </span>
          </IosButton>
        </div>

        <!-- 面包屑 -->
        <nav class="flex h-11 min-h-11 shrink-0 items-center gap-1 overflow-x-auto whitespace-nowrap border-b border-border bg-muted/20 px-3.5 text-xs text-muted-foreground no-scrollbar">
          <TransitionGroup name="m-crumb" tag="span" class="m-breadcrumb-track">
            <span v-for="(crumb, idx) in breadcrumbs" :key="crumb.id" class="m-crumb-item">
              <ChevronRight v-if="idx > 0" :size="12" class="shrink-0 opacity-60" />
              <button
                type="button"
                class="shrink-0 max-w-[140px] truncate rounded px-1.5 py-0.5 active:bg-accent"
                :class="idx === breadcrumbs.length - 1 ? 'font-semibold text-foreground' : ''"
                @click="jumpBreadcrumb(idx)"
              >
                {{ crumb.name }}
              </button>
            </span>
          </TransitionGroup>
        </nav>

        <DirectoryLoading v-if="folderLoading && folderNodes.length === 0" />
        <EmptyState v-else-if="!folderLoading && folderNodes.length === 0" title="当前共享目录为空" />
        <div v-else-if="viewMode === 'list'" class="ios-file-list m-record-group divide-y divide-border mx-4 mt-3" :class="{ 'm-dir-switching': folderLoading }">
          <div v-for="node in folderNodes" :key="node.id" class="file-node-row m-record-row flex items-center gap-3 select-none active:bg-accent/50" role="button" tabindex="0" :aria-label="node.name" @click="node.nodeType === 'FOLDER' ? enterSubfolder(node) : openInlinePreview(node)" @keydown.enter.self.prevent="node.nodeType === 'FOLDER' ? enterSubfolder(node) : openInlinePreview(node)">
            <NodeThumb :node="thumbNode(node)" variant="list" public-share :load-public-thumbnail="width => loadThumb(node.id, width)" />
            <div class="flex-1 min-w-0">
              <p class="text-sm font-medium truncate text-foreground">{{ node.name }}</p>
              <p class="text-xs text-muted-foreground mt-0.5 truncate">{{ node.nodeType === 'FOLDER' ? '文件夹' : formatBytes(node.size) }} · {{ formatRelativeTime(node.updatedAt) }}</p>
            </div>
            <button v-if="node.nodeType === 'FILE' && meta.allowDownload" type="button" class="m-icon-action text-muted-foreground" aria-label="下载" @click.stop="downloadItem(node)"><Download :size="17" /></button>
          </div>
        </div>
        <div v-else class="m-file-grid grid grid-cols-3 m-page pt-3 pb-24">
          <div v-for="node in folderNodes" :key="node.id" class="file-grid-card flex flex-col overflow-hidden rounded-2xl border select-none" :class="node.nodeType === 'FOLDER' ? 'border-transparent bg-transparent' : 'border-border/60 bg-card'" role="button" tabindex="0" :aria-label="node.name" @click="node.nodeType === 'FOLDER' ? enterSubfolder(node) : openInlinePreview(node)" @keydown.enter.self.prevent="node.nodeType === 'FOLDER' ? enterSubfolder(node) : openInlinePreview(node)">
            <div class="relative">
              <NodeThumb :node="thumbNode(node)" variant="grid" aspect-ratio="4:3" public-share :load-public-thumbnail="width => loadThumb(node.id, width)" class="!rounded-none" />
              <span v-if="node.nodeType !== 'FOLDER'" class="pointer-events-none absolute bottom-1.5 right-1.5 rounded-md bg-black/40 px-1.5 py-0.5 text-[12px] leading-tight text-white backdrop-blur-sm">{{ formatBytes(node.size) }}</span>
              <button v-if="node.nodeType === 'FILE' && meta.allowDownload" type="button" class="absolute top-1 right-1 inline-flex h-7 w-7 items-center justify-center rounded-full bg-background/85 text-foreground shadow-xs" aria-label="下载" @click.stop="downloadItem(node)"><Download :size="14" /></button>
            </div>
            <div class="flex items-center gap-1 px-2.5 pb-2" :class="node.nodeType === 'FOLDER' ? 'pt-0 text-center' : 'pt-1.5'">
              <div class="min-w-0 flex-1"><p class="truncate text-xs font-medium leading-snug text-foreground" :title="node.name">{{ node.name }}</p></div>
            </div>
          </div>
        </div>
        <div v-if="!folderLoading && folderHasMore" class="flex justify-center px-4 pb-8 pt-3">
          <IosButton size="small" round plain type="primary" :loading="folderLoadingMore" @click="loadMoreFolderNodes">
            加载更多（已显示 {{ folderNodes.length }} / {{ folderTotal }}）
          </IosButton>
        </div>
      </div>
    </main>

    <!-- 公开分享内嵌文件预览 BottomSheet -->
    <BottomSheet
      v-model:open="previewOpen"
      :title="previewItem?.name || '预览'"
      max-height="88vh"
      @close="revokePreviewUrl"
    >
      <div class="space-y-3 pb-2">
        <div v-if="previewLoading" class="py-12 text-center text-sm text-muted-foreground">正在加载预览…</div>
        <div v-else-if="previewError" class="py-8 text-center text-xs text-destructive">{{ previewError }}</div>
        <template v-else-if="previewItem">
          <div v-if="previewKind === 'image' && previewBlobUrl" class="relative select-none touch-none">
            <img :src="previewBlobUrl" :alt="previewItem.name" class="w-full max-h-[60vh] object-contain rounded-xl bg-muted" draggable="false" />
            <LivePhotoOverlay v-if="previewOpen" :identity="`${token}:${previewItem.id ?? meta?.nodeId}`"
              :inspect="(retry) => mobileShareApi.publicLivePhoto(token, unlockedPassword || undefined, previewItem?.id, retry)"
              :address="() => mobileShareApi.publicLiveAddress(token, unlockedPassword || undefined, previewItem?.id)" />
          </div>
          <div
            v-else-if="previewKind === 'video' && previewMediaUrl && nativeVideoAvailable"
            class="flex flex-col items-center justify-center gap-3 rounded-2xl bg-black/95 px-5 py-12 text-center text-white"
          >
            <button
              type="button"
              class="inline-flex h-16 w-16 items-center justify-center rounded-full border border-white/20 bg-white/15 text-white active:scale-95 transition-transform disabled:opacity-60"
              :disabled="launchingNativeVideo"
              aria-label="播放视频"
              @click="launchNativeShareVideo"
            >
              <Play :size="28" class="translate-x-0.5 fill-white" />
            </button>
            <p class="text-xs text-white/80">
              {{ launchingNativeVideo ? '正在打开系统播放器…' : '轻点按钮继续在系统播放器中观看' }}
            </p>
          </div>
          <video
            v-else-if="previewKind === 'video' && previewMediaUrl"
            :src="previewMediaUrl"
            preload="metadata"
            controls
            :controlsList="meta?.allowDownload ? undefined : 'nodownload'"
            playsinline
            class="w-full max-h-[60vh] rounded-xl bg-black"
          />
          <audio
            v-else-if="previewKind === 'audio' && previewMediaUrl"
            :src="previewMediaUrl"
            preload="metadata"
            controls
            class="w-full my-4"
          />
          <iframe
            v-else-if="previewKind === 'pdf' && previewBlobUrl"
            :src="previewBlobUrl"
            title="PDF 预览"
            class="w-full h-[60vh] rounded-xl border border-border bg-white"
          />
          <pre
            v-else-if="previewText !== null"
            class="text-xs font-mono whitespace-pre-wrap break-all rounded-xl bg-muted/50 p-3 max-h-[60vh] overflow-auto text-foreground"
          >{{ previewText }}</pre>
          <p v-else class="py-8 text-center text-xs text-muted-foreground">
            该格式暂不支持公开页在线预览。
          </p>

          <div class="grid gap-2 pt-1" :class="meta?.allowDownload ? 'grid-cols-2' : 'grid-cols-1'">
            <IosButton
              block
              round
              plain
              type="primary"
              v-if="meta?.allowDownload"
              @click="downloadItem(previewItem)"
            >
              下载文件
            </IosButton>
            <IosButton block round type="primary" @click="startSaveToDrive(previewItem.id)">
              转存到网盘
            </IosButton>
          </div>
        </template>
      </div>
    </BottomSheet>

    <!-- 一键转存目标目录选择器 -->
    <FolderPickerSheet
      v-model:open="pickerOpen"
      mode="COPY"
      source-space-id=""
      title="选择转存目标位置"
      :submitting="saving"
      @confirm="handleSaveConfirm"
    />
  </k-page>
</template>
