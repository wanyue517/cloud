<script setup lang="ts">
import { DEFAULT_LOGO_URL, resolveSiteName } from '@repo/ui/lib/brand'
import CloudIllustration from '@repo/ui/CloudIllustration.vue'
import folderIllustration from "@/assets/illustrations/folder.svg"
import { computed, onMounted, ref } from 'vue'
import { useRoute } from 'vue-router'
import {
  ChevronRight,
  Clock,
  Cloud,
  Code2,
  Download,
  Eye,
  Grid2X2,
  List,
  User,
} from '@lucide/vue'
import { Button } from '@repo/ui/button'
import { Input } from '@repo/ui/input'
import type { DriveNode } from '@/api/drive'
import ImagePreviewer, { type ImagePreviewSource } from '@/components/drive/preview/ImagePreviewer.vue'
import PreviewModalShell from '@/components/drive/preview/PreviewModalShell.vue'
import VideoPreviewer, { type VideoPreviewSource } from '@/components/drive/preview/VideoPreviewer.vue'
import { shareApi, type PublicNode, type PublicShareMeta } from '@/api/share'
import { request } from '@/utils/request'
import '@/styles/drive.css'

const route = useRoute()
const token = computed(() => String(route.params.token || ''))

const siteName = ref('挽月云盘')
const siteLogoUrl = ref(DEFAULT_LOGO_URL)

const loading = ref(true)
const folderLoading = ref(false)
const error = ref('')
const meta = ref<PublicShareMeta | null>(null)
const password = ref('')
const verifying = ref(false)
const nodes = ref<PublicNode[]>([])
const page = ref(1)
const pageSize = 60
const total = ref(0)
const totalPages = computed(() => Math.max(1, Math.ceil(total.value / pageSize)))
const failedThumbs = ref<Set<string>>(new Set())
const loadedThumbs = ref<Set<string>>(new Set())
const view = ref<'list' | 'grid'>(localStorage.getItem('cloudlane.share.view') === 'grid' ? 'grid' : 'list')
function setView(value: 'list' | 'grid') {
  view.value = value
  localStorage.setItem('cloudlane.share.view', value)
}
function canHaveThumbnail(node: PublicNode): boolean {
  if (node.nodeType !== 'FILE' || failedThumbs.value.has(node.id)) return false
  const m = (node.mimeType || '').toLowerCase()
  const ext = node.name.includes('.') ? node.name.split('.').pop()!.toLowerCase() : ''
  if (m.startsWith('image/') || ['png', 'jpg', 'jpeg', 'gif', 'webp', 'bmp', 'heic', 'heif', 'avif', 'svg'].includes(ext)) return true
  if (m.startsWith('video/') || ['mp4', 'mov', 'webm', 'mkv', 'm4v', 'avi'].includes(ext)) return true
  if (m === 'application/pdf' || ext === 'pdf') return true
  if (['doc', 'docx', 'xls', 'xlsx', 'ppt', 'pptx', 'txt', 'md', 'json', 'xml', 'csv', 'html', 'htm', 'js', 'ts', 'vue', 'java', 'py', 'css', 'sql', 'yml', 'yaml'].includes(ext)) return true
  return false
}
function thumbnailUrl(nodeId: string, width = 360): string {
  const params = new URLSearchParams({ nodeId, width: String(width) })
  if (password.value.trim()) params.set('password', password.value.trim())
  return `/api/v1/public/shares/${encodeURIComponent(token.value)}/thumbnail?${params.toString()}`
}
function markThumbLoaded(nodeId: string) {
  if (loadedThumbs.value.has(nodeId)) return
  const next = new Set(loadedThumbs.value)
  next.add(nodeId)
  loadedThumbs.value = next
}
function markThumbFailed(nodeId: string) {
  if (failedThumbs.value.has(nodeId)) return
  const next = new Set(failedThumbs.value)
  next.add(nodeId)
  failedThumbs.value = next
}
function openNode(node: PublicNode) {
  if (node.nodeType === 'FOLDER') void openSubfolder(node)
  else void openPreview(node)
}
const trail = ref<{ id: string; name: string }[]>([])

interface PreviewTarget {
  nodeId?: string
  name: string
  mimeType: string
  size: number
}
const previewTarget = ref<PreviewTarget | null>(null)
const previewText = ref('')
const previewTextLoading = ref(false)

const previewFileNodes = computed(() => nodes.value.filter(n => n.nodeType === 'FILE'))
const previewFileIndex = computed(() =>
  previewTarget.value?.nodeId ? previewFileNodes.value.findIndex(n => n.id === previewTarget.value?.nodeId) : -1,
)
const canPreviewPrev = computed(() => previewFileIndex.value > 0)
const canPreviewNext = computed(() => previewFileIndex.value >= 0 && previewFileIndex.value < previewFileNodes.value.length - 1)
const previewKind = computed(() =>
  previewTarget.value ? detectPreviewType(previewTarget.value.name, previewTarget.value.mimeType) : 'none',
)
const previewKindText = computed(() => {
  switch (previewKind.value) {
    case 'image': return '图片'
    case 'pdf': return 'PDF'
    case 'video': return '视频'
    case 'audio': return '音频'
    case 'html': return 'HTML'
    case 'text': return '文本'
    default: return '文件'
  }
})

function toPreviewDriveNode(target: { id: string; name: string; size: number; mimeType: string }): DriveNode {
  return {
    id: target.id,
    spaceId: '',
    parentId: '0',
    name: target.name,
    nodeType: 'FILE',
    size: target.size,
    mimeType: target.mimeType,
    revision: 0,
    currentVersionId: null,
    updatedAt: '',
    hidden: false,
    hasChildren: false,
  }
}

const previewDriveNode = computed<DriveNode | null>(() =>
  previewTarget.value
    ? toPreviewDriveNode({
        id: previewTarget.value.nodeId || meta.value?.nodeId || '',
        name: previewTarget.value.name,
        size: previewTarget.value.size,
        mimeType: previewTarget.value.mimeType,
      })
    : null,
)

function buildPublicImageSource(nodeId?: string): ImagePreviewSource {
  const effectiveId = nodeId || meta.value?.nodeId || ''
  const pwd = password.value.trim() || undefined
  return {
    cacheKey: `pub-img:${token.value}:${effectiveId}`,
    thumbKey: `pub-thumb:${token.value}:${effectiveId}`,
    initialThumbUrl: effectiveId && !failedThumbs.value.has(effectiveId) ? thumbnailUrl(effectiveId, 480) : undefined,
    fetchFullImage: () => shareApi.publicImage(token.value, pwd, nodeId),
    livePhotoIdentity: `${token.value}:${effectiveId}`,
    inspectLivePhoto: (retry) => shareApi.publicLivePhoto(token.value, pwd, nodeId, retry),
    livePhotoAddress: () => shareApi.publicLiveAddress(token.value, pwd, nodeId),
  }
}

function buildPublicVideoSource(nodeId?: string): VideoPreviewSource {
  const effectiveId = nodeId || meta.value?.nodeId || ''
  return {
    posterUrl: effectiveId ? thumbnailUrl(effectiveId, 640) : undefined,
    resolveStream: async () => ({ streamUrl: mediaUrl(nodeId), assetType: 'ORIGINAL' }),
    allowDownload: Boolean(meta.value?.allowDownload),
    disableProgress: true,
  }
}

const singleDriveNode = computed<DriveNode | null>(() =>
  meta.value && meta.value.nodeType === 'FILE'
    ? toPreviewDriveNode({
        id: meta.value.nodeId,
        name: meta.value.nodeName,
        size: meta.value.size,
        mimeType: meta.value.mimeType,
      })
    : null,
)
const singleImageSource = computed<ImagePreviewSource | undefined>(() =>
  singleDriveNode.value ? buildPublicImageSource(undefined) : undefined,
)
const singleVideoSource = computed<VideoPreviewSource | undefined>(() =>
  singleDriveNode.value ? buildPublicVideoSource(undefined) : undefined,
)

const previewImageSource = computed<ImagePreviewSource | undefined>(() =>
  previewTarget.value ? buildPublicImageSource(previewTarget.value.nodeId) : undefined,
)

const previewVideoSource = computed<VideoPreviewSource | undefined>(() =>
  previewTarget.value ? buildPublicVideoSource(previewTarget.value.nodeId) : undefined,
)

function goPreviewPrev() {
  if (!canPreviewPrev.value) return
  const target = previewFileNodes.value[previewFileIndex.value - 1]
  if (target) void openPreview(target)
}

function goPreviewNext() {
  if (!canPreviewNext.value) return
  const target = previewFileNodes.value[previewFileIndex.value + 1]
  if (target) void openPreview(target)
}

function formatSize(bytes: number) {
  if (!bytes) return '0 B'
  const units = ['B', 'KB', 'MB', 'GB']
  const i = Math.min(3, Math.floor(Math.log(bytes) / Math.log(1024)))
  return `${(bytes / 1024 ** i).toFixed(i ? 1 : 0)} ${units[i]}`
}

function contentUrl(nodeId?: string, download = false) {
  const params = new URLSearchParams({ download: String(download) })
  if (password.value.trim()) params.set('password', password.value.trim())
  if (nodeId) params.set('nodeId', nodeId)
  return `/api/v1/public/shares/${encodeURIComponent(token.value)}/content?${params.toString()}`
}

function mediaUrl(nodeId?: string) {
  const params = new URLSearchParams()
  if (password.value.trim()) params.set('password', password.value.trim())
  if (nodeId) params.set('nodeId', nodeId)
  return `/api/v1/public/shares/${encodeURIComponent(token.value)}/media?${params}`
}

function detectPreviewType(name: string, mime: string): 'image' | 'pdf' | 'video' | 'audio' | 'html' | 'text' | 'none' {
  const m = (mime || '').toLowerCase()
  const ext = name.includes('.') ? name.split('.').pop()!.toLowerCase() : ''
  if (m.startsWith('image/') || ['png', 'jpg', 'jpeg', 'gif', 'webp', 'svg', 'bmp'].includes(ext)) return 'image'
  if (m === 'application/pdf' || ext === 'pdf') return 'pdf'
  if (m.startsWith('video/') || ['mp4', 'webm', 'mov'].includes(ext)) return 'video'
  if (m.startsWith('audio/') || ['mp3', 'wav', 'ogg', 'flac', 'm4a'].includes(ext)) return 'audio'
  if (m === 'text/html' || ext === 'html' || ext === 'htm' || ext === 'xhtml') return 'html'
  if (m.startsWith('text/') || ['txt', 'md', 'json', 'xml', 'yml', 'yaml', 'csv', 'log', 'js', 'ts', 'vue', 'java', 'py', 'css', 'sql'].includes(ext)) return 'text'
  return 'none'
}

const singleFilePreviewType = computed(() =>
  meta.value && meta.value.nodeType === 'FILE'
    ? detectPreviewType(meta.value.nodeName, meta.value.mimeType)
    : 'none',
)
const singleFileText = ref('')
const singleFileTextLoading = ref(false)
const singleHtmlMode = ref<'render' | 'source'>('render')
const modalHtmlMode = ref<'render' | 'source'>('render')

async function loadTextContent(url: string, targetRef: typeof singleFileText, loadingRef: typeof singleFileTextLoading) {
  loadingRef.value = true
  try {
    const resp = await fetch(url)
    if (!resp.ok) {
      let msg = `读取内容失败 (HTTP ${resp.status})`
      try {
        const body = await resp.json() as { msg?: string }
        if (body?.msg) msg = body.msg
      } catch { /* non-json error */ }
      throw new Error(msg)
    }
    const raw = await resp.text()
    targetRef.value = raw.length > 200_000 ? `${raw.slice(0, 200_000)}\n\n…（文件较大，仅展示前 200,000 字符）` : raw
  } catch (e) {
    targetRef.value = e instanceof Error ? e.message : '暂时无法读取文本预览内容'
  } finally {
    loadingRef.value = false
  }
}

async function openPreview(node: PublicNode) {
  previewTarget.value = { nodeId: node.id, name: node.name, mimeType: node.mimeType, size: node.size }
  previewText.value = ''
  modalHtmlMode.value = 'render'
  const ptype = detectPreviewType(node.name, node.mimeType)
  if (ptype === 'text' || ptype === 'html') {
    await loadTextContent(contentUrl(node.id, false), previewText, previewTextLoading)
  }
}

async function loadMeta() {
  loading.value = true
  error.value = ''
  try {
    meta.value = await shareApi.publicShareMeta(token.value, password.value || undefined)
    if (meta.value.unlocked && meta.value.nodeType === 'FOLDER') {
      trail.value = [{ id: meta.value.nodeId, name: meta.value.nodeName }]
      await loadFolder(meta.value.nodeId)
    } else if (meta.value.unlocked && meta.value.nodeType === 'FILE' && (singleFilePreviewType.value === 'text' || singleFilePreviewType.value === 'html')) {
      singleHtmlMode.value = 'render'
      void loadTextContent(contentUrl(undefined, false), singleFileText, singleFileTextLoading)
    }
  } catch (e) {
    error.value = e instanceof Error ? e.message : '分享链接无效或已失效'
    meta.value = null
  } finally {
    loading.value = false
  }
}

async function unlock() {
  if (!password.value.trim()) return
  verifying.value = true
  error.value = ''
  try {
    await shareApi.verifySharePassword(token.value, password.value.trim())
    await loadMeta()
  } catch (e) {
    error.value = e instanceof Error ? e.message : '提取码不正确'
  } finally {
    verifying.value = false
  }
}

async function loadFolder(parentId: string, nextPage = 1) {
  folderLoading.value = true
  error.value = ''
  try {
    const res = await shareApi.publicShareNodes(token.value, password.value || undefined, parentId, nextPage, pageSize)
    nodes.value = res.items
    total.value = typeof res.total === 'number' ? res.total : res.items.length
    page.value = typeof res.page === 'number' ? res.page : nextPage
    failedThumbs.value = new Set()
  } catch (e) {
    error.value = e instanceof Error ? e.message : '加载目录失败'
  } finally {
    folderLoading.value = false
  }
}

async function openSubfolder(node: PublicNode) {
  trail.value = [...trail.value, { id: node.id, name: node.name }]
  await loadFolder(node.id, 1)
}

async function jumpTrail(index: number) {
  const target = trail.value[index]
  if (!target) return
  trail.value = trail.value.slice(0, index + 1)
  await loadFolder(target.id, 1)
}

async function goPage(nextPage: number) {
  const clamped = Math.min(totalPages.value, Math.max(1, nextPage))
  if (clamped === page.value || folderLoading.value) return
  const currentParent = trail.value[trail.value.length - 1]?.id ?? meta.value?.nodeId
  if (!currentParent) return
  await loadFolder(currentParent, clamped)
  window.scrollTo({ top: 0, behavior: 'smooth' })
}

function downloadFile(nodeId?: string) {
  if (!meta.value?.unlocked || !meta.value.allowDownload) return
  window.open(contentUrl(nodeId, true), '_blank', 'noopener')
}


onMounted(() => {
  void request.get<{ siteName?: string; siteLogoUrl?: string }>('/v1/public/site-config', undefined, { silent: true })
    .then(res => {
      if (res?.siteName) siteName.value = resolveSiteName(res.siteName)
      if (res?.siteLogoUrl) siteLogoUrl.value = res.siteLogoUrl
    })
    .catch(() => {})
  void loadMeta()
})
</script>

<template>
  <div class="flex min-h-screen flex-col text-foreground">
    <header class="luminous-surface-l1 sticky top-0 z-30 flex h-14 shrink-0 items-center justify-between gap-3 border-b px-4 sm:px-6">
      <div class="flex min-w-0 items-center gap-2.5 font-semibold">
        <span class="flex size-8 shrink-0 items-center justify-center overflow-hidden rounded-lg bg-primary/10 text-primary">
          <img v-if="siteLogoUrl" :src="siteLogoUrl" :alt="siteName" class="size-full object-contain" />
          <Cloud v-else :size="18" />
        </span>
        <span class="truncate text-sm sm:text-base">{{ siteName }}</span>
        <span class="hidden sm:inline-flex items-center rounded-full bg-muted px-2 py-0.5 text-[11px] font-medium text-muted-foreground">公开分享</span>
      </div>
    </header>

    <main class="mx-auto flex w-full max-w-[1600px] flex-1 flex-col px-4 py-6 sm:px-6">
      <!-- 加载中 -->
      <div
        v-if="loading"
        class="my-auto flex flex-col items-center justify-center gap-3 py-20 text-sm text-muted-foreground"
      >
        <span class="size-8 animate-spin rounded-full border-2 border-primary/30 border-t-primary" />
        <span>正在加载分享内容…</span>
      </div>

      <!-- 失效或无权访问 -->
      <div
        v-else-if="!meta"
        class="my-auto mx-auto w-full max-w-md rounded-xl border border-border bg-card p-8 text-center shadow-xs"
      >
        <CloudIllustration kind="error" class="mx-auto mb-4 size-20" />
        <h1 class="text-lg font-semibold">无法访问该分享</h1>
        <p class="mt-2 text-sm text-muted-foreground">{{ error || '分享链接不存在、已过期或已被分享者停用。' }}</p>
      </div>

      <!-- 提取码验证 -->
      <div
        v-else-if="meta.requiresPassword && !meta.unlocked"
        class="my-auto mx-auto w-full max-w-sm rounded-xl border border-border bg-card p-6 shadow-xs sm:p-7"
      >
        <div class="mb-5 flex items-center gap-3">
          <CloudIllustration kind="vault" class="size-14" />
          <div class="min-w-0">
            <h1 class="text-base font-semibold">需要提取码</h1>
            <p class="truncate text-xs text-muted-foreground">「{{ meta.nodeName }}」· {{ meta.ownerName || '匿名用户' }}</p>
          </div>
        </div>
        <form class="space-y-3.5" @submit.prevent="unlock">
          <Input v-model="password" placeholder="请输入提取码" :disabled="verifying" autofocus />
          <p v-if="error" role="alert" class="rounded-md bg-destructive/10 px-3 py-2 text-xs text-destructive">{{ error }}</p>
          <Button type="submit" class="w-full" :disabled="verifying || !password.trim()">
            {{ verifying ? '正在校验…' : '提取并查看内容' }}
          </Button>
        </form>
      </div>

      <!-- 分享内容主卡片 -->
      <div v-else class="flex flex-1 flex-col overflow-hidden">
        <!-- 头部元信息 -->
        <div class="flex flex-wrap items-center justify-between gap-4 border-b border-border/80 px-5 py-4 sm:px-6">
          <div class="flex min-w-0 items-center gap-3.5">
            <div
              class="flex size-11 shrink-0 items-center justify-center rounded-xl"
              
            >
              <img v-if="meta.nodeType === 'FOLDER'" :src="folderIllustration" class="size-11 object-contain" alt="" />
              <CloudIllustration v-else :name="meta.nodeName" :mime-type="meta.mimeType" :live-photo="meta.livePhoto" class="size-11" />
            </div>
            <div class="min-w-0">
              <div class="flex flex-wrap items-center gap-2">
                <h1 class="truncate text-base font-semibold sm:text-lg">{{ meta.nodeName }}</h1>
                <span
                  class="inline-flex shrink-0 items-center rounded-full px-2 py-0.5 text-[11px] font-medium"
                  :class="meta.allowDownload ? 'bg-primary/10 text-primary' : 'bg-muted text-muted-foreground'"
                >
                  {{ meta.allowDownload ? '可预览 / 下载' : '仅在线预览' }}
                </span>
              </div>
              <div class="mt-1 flex flex-wrap items-center gap-x-3 gap-y-1 text-xs text-muted-foreground">
                <span class="inline-flex items-center gap-1"><User :size="12" /> {{ meta.ownerName || '匿名用户' }}</span>
                <span v-if="meta.nodeType === 'FILE'" class="tabular-nums">{{ formatSize(meta.size) }}</span>
                <span v-if="meta.expiresAt" class="inline-flex items-center gap-1 tabular-nums">
                  <Clock :size="12" /> 有效期至 {{ new Date(meta.expiresAt).toLocaleString('zh-CN') }}
                </span>
              </div>
            </div>
          </div>

          <Button v-if="meta.nodeType === 'FILE' && meta.allowDownload" size="sm" @click="downloadFile()">
            <Download :size="15" /> 下载文件
          </Button>
        </div>

        <!-- 文件夹分享列表 -->
        <div v-if="meta.nodeType === 'FOLDER'" class="flex-1 py-4">
          <div class="mb-4 flex flex-wrap items-center justify-between gap-3">
          <nav class="flex flex-wrap items-center gap-1 text-xs" aria-label="目录路径">
            <template v-for="(c, idx) in trail" :key="c.id">
              <ChevronRight v-if="idx > 0" :size="13" class="text-muted-foreground" />
              <button
                type="button"
                class="cursor-pointer rounded-md px-2 py-1 font-medium transition-colors hover:bg-muted"
                :class="idx === trail.length - 1 ? 'text-foreground' : 'text-muted-foreground'"
                @click="jumpTrail(idx)"
              >
                {{ c.name }}
              </button>
            </template>
          </nav>
          <div class="flex items-center gap-2">
            <Button variant="outline" size="sm" class="h-8 px-2.5" aria-label="列表视图" :aria-pressed="view === 'list'" @click="setView('list')"><List :size="16" /></Button>
            <Button variant="outline" size="sm" class="h-8 px-2.5" aria-label="网格视图" :aria-pressed="view === 'grid'" @click="setView('grid')"><Grid2X2 :size="16" /></Button>
          </div>
          </div>

          <p v-if="error" role="alert" class="mb-3 rounded-lg border border-destructive/30 bg-destructive/10 px-3.5 py-2.5 text-xs text-destructive">{{ error }}</p>

          <div v-if="folderLoading" class="py-16 text-center text-sm text-muted-foreground">正在加载目录…</div>
          <div v-else-if="!nodes.length" class="rounded-xl border border-dashed border-border/80 bg-muted/25 py-16 text-center text-sm text-muted-foreground">
            此目录为空
          </div>
          <div v-else class="file-collection public-share-files" :class="view" role="list" aria-label="文件列表">
            <div v-if="view === 'list'" class="file-columns">
              <span>名称</span><span class="col-size">大小</span><span class="col-time">修改时间</span><span class="col-type">类型</span><span class="col-actions" />
            </div>
            <div v-for="n in nodes" :key="n.id" class="file-item" :class="{ 'folder-item': n.nodeType === 'FOLDER' }" role="listitem" tabindex="0" @click="openNode(n)" @keydown.enter.self="openNode(n)">
              <template v-if="view === 'grid'">
                <div class="file-thumb-stage">
                  <span v-if="!canHaveThumbnail(n) || !loadedThumbs.has(n.id)" class="file-icon" :class="{ folder: n.nodeType === 'FOLDER', 'illustrated-file': n.nodeType === 'FILE' }">
                    <img v-if="n.nodeType === 'FOLDER'" :src="folderIllustration" class="folder-illustration" alt="" draggable="false" />
                    <CloudIllustration v-else :name="n.name" :mime-type="n.mimeType" :live-photo="n.livePhoto" variant="card" class="file-type-illustration" />
                  </span>
                  <img
                    v-if="canHaveThumbnail(n)"
                    :src="thumbnailUrl(n.id, 480)"
                    :alt="n.name"
                    loading="lazy"
                    decoding="async"
                    draggable="false"
                    class="file-thumb-img"
                    :class="{ 'absolute inset-0 opacity-0': !loadedThumbs.has(n.id) }"
                    @load="markThumbLoaded(n.id)"
                    @error="markThumbFailed(n.id)"
                  />
                  <span v-if="n.nodeType === 'FILE' && meta.allowDownload" class="item-more-wrap" @click.stop>
                    <Button variant="ghost" size="icon-xs" aria-label="下载文件" @click="downloadFile(n.id)"><Download :size="16" /></Button>
                  </span>
                </div>
                <div class="file-card-body">
                  <span class="filename" :title="n.name">{{ n.name }}</span>
                  <div class="file-card-meta"><span>{{ n.nodeType === 'FOLDER' ? '文件夹' : formatSize(n.size) }}</span><span>{{ n.nodeType === 'FOLDER' ? '' : n.name.split('.').pop()?.toUpperCase() || '文件' }}</span></div>
                </div>
              </template>
              <template v-else>
                <span class="file-name">
                  <span class="file-icon relative overflow-hidden" :class="{ folder: n.nodeType === 'FOLDER', 'illustrated-file': n.nodeType === 'FILE' && (!canHaveThumbnail(n) || !loadedThumbs.has(n.id)) }">
                    <img v-if="n.nodeType === 'FOLDER'" :src="folderIllustration" class="folder-illustration" alt="" draggable="false" />
                    <CloudIllustration v-else-if="!canHaveThumbnail(n) || !loadedThumbs.has(n.id)" :name="n.name" :mime-type="n.mimeType" :live-photo="n.livePhoto" class="file-type-illustration" />
                    <img
                      v-if="canHaveThumbnail(n)"
                      :src="thumbnailUrl(n.id, 240)"
                      :alt="n.name"
                      loading="lazy"
                      decoding="async"
                      draggable="false"
                      class="file-thumb-img"
                      :class="{ 'absolute inset-0 opacity-0': !loadedThumbs.has(n.id) }"
                      @load="markThumbLoaded(n.id)"
                      @error="markThumbFailed(n.id)"
                    />
                  </span>
                  <span class="filename" :title="n.name">{{ n.name }}</span>
                </span>
                <span class="col-size">{{ n.nodeType === 'FOLDER' ? '—' : formatSize(n.size) }}</span>
                <time class="col-time" :datetime="n.updatedAt">{{ new Date(n.updatedAt).toLocaleString('zh-CN') }}</time>
                <small class="col-type">{{ n.nodeType === 'FOLDER' ? '文件夹' : n.name.split('.').pop()?.toUpperCase() || '文件' }}</small>
                <span class="col-actions item-more-wrap flex justify-end" @click.stop>
                  <Button v-if="n.nodeType === 'FILE' && meta.allowDownload" variant="ghost" size="icon-xs" aria-label="下载文件" @click="downloadFile(n.id)"><Download :size="16" /></Button>
                </span>
              </template>
            </div>
          </div>

          <div
            v-if="!folderLoading && totalPages > 1"
            class="mt-6 flex flex-wrap items-center justify-between gap-3 border-t border-border/70 pt-4 text-xs text-muted-foreground"
          >
            <span class="tabular-nums">共 {{ total }} 项 · 第 {{ page }} / {{ totalPages }} 页</span>
            <div class="flex items-center gap-2">
              <Button variant="outline" size="sm" class="h-8 px-3" :disabled="page <= 1" @click="goPage(page - 1)">上一页</Button>
              <Button variant="outline" size="sm" class="h-8 px-3" :disabled="page >= totalPages" @click="goPage(page + 1)">下一页</Button>
            </div>
          </div>
        </div>

        <!-- 单文件在线预览区 -->
        <div v-else class="flex flex-1 flex-col p-4 sm:p-6">
          <div
            v-if="singleFilePreviewType === 'image' && singleDriveNode"
            class="flex h-[70vh] min-h-[420px] flex-col overflow-hidden rounded-xl border border-border/75 bg-muted/30"
          >
            <ImagePreviewer :node="singleDriveNode" :source="singleImageSource" />
          </div>

          <div v-else-if="singleFilePreviewType === 'pdf'" class="flex-1">
            <iframe :src="contentUrl(undefined, false)" class="h-[72vh] w-full rounded-xl border border-border/80 bg-white" title="PDF 预览" />
          </div>

          <div v-else-if="singleFilePreviewType === 'video' && singleDriveNode" class="flex h-[70vh] min-h-[420px] flex-col overflow-hidden rounded-xl bg-black">
            <VideoPreviewer :node="singleDriveNode" :source="singleVideoSource" @download="downloadFile()" />
          </div>

          <div v-else-if="singleFilePreviewType === 'audio'" class="my-auto flex flex-col items-center gap-4 rounded-xl border border-border/75 bg-muted/25 px-6 py-12">
            <CloudIllustration kind="audio" class="size-20" />
            <p class="text-sm font-medium">{{ meta.nodeName }}</p>
            <audio :src="mediaUrl()" preload="metadata" controls :controlsList="meta.allowDownload ? undefined : 'nodownload'" class="w-full max-w-md" />
          </div>

          <div v-else-if="singleFilePreviewType === 'html'" class="flex flex-1 flex-col gap-3">
            <div class="flex items-center justify-between gap-2">
              <span class="text-xs text-muted-foreground">安全沙箱渲染 · 支持切换源码查看</span>
              <div class="inline-flex rounded-lg border border-border bg-muted/40 p-0.5" role="tablist" aria-label="HTML 预览模式">
                <Button type="button" size="sm" class="h-7 px-2.5 text-xs" :variant="singleHtmlMode === 'render' ? 'default' : 'ghost'" @click="singleHtmlMode = 'render'">
                  <Eye :size="13" /> 效果预览
                </Button>
                <Button type="button" size="sm" class="h-7 px-2.5 text-xs" :variant="singleHtmlMode === 'source' ? 'default' : 'ghost'" @click="singleHtmlMode = 'source'">
                  <Code2 :size="13" /> 源码模式
                </Button>
              </div>
            </div>
            <p v-if="singleFileTextLoading" class="py-12 text-center text-xs text-muted-foreground">正在加载 HTML 预览…</p>
            <iframe
              v-else-if="singleHtmlMode === 'render'"
              :srcdoc="singleFileText"
              sandbox="allow-scripts allow-forms allow-popups"
              referrerpolicy="no-referrer"
              title="HTML 渲染预览"
              class="h-[70vh] w-full rounded-xl border border-border/80 bg-white"
            />
            <pre v-else class="max-h-[68vh] overflow-auto rounded-xl border border-border/80 bg-muted/30 p-4 whitespace-pre-wrap break-words font-mono text-xs leading-6">{{ singleFileText }}</pre>
          </div>

          <div v-else-if="singleFilePreviewType === 'text'" class="max-h-[70vh] overflow-auto rounded-xl border border-border/80 bg-muted/30 p-4">
            <p v-if="singleFileTextLoading" class="py-8 text-center text-xs text-muted-foreground">正在加载文本预览…</p>
            <pre v-else class="whitespace-pre-wrap break-words font-mono text-xs leading-6">{{ singleFileText }}</pre>
          </div>

          <div v-else class="my-auto flex flex-col items-center justify-center gap-3 rounded-xl border border-dashed border-border/80 bg-muted/25 py-16 text-center">
            <CloudIllustration kind="unsupported" class="size-20" />
            <p class="text-sm text-muted-foreground">
              {{ meta.allowDownload ? '该文件格式暂不支持在线预览，点击右上角按钮即可安全下载。' : '该文件格式暂不支持在线预览，且分享者已关闭下载权限。' }}
            </p>
          </div>
        </div>
      </div>
    </main>

    <!-- 文件夹内文件预览弹窗（复用公共预览视图壳层 PreviewModalShell） -->
    <PreviewModalShell
      :open="!!previewTarget"
      :title="previewTarget?.name || ''"
      :kind-label="previewKindText"
      :size-text="previewTarget ? formatSize(previewTarget.size) : ''"
      :dark-canvas="previewKind === 'video'"
      :floating-header="previewKind === 'video' || previewKind === 'image'"
      :can-prev="canPreviewPrev"
      :can-next="canPreviewNext"
      :allow-download="Boolean(meta?.allowDownload && previewTarget?.nodeId)"
      @close="previewTarget = null"
      @prev="goPreviewPrev"
      @next="goPreviewNext"
      @download="previewTarget?.nodeId && downloadFile(previewTarget.nodeId)"
    >
      <template v-if="previewTarget && previewDriveNode">
        <ImagePreviewer
          v-if="previewKind === 'image'"
          :key="`img-${previewTarget.nodeId}`"
          :node="previewDriveNode"
          :source="previewImageSource"
          :can-prev="canPreviewPrev"
          :can-next="canPreviewNext"
          @prev="goPreviewPrev"
          @next="goPreviewNext"
        />

        <div v-else-if="previewKind === 'pdf'" class="flex flex-1 min-h-0 p-3">
          <iframe
            :src="contentUrl(previewTarget.nodeId, false)"
            class="h-full min-h-0 flex-1 w-full rounded-xl border border-border/80 bg-white"
            title="PDF 预览"
          />
        </div>

        <VideoPreviewer
          v-else-if="previewKind === 'video'"
          :key="`vid-${previewTarget.nodeId}`"
          :node="previewDriveNode"
          :source="previewVideoSource"
          @download="previewTarget?.nodeId && downloadFile(previewTarget.nodeId)"
        />

        <div
          v-else-if="previewKind === 'audio'"
          class="flex flex-1 min-h-0 flex-col items-center justify-center gap-4 p-6"
        >
          <CloudIllustration kind="audio" class="size-20" />
          <p class="max-w-full truncate text-sm font-medium">{{ previewTarget.name }}</p>
          <audio
            :key="previewTarget.nodeId"
            :src="mediaUrl(previewTarget.nodeId)"
            preload="metadata"
            controls
            :controlsList="meta?.allowDownload ? undefined : 'nodownload'"
            class="w-full max-w-md"
          />
        </div>

        <div v-else-if="previewKind === 'html'" class="flex flex-1 min-h-0 flex-col gap-3 p-4">
          <div class="flex shrink-0 justify-end">
            <div class="inline-flex rounded-lg border border-border bg-muted/40 p-0.5" role="tablist" aria-label="HTML 预览模式">
              <Button type="button" size="sm" class="h-7 px-2.5 text-xs" :variant="modalHtmlMode === 'render' ? 'default' : 'ghost'" @click="modalHtmlMode = 'render'">
                <Eye :size="13" /> 效果预览
              </Button>
              <Button type="button" size="sm" class="h-7 px-2.5 text-xs" :variant="modalHtmlMode === 'source' ? 'default' : 'ghost'" @click="modalHtmlMode = 'source'">
                <Code2 :size="13" /> 源码模式
              </Button>
            </div>
          </div>
          <p v-if="previewTextLoading" class="my-auto text-center text-xs text-muted-foreground">正在加载…</p>
          <iframe
            v-else-if="modalHtmlMode === 'render'"
            :srcdoc="previewText"
            sandbox="allow-scripts allow-forms allow-popups"
            referrerpolicy="no-referrer"
            title="HTML 渲染预览"
            class="flex-1 min-h-0 w-full rounded-xl border border-border/80 bg-white"
          />
          <pre v-else class="flex-1 min-h-0 overflow-auto whitespace-pre-wrap break-words rounded-xl border border-border/80 bg-muted/30 p-4 font-mono text-xs leading-6">{{ previewText }}</pre>
        </div>

        <div v-else-if="previewKind === 'text'" class="flex flex-1 min-h-0 p-4">
          <pre class="flex-1 min-h-0 overflow-auto whitespace-pre-wrap break-words rounded-xl border border-border/80 bg-muted/30 p-4 font-mono text-xs leading-6">{{ previewTextLoading ? '正在加载…' : previewText }}</pre>
        </div>

        <div v-else class="flex flex-1 min-h-0 flex-col items-center justify-center gap-3 p-6 text-center">
          <CloudIllustration kind="unsupported" class="size-20" />
          <p class="text-sm text-muted-foreground">
            {{ meta?.allowDownload ? '该文件格式暂不支持在线预览，点击下方按钮即可下载查看。' : '该文件格式暂不支持在线预览，且分享者已关闭下载权限。' }}
          </p>
          <Button v-if="meta?.allowDownload && previewTarget.nodeId" size="sm" @click="downloadFile(previewTarget.nodeId)">
            <Download :size="14" /> 下载文件
          </Button>
        </div>
      </template>
    </PreviewModalShell>
  </div>
</template>

<style scoped>
.public-share-files .file-item { cursor: pointer; }
.public-share-files .item-more-wrap { opacity: 1; }
</style>
