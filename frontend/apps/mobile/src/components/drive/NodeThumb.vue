<script lang="ts">
const thumbVisibilityCallbacks = new WeakMap<Element, () => void>()
let sharedThumbObserver: IntersectionObserver | null = null

function getSharedThumbObserver(): IntersectionObserver | null {
  if (typeof IntersectionObserver === 'undefined') return null
  if (!sharedThumbObserver) {
    sharedThumbObserver = new IntersectionObserver(
      (entries) => {
        for (const entry of entries) {
          if (!entry.isIntersecting) continue
          const cb = thumbVisibilityCallbacks.get(entry.target)
          if (cb) {
            thumbVisibilityCallbacks.delete(entry.target)
            sharedThumbObserver?.unobserve(entry.target)
            cb()
          }
        }
      },
      { rootMargin: '160px' },
    )
  }
  return sharedThumbObserver
}
</script>

<script setup lang="ts">
import { computed, onActivated, onBeforeUnmount, onMounted, ref, watch } from 'vue'
import CloudIllustration from '@repo/ui/CloudIllustration.vue'
import { mobileDriveApi } from '@/api/drive'
import folderIllustration from '@/assets/illustrations/folder.svg'
import folderFilledIllustration from '@/assets/illustrations/folder-filled.svg'
import { getMobileThumbWidth, networkPrefs, networkStatus } from '@/lib/network'
import { acquireCachedNodeThumbnail, mobileThumbCache, privateThumbCache, supportsFileThumbnail, thumbnailCacheKey, thumbnailIdentity } from '@/lib/thumb-cache'

export interface ThumbNodeLike {
  id: string
  spaceId: string
  name: string
  nodeType: 'FILE' | 'FOLDER'
  mimeType?: string
  currentVersionId?: string | null
  revision?: number
  hasChildren?: boolean
  hasContent?: boolean
  livePhoto?: boolean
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
  if (props.publicShare || !supportsFileThumbnail(props.node)) return false
  const cached = acquireCachedNodeThumbnail(props.node, getMobileThumbWidth(networkPrefs, networkStatus), props.ephemeral)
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
  if (props.node.nodeType !== 'FILE' || props.node.livePhoto) return false
  const mime = (props.node.mimeType || '').toLowerCase()
  const ext = props.node.name.includes('.') ? props.node.name.split('.').pop()?.toLowerCase() || '' : ''
  return mime.startsWith('video/') || ['mp4', 'webm', 'mov', 'mkv', 'avi', 'm4v', 'flv', 'wmv', 'ogv'].includes(ext)
})

async function loadThumb() {
  if (!canThumb.value || !visible.value) return
  const sequence = ++loadSequence
  const width = getMobileThumbWidth(networkPrefs, networkStatus)
  if (props.publicShare) {
    try {
      const blob = await props.loadPublicThumbnail?.(width)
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
  const cache = props.ephemeral ? privateThumbCache : mobileThumbCache
  const url = await cache.getOrFetch(key, () => fetchThumbnail(width, node, requestedIdentity))
  if (disposed || sequence !== loadSequence || !url) return
  const acquired = cache.acquire(key)
  if (!acquired) return
  releaseDisplayed()
  lease = acquired
  showNew(acquired.url)
}

// Restore cached bytes synchronously during setup, before the first DOM render.
showCached()
const onCacheClear = () => {
  loadSequence++
  clearTimeout(thumbnailRetry)
  releaseDisplayed()
  thumbUrl.value = null
  imageReady.value = false
  fromCache.value = false
}
const unsubscribeClear = props.publicShare
  ? () => {}
  : (props.ephemeral ? privateThumbCache : mobileThumbCache).onClear(onCacheClear)

onMounted(() => {
  if (!canThumb.value) return
  if (thumbUrl.value) { visible.value = true; return }
  const shared = getSharedThumbObserver()
  if (shared && rootEl.value) {
    thumbVisibilityCallbacks.set(rootEl.value, () => {
      visible.value = true
      void loadThumb()
    })
    shared.observe(rootEl.value)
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
  if (rootEl.value) {
    thumbVisibilityCallbacks.delete(rootEl.value)
    sharedThumbObserver?.unobserve(rootEl.value)
  }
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
      { 'm-file-placeholder': props.variant === 'grid' && props.aspectRatio === '1:1' && props.node.nodeType !== 'FOLDER' && !thumbUrl },
    ]"
  >
    <img
      v-if="props.node.nodeType === 'FOLDER'"
      :src="(props.node.hasContent ?? props.node.hasChildren) ? folderFilledIllustration : folderIllustration"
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
      decoding="async"
      @error="releaseDisplayed(); thumbUrl = null; imageReady = false"
    />
    <CloudIllustration
      v-else
      :name="props.node.name"
      :mime-type="props.node.mimeType"
      :live-photo="props.node.livePhoto"
      :variant="props.variant === 'grid' && props.aspectRatio !== '1:1' ? 'card' : 'icon'"
      :class="props.variant === 'grid' && props.aspectRatio === '1:1' ? 'h-[62%] w-[62%]' : 'h-full w-full'"
    />

    <span v-if="thumbUrl && !imageReady && !fromCache" class="absolute inset-0 bg-muted" aria-hidden="true" />
    <!-- 网格媒体缩略图底部轻渐变与类型图标（参考图样式） -->
    <span
      v-if="props.variant === 'grid' && thumbUrl && imageReady"
      class="pointer-events-none absolute inset-x-0 bottom-0 h-8 bg-gradient-to-t from-black/55 via-black/20 to-transparent"
      aria-hidden="true"
    />
    <span
      v-if="props.variant === 'grid' && thumbUrl && imageReady"
      class="pointer-events-none absolute bottom-1.5 left-1.5 inline-flex items-center gap-1 text-white drop-shadow-xs"
      aria-hidden="true"
    >
      <svg v-if="props.node.livePhoto" width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round">
        <circle cx="12" cy="12" r="9" stroke-dasharray="2.4 2.8" />
        <circle cx="12" cy="12" r="5" />
        <circle cx="12" cy="12" r="1.8" fill="currentColor" stroke="none" />
      </svg>
      <svg v-else-if="isVideo" width="13" height="13" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round">
        <rect x="2" y="6" width="14" height="12" rx="2.5" />
        <path d="m16 10 5-3v10l-5-3Z" />
      </svg>
      <svg v-else width="13" height="13" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.1" stroke-linecap="round" stroke-linejoin="round">
        <rect x="3" y="3" width="18" height="18" rx="3" />
        <circle cx="9" cy="9" r="1.5" />
        <path d="m21 15-4.5-4.5L7 20" />
      </svg>
    </span>
    <!-- 列表模式视频播放角标 -->
    <span
      v-if="props.variant !== 'grid' && thumbUrl && isVideo"
      class="pointer-events-none absolute inset-0 flex items-center justify-center bg-black/20"
    >
      <span class="flex h-5 w-5 items-center justify-center rounded-full bg-black/60 text-white">
        <svg width="10" height="10" viewBox="0 0 16 16" fill="currentColor" class="shrink-0 text-white" aria-hidden="true">
          <path d="M5 3 14 8 5 13Z" />
        </svg>
      </span>
    </span>
  </div>
</template>
