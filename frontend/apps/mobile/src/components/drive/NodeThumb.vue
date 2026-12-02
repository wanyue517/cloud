<script setup lang="ts">
import { computed, onActivated, onBeforeUnmount, onMounted, ref, watch } from 'vue'
import CloudIllustration from '@repo/ui/CloudIllustration.vue'
import { mobileDriveApi } from '@/api/drive'
import folderIllustration from '@/assets/illustrations/folder.svg'
import folderFilledIllustration from '@/assets/illustrations/folder-filled.svg'
import { getMobileThumbWidth, networkPrefs, networkStatus } from '@/lib/network'
import { acquireCachedNodeThumbnail, mobileThumbCache, setDefaultPersistentThumbStore, supportsFileThumbnail, thumbnailCacheKey, thumbnailIdentity } from '@/lib/thumb-cache'
import { mobileMediaCache } from '@/lib/media-cache'

setDefaultPersistentThumbStore({
  get: (key) => mobileMediaCache.get('thumb', key),
  set: (key, blob) => mobileMediaCache.set('thumb', key, blob),
  clear: () => mobileMediaCache.clearCategory('thumb'),
})

export interface ThumbNodeLike {
  id: string
  spaceId: string
  name: string
  nodeType: 'FILE' | 'FOLDER'
  mimeType?: string
  currentVersionId?: string | null
  revision?: number
  hasChildren?: boolean
}

const props = withDefaults(
  defineProps<{
    node: ThumbNodeLike
    variant?: 'list' | 'grid'
    aspectRatio?: '1:1' | '4:3' | '16:9'
    fit?: 'cover' | 'contain'
    /** 仅内存临时缓存模式（私密空间/隐藏项专用，绝不写入持久化 Cache Storage，卸载即销毁） */
    ephemeral?: boolean
    /** Public shares must not use authenticated thumbnail caches or endpoints. */
    publicShare?: boolean
    loadPublicThumbnail?: (width: number) => Promise<Blob>
  }>(),
  {
    variant: 'list',
    aspectRatio: '1:1',
    fit: 'cover',
    ephemeral: false,
    publicShare: false,
  },
)

const rootEl = ref<HTMLElement | null>(null)
const thumbUrl = ref<string | null>(null)
const imageReady = ref(false)
const fromCache = ref(false)
let lease: ReturnType<typeof mobileThumbCache.acquire> = null
const identity = computed(() => JSON.stringify([thumbnailIdentity(props.node), props.ephemeral, props.publicShare, props.node.nodeType]))
function releaseDisplayed() {
  lease?.release()
  lease = null
  revokeEphemeralUrl()
}
function showCached() {
  if (props.publicShare || props.ephemeral || !supportsFileThumbnail(props.node)) return false
  const cached = acquireCachedNodeThumbnail(props.node, getMobileThumbWidth(networkPrefs, networkStatus))
  if (!cached) return false
  releaseDisplayed()
  lease = cached
  // Cache hits are visible on the first render: no fade, no skeleton, no IO wait.
  fromCache.value = true
  imageReady.value = true
  thumbUrl.value = cached.url
  return true
}
function showNew(url: string) {
  fromCache.value = false
  imageReady.value = false
  thumbUrl.value = url
}
const visible = ref(false)
let observer: IntersectionObserver | null = null
let ephemeralObjectUrl: string | null = null
let thumbnailRetry: ReturnType<typeof setTimeout> | undefined
let thumbnailAttempts = 0
let disposed = false
let loadSequence = 0

async function fetchThumbnail(width: number, node = { ...props.node }, requestedIdentity = identity.value) {
  let blob: Blob | null
  try {
    blob = await mobileDriveApi.thumbnail(node.spaceId, node.id, width, node.currentVersionId ?? undefined)
  } catch (error) {
    // Busy, gateway timeout and network failures are temporary; retry with progressive backoff + jitter
    // so a full screen of large photos staggers retries instead of thundering-herding together.
    const status = (error as { httpStatus?: number })?.httpStatus
    const retryable = !status || status === 429 || status === 502 || status === 503 || status === 504
    if (retryable && !disposed && requestedIdentity === identity.value && ++thumbnailAttempts <= 5) {
      const delays = [1500, 3000, 5000, 8000, 12000]
      const baseDelay = delays[Math.min(thumbnailAttempts - 1, delays.length - 1)] ?? 5000
      const jitter = Math.round(Math.random() * 600)
      clearTimeout(thumbnailRetry)
      thumbnailRetry = setTimeout(() => { void loadThumb() }, baseDelay + jitter)
    }
    return null
  }
  // An ordinary coalesced request can finish after its first caller unmounts.
  // Its cache key is immutable; private/ephemeral results are never shared.
  if (blob && blob.size === 0 && !disposed && requestedIdentity === identity.value && ++thumbnailAttempts < 10) {
    clearTimeout(thumbnailRetry)
    thumbnailRetry = setTimeout(() => { void loadThumb() }, 3000)
  }
  return blob
}

function revokeEphemeralUrl() {
  if (ephemeralObjectUrl) {
    URL.revokeObjectURL(ephemeralObjectUrl)
    ephemeralObjectUrl = null
  }
}

const canThumb = computed(() => (!props.publicShare || !!props.loadPublicThumbnail) && supportsFileThumbnail(props.node))

const isVideo = computed(() => {
  if (props.node.nodeType !== 'FILE') return false
  const mime = (props.node.mimeType || '').toLowerCase()
  const ext = props.node.name.includes('.') ? props.node.name.split('.').pop()?.toLowerCase() || '' : ''
  return mime.startsWith('video/') || ['mp4', 'webm', 'mov', 'mkv', 'avi', 'm4v', 'flv', 'wmv', 'ogv'].includes(ext)
})

const iconMeta = computed(() => {
  if (props.node.nodeType === 'FOLDER') {
    return { badge: '' }
  }
  const mime = (props.node.mimeType || '').toLowerCase()
  const ext = props.node.name.includes('.') ? props.node.name.split('.').pop()?.toLowerCase() || '' : ''

  if (mime.startsWith('image/')) {
    return { badge: '图片' }
  }
  if (mime.startsWith('video/') || isVideo.value) {
    return { badge: '视频' }
  }
  if (mime.startsWith('audio/')) {
    return { badge: '音频' }
  }
  if (mime === 'application/pdf' || ext === 'pdf') {
    return { badge: 'PDF' }
  }
  if (['xls', 'xlsx', 'csv'].includes(ext) || mime.includes('spreadsheet')) {
    return { badge: '表格' }
  }
  if (['zip', 'tar', 'gz', 'tgz', 'rar', '7z'].includes(ext) || mime.includes('zip') || mime.includes('archive')) {
    return { badge: '压缩' }
  }
  if (
    ['ts', 'tsx', 'js', 'jsx', 'vue', 'java', 'py', 'go', 'rs', 'json', 'yml', 'yaml', 'md', 'html', 'css', 'sql', 'sh'].includes(ext) ||
    mime.startsWith('text/')
  ) {
    return { badge: ext ? ext.toUpperCase().slice(0, 4) : '文本' }
  }
  if (['doc', 'docx'].includes(ext)) {
    return { badge: 'DOC' }
  }
  if (['ppt', 'pptx'].includes(ext)) {
    return { badge: 'PPT' }
  }
  return { badge: ext ? ext.toUpperCase().slice(0, 4) : '文件' }
})

async function loadThumb() {
  if (!canThumb.value || !visible.value) return
  const sequence = ++loadSequence
  const width = getMobileThumbWidth(networkPrefs, networkStatus)
  if (props.ephemeral || props.publicShare) {
    try {
      const blob = props.publicShare ? await props.loadPublicThumbnail?.(width) : await fetchThumbnail(width)
      if (!disposed && sequence === loadSequence && blob && blob.size > 0) {
        revokeEphemeralUrl()
        ephemeralObjectUrl = URL.createObjectURL(blob)
        showNew(ephemeralObjectUrl)
      }
    } catch {
      // ignore missing thumbnail
    }
    return
  }
  if (thumbUrl.value || showCached()) return
  const node = { ...props.node }
  const requestedIdentity = identity.value
  const key = thumbnailCacheKey(node, width)
  const url = await mobileThumbCache.getOrFetch(key, () => fetchThumbnail(width, node, requestedIdentity))
  if (disposed || sequence !== loadSequence || !url) return
  const acquired = mobileThumbCache.acquire(key)
  if (!acquired) return
  releaseDisplayed()
  lease = acquired
  showNew(acquired.url)
}

// Restore cached bytes synchronously during setup, before the first DOM render.
showCached()
const unsubscribeClear = mobileThumbCache.onClear(() => {
  if (props.ephemeral || props.publicShare) return
  loadSequence++
  clearTimeout(thumbnailRetry)
  releaseDisplayed()
  thumbUrl.value = null
  imageReady.value = false
  fromCache.value = false
})

onMounted(() => {
  if (!canThumb.value) return
  if (thumbUrl.value) { visible.value = true; return }
  if (typeof IntersectionObserver !== 'undefined' && rootEl.value) {
    observer = new IntersectionObserver(
      entries => {
        if (entries.some(e => e.isIntersecting)) {
          visible.value = true
          observer?.disconnect()
          observer = null
          void loadThumb()
        }
      },
      { rootMargin: '160px' },
    )
    observer.observe(rootEl.value)
  } else {
    visible.value = true
    void loadThumb()
  }
})

onActivated(() => {
  if (!thumbUrl.value && visible.value && canThumb.value) void loadThumb()
})

watch(
  identity,
  () => {
    loadSequence++
    clearTimeout(thumbnailRetry)
    thumbnailAttempts = 0
    releaseDisplayed()
    thumbUrl.value = null
    imageReady.value = false
    fromCache.value = false
    if (showCached()) return
    if (visible.value && canThumb.value) {
      void loadThumb()
    }
  },
)

onBeforeUnmount(() => {
  disposed = true
  clearTimeout(thumbnailRetry)
  observer?.disconnect()
  observer = null
  unsubscribeClear()
  releaseDisplayed()
})
</script>

<template>
  <div
    ref="rootEl"
    class="relative flex items-center justify-center shrink-0 select-none"
    :style="props.variant === 'grid' ? { aspectRatio: props.aspectRatio.replace(':', '/') } : undefined"
    :class="[
      props.variant === 'grid' ? 'w-full min-w-0 overflow-hidden' : 'h-10 w-10',
      props.node.nodeType === 'FOLDER' ? 'overflow-visible rounded-none' : props.variant === 'grid' ? 'overflow-hidden rounded-xl' : 'overflow-hidden rounded-md',
      thumbUrl ? 'bg-muted' : 'bg-transparent',
    ]"
  >
    <img
      v-if="props.node.nodeType === 'FOLDER'"
      :src="props.node.hasChildren ? folderFilledIllustration : folderIllustration"
      alt="" aria-hidden="true" draggable="false"
      class="absolute inset-0 m-auto object-contain pointer-events-none select-none"
      :class="props.variant === 'grid' ? 'h-[94%] w-[94%]' : 'h-full w-full'"
    />
    <img
      v-else-if="thumbUrl"
      :src="thumbUrl"
      :alt="props.node.name"
      class="absolute inset-0 h-full w-full pointer-events-none select-none"
      draggable="false"
      :class="[props.fit === 'contain' ? 'object-contain' : 'object-cover', { 'opacity-0': !imageReady, 'transition-opacity duration-150': !fromCache }]"
      @load="imageReady = true"
      loading="eager"
      @error="releaseDisplayed(); thumbUrl = null; imageReady = false"
    />
    <CloudIllustration v-else :name="props.node.name" :mime-type="props.node.mimeType" :class="props.variant === 'grid' ? 'h-[76%] w-[76%]' : 'h-full w-full'" />

    <span v-if="thumbUrl && !imageReady && !fromCache" class="absolute inset-0 bg-muted" aria-hidden="true" />
    <!-- 视频缩略图播放角标 -->
    <span
      v-if="thumbUrl && isVideo"
      class="pointer-events-none absolute inset-0 flex items-center justify-center bg-black/20"
    >
      <span
        class="flex items-center justify-center rounded-full bg-black/60 text-white"
        :class="props.variant === 'grid' ? 'h-8 w-8' : 'h-5 w-5'"
      >
        <svg
          :width="props.variant === 'grid' ? 14 : 10"
          :height="props.variant === 'grid' ? 14 : 10"
          viewBox="0 0 16 16" fill="currentColor" class="shrink-0 text-white" aria-hidden="true"
        >
          <!-- Triangle's visual center of mass sits at (8, 8). -->
          <path d="M5 3 14 8 5 13Z" />
        </svg>
      </span>
    </span>

    <span
      v-if="props.variant === 'grid' && iconMeta.badge && !thumbUrl"
      class="absolute top-1.5 left-1.5 rounded bg-background/85 px-1.5 py-0.5 text-[12px] font-medium text-foreground shadow-xs"
    >
      {{ iconMeta.badge }}
    </span>
  </div>
</template>
