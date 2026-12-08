<script setup lang="ts">
import { computed, defineAsyncComponent, nextTick, onBeforeUnmount, ref, shallowReactive, watch } from 'vue'
import { showConfirmDialog, showToast } from '@/lib/feedback'
import { formatBytes } from '@repo/drive-core/format'
import { networkPrefs, networkStatus, shouldWarnVideoOnNetwork } from '@/lib/network'
import { openNativeVideoPlayer, supportsNativeVideoPlayer } from '@/native/video-player'
import {
  ArrowLeft,
  Image as ImageIcon,
  Download,
  Info,
  Loader2,
  MoreHorizontal,
  RotateCcw,
  RotateCw,
  Share2,
  Star,
  ZoomIn,
} from '@lucide/vue'
import { normalizeErrorMessage } from '@repo/drive-core/errors'
import { previewKindLabel, resolvePreviewKind } from '@repo/drive-core/preview-registry'
import { mobileDriveApi, type DriveNode } from '@/api/drive'
import { downloadNode } from '@/lib/download-node'
import PreviewLoading from '@/components/ios/PreviewLoading.vue'
import PreviewLoadError from '@/components/ios/PreviewLoadError.vue'
import { useOverlayLock } from '@/lib/overlay'
import { syncNativeStatusBar } from '@/native/lifecycle'
import { isDarkTheme } from '@/lib/theme-sync'
import {
  MEDIA_PAGE_GAP,
  mediaDragAxis,
  mediaPageTarget,
  pageDragOffset,
  dismissDragOffset,
  mediaSettleDuration,
  smoothMediaVelocity,
  shouldDismissMedia,
  type MediaDragAxis,
} from '@/lib/media-swipe'
import MobileImagePreviewer from './MobileImagePreviewer.vue'
import MobileVideoPreviewer from './MobileVideoPreviewer.vue'
import MobileUnsupportedPreviewer from './MobileUnsupportedPreviewer.vue'

// 重型文档渲染依赖（markdown-it / KaTeX / highlight.js / mermaid / pdfjs）按需懒加载
const MobileMarkdownPreviewer = defineAsyncComponent({
  loader: () => import('./MobileMarkdownPreviewer.vue'),
  loadingComponent: PreviewLoading,
  errorComponent: PreviewLoadError,
  delay: 0,
  timeout: 30000,
})
const MobileTextCodePreviewer = defineAsyncComponent({
  loader: () => import('./MobileTextCodePreviewer.vue'),
  loadingComponent: PreviewLoading,
  errorComponent: PreviewLoadError,
  delay: 0,
  timeout: 30000,
})
const MobilePdfPreviewer = defineAsyncComponent({
  loader: () => import('./MobilePdfPreviewer.vue'),
  loadingComponent: PreviewLoading,
  errorComponent: PreviewLoadError,
  delay: 0,
  timeout: 30000,
})
const MobileOfficePreviewer = defineAsyncComponent({
  loader: () => import('./MobileOfficePreviewer.vue'),
  loadingComponent: PreviewLoading,
  errorComponent: PreviewLoadError,
  delay: 0,
  timeout: 30000,
})
const MobileExcelPreviewer = defineAsyncComponent({
  loader: () => import('./MobileExcelPreviewer.vue'),
  loadingComponent: PreviewLoading,
  errorComponent: PreviewLoadError,
  delay: 0,
  timeout: 30000,
})
const MobileAudioPreviewer = defineAsyncComponent({
  loader: () => import('./MobileAudioPreviewer.vue'),
  loadingComponent: PreviewLoading,
  errorComponent: PreviewLoadError,
  delay: 0,
  timeout: 30000,
})
const MobileArchivePreviewer = defineAsyncComponent({
  loader: () => import('./MobileArchivePreviewer.vue'),
  loadingComponent: PreviewLoading,
  errorComponent: PreviewLoadError,
  delay: 0,
  timeout: 30000,
})

const props = withDefaults(
  defineProps<{
    open: boolean
    node: DriveNode | null
    siblings?: DriveNode[]
    versionId?: string
    favorite?: boolean
    favoriteBusy?: boolean
    privateMode?: boolean
    allowCrossSpaceImages?: boolean
  }>(),
  {
    siblings: () => [],
    versionId: undefined,
    favorite: false,
  },
)

const emit = defineEmits<{
  close: []
  select: [node: DriveNode]
  share: [node: DriveNode]
  'toggle-favorite': [node: DriveNode]
  detail: [node: DriveNode]
  more: [node: DriveNode]
}>()

const chromeVisible = ref(true)
const downloading = ref(false)

const imageViewers = shallowReactive(new Map<string, InstanceType<typeof MobileImagePreviewer>>())
function setImageViewer(key: string, instance: unknown) {
  if (instance) imageViewers.set(key, instance as InstanceType<typeof MobileImagePreviewer>)
  else imageViewers.delete(key)
}

const videoViewers = shallowReactive(new Map<string, InstanceType<typeof MobileVideoPreviewer>>())
function setVideoViewer(key: string, instance: unknown) {
  if (instance) videoViewers.set(key, instance as InstanceType<typeof MobileVideoPreviewer>)
  else videoViewers.delete(key)
}

const previewKind = computed(() =>
  props.node ? resolvePreviewKind(props.node.name, props.node.mimeType) : 'unsupported',
)
const nativeVideoAvailable = supportsNativeVideoPlayer()
// iOS App 端点击视频直接拉起原生 AVPlayer，不渲染 WebView 预览壳与任何自定义加载器/状态页
const directNativeVideo = computed(() => nativeVideoAvailable && props.open && Boolean(props.node) && previewKind.value === 'video')
useOverlayLock(computed(() => props.open && !directNativeVideo.value))
const isMedia = computed(() => previewKind.value === 'image' || previewKind.value === 'video')

let directNativeSeq = 0
function resolveDirectVideoMime(name: string, mimeType?: string | null, assetType?: string): string {
  if (assetType === 'VIDEO_MP4') return 'video/mp4'
  if (assetType === 'VIDEO_HLS') return 'application/vnd.apple.mpegurl'
  const clean = mimeType?.split(';')[0]?.trim().toLowerCase()
  if (clean && clean !== 'application/octet-stream') return clean
  const ext = name.toLowerCase().split('.').pop() ?? ''
  if (ext === 'mov') return 'video/quicktime'
  if (ext === 'mp4' || ext === 'm4v') return 'video/mp4'
  if (ext === 'webm') return 'video/webm'
  if (ext === 'mkv') return 'video/x-matroska'
  return 'video/mp4'
}

async function launchDirectNativeVideo(node: DriveNode, versionId?: string) {
  const seq = ++directNativeSeq
  if (!networkStatus.online) {
    showToast('当前无网络连接，请检查网络后重试')
    emit('close')
    return
  }
  if (shouldWarnVideoOnNetwork(networkPrefs, networkStatus)) {
    try {
      await showConfirmDialog({
        title: '当前处于移动网络',
        message: `该视频大小为 ${formatBytes(node.size)}，继续播放将消耗移动流量。`,
        confirmButtonText: '继续播放',
        cancelButtonText: '取消',
      })
    } catch {
      if (seq === directNativeSeq) emit('close')
      return
    }
    if (seq !== directNativeSeq) return
  }
  try {
    const resolvedVersionId = versionId ?? node.currentVersionId ?? undefined
    const [ticket, saved] = await Promise.all([
      mobileDriveApi.streamTicket(node.spaceId, node.id, {
        versionId: resolvedVersionId,
        assetType: 'ORIGINAL',
        forceProxy: false,
        quality: 'AUTO',
      }),
      mobileDriveApi.getProgress(node.spaceId, node.id).catch(() => null),
    ])
    if (seq !== directNativeSeq) return

    let originalUrl: string | undefined
    let originalMimeType: string | undefined
    if (ticket.assetType === 'VIDEO_MP4') {
      const origTicket = await mobileDriveApi
        .streamTicket(node.spaceId, node.id, {
          versionId: resolvedVersionId,
          assetType: 'ORIGINAL',
          forceProxy: false,
          quality: 'ORIGINAL',
        })
        .catch(() => null)
      if (seq !== directNativeSeq) return
      if (origTicket?.streamUrl && origTicket.streamUrl !== ticket.streamUrl) {
        originalUrl = origTicket.streamUrl
        originalMimeType = resolveDirectVideoMime(node.name, node.mimeType, 'ORIGINAL')
      }
    }

    const resumePosition =
      saved && saved.progressType === 'VIDEO' && Number.isFinite(saved.positionValue) && saved.positionValue >= 5
        ? saved.positionValue
        : 0

    const result = await openNativeVideoPlayer({
      url: ticket.streamUrl,
      title: node.name,
      mimeType: resolveDirectVideoMime(node.name, node.mimeType, ticket.assetType),
      resumePosition,
      playbackRate: 1,
      originalUrl,
      originalMimeType,
    })
    if (seq !== directNativeSeq) return
    if (result.currentTime >= 1) {
      const nextPos = result.ended ? 0 : result.currentTime
      void mobileDriveApi.saveProgress(node.spaceId, node.id, 'VIDEO', nextPos).catch(() => undefined)
    }
    if (result.failed && result.error?.trim()) {
      showToast(result.error.trim())
    }
  } catch (err) {
    if (seq !== directNativeSeq) return
    showToast(normalizeErrorMessage(err, '视频加载失败，请检查网络后重试'))
  } finally {
    if (seq === directNativeSeq && props.open) {
      emit('close')
    }
  }
}

watch(
  () => [directNativeVideo.value, props.node?.spaceId, props.node?.id, props.versionId ?? props.node?.currentVersionId] as const,
  ([isDirect]) => {
    if (isDirect && props.node) {
      void launchDirectNativeVideo(props.node, props.versionId)
    } else {
      directNativeSeq += 1
    }
  },
  { immediate: true },
)

function mediaKindOf(node?: DriveNode | null): 'image' | 'video' | '' {
  if (!node || node.nodeType !== 'FILE') return ''
  const kind = resolvePreviewKind(node.name, node.mimeType)
  return kind === 'image' || kind === 'video' ? kind : ''
}

// Historical revisions remain isolated; normal browsing unifies adjacent photos and videos into one continuous stream.
const mediaSiblings = computed(() =>
  props.versionId || !isMedia.value
    ? []
    : props.siblings.filter((n) => mediaKindOf(n) !== ''),
)
const currentMediaIndex = computed(() =>
  mediaSiblings.value.findIndex((n) => n.id === props.node?.id && n.spaceId === props.node?.spaceId),
)
const activeTrackIndex = computed(() => (currentMediaIndex.value >= 0 ? currentMediaIndex.value : 0))
const prevMedia = computed(() => (currentMediaIndex.value > 0 ? mediaSiblings.value[currentMediaIndex.value - 1] : undefined))
const nextMedia = computed(() => (currentMediaIndex.value >= 0 ? mediaSiblings.value[currentMediaIndex.value + 1] : undefined))
const imageNeighbors = computed(() =>
  [prevMedia.value, nextMedia.value].filter((n): n is DriveNode => mediaKindOf(n) === 'image'),
)
const counterText = computed(() =>
  currentMediaIndex.value >= 0 && mediaSiblings.value.length > 1
    ? `${currentMediaIndex.value + 1} / ${mediaSiblings.value.length}`
    : previewKindLabel(previewKind.value),
)

const mediaKey = (node?: DriveNode | null) =>
  node ? JSON.stringify([node.spaceId, node.id, node.currentVersionId ?? node.revision, node.hidden]) : ''
const mediaPageKey = (node?: DriveNode | null) =>
  JSON.stringify([mediaKey(node), props.versionId ?? '', Boolean(props.privateMode)])

const imagePreviewer = computed(() => imageViewers.get(mediaPageKey(props.node)))
const videoPreviewer = computed(() => videoViewers.get(mediaPageKey(props.node)))

interface MediaSlide {
  node: DriveNode
  kind: 'image' | 'video'
  index: number
  key: string
  allowed: boolean
}

// Unified 3-slot monotonic virtual carousel ([idx-1, idx, idx+1]):
// Every image and video keeps its exact DOM node and absolute monotonic offset across swipes,
// so neither track nor visible slide ever resets transforms when selection commits (zero flicker).
const mediaSlides = computed<MediaSlide[]>(() => {
  if (!isMedia.value || !props.node) return []
  const current = props.node
  if (currentMediaIndex.value < 0) {
    return [{
      node: current,
      kind: previewKind.value as 'image' | 'video',
      index: 0,
      key: mediaPageKey(current),
      allowed: true,
    }]
  }
  const idx = currentMediaIndex.value
  const list: MediaSlide[] = []
  for (let i = Math.max(0, idx - 1); i <= Math.min(mediaSiblings.value.length - 1, idx + 1); i++) {
    const node = mediaSiblings.value[i]!
    const kind = mediaKindOf(node)
    if (!kind) continue
    const isCurrent = i === idx
    const allowed = isCurrent || (
      !props.versionId &&
      (props.privateMode
        ? node.spaceId === current.spaceId || Boolean(props.allowCrossSpaceImages)
        : !current.hidden && !node.hidden && (node.spaceId === current.spaceId || Boolean(props.allowCrossSpaceImages)))
    )
    list.push({
      node,
      kind,
      index: i,
      key: mediaPageKey(node),
      allowed,
    })
  }
  return list
})

const shellRef = ref<HTMLElement | null>(null)
const headerRef = ref<HTMLElement | null>(null)
const footerRef = ref<HTMLElement | null>(null)
const stage = ref<HTMLElement | null>(null)
const dismissLayerRef = ref<HTMLElement | null>(null)
const trackRef = ref<HTMLElement | null>(null)

const stageWidth = ref(typeof window !== 'undefined' ? window.innerWidth : 375)
const stride = computed(() => stageWidth.value + MEDIA_PAGE_GAP)

const settling = ref(false)
const dismissing = ref(false)
const dismissActive = ref(false)
const dismissFinished = ref(false)

let dragX = 0
let dragY = 0
let dragHeight = typeof window !== 'undefined' ? window.innerHeight : 667
let settledTrackIndex = 0
let settlingTarget: DriveNode | undefined
let settlingTargetIndex = 0
let resizeObserver: ResizeObserver | undefined
let touch: {
  id: number
  x: number
  y: number
  lockX: number
  lockY: number
  baseOffsetX: number
  lastX: number
  lastY: number
  lastAt: number
  vx: number
  vy: number
  axis: MediaDragAxis
  width: number
  height: number
} | undefined
let animation: ReturnType<typeof setTimeout> | undefined
let finishAnimation: (() => void) | undefined
let suppressClickUntil = 0

function trackOffsetForIndex(index: number) {
  return -index * stride.value
}

function applyHorizontalTrack(absoluteX: number, durationMs = 0) {
  const track = trackRef.value
  if (!track || !isMedia.value) return
  track.style.transition = durationMs > 0 ? `transform ${durationMs}ms cubic-bezier(.22,1,.36,1)` : 'none'
  track.style.transform = `translate3d(${absoluteX}px, 0px, 0)`
}

function applyDismissLayer(y: number, durationMs = 0, forceAlpha?: number) {
  dragY = y
  const progress = forceAlpha !== undefined
    ? forceAlpha
    : Math.min(1, (Math.max(0, y) / Math.max(1, dragHeight)) * 1.35)
  const layer = dismissLayerRef.value
  if (layer && isMedia.value) {
    layer.style.transition = durationMs > 0 ? `transform ${durationMs}ms cubic-bezier(.22,1,.36,1)` : 'none'
    const scale = progress > 0 ? 1 - progress * 0.12 : 1
    layer.style.transform = y !== 0 || scale !== 1
      ? `translate3d(0px, ${y}px, 0) scale(${scale})`
      : 'translate3d(0px, 0px, 0)'
  }
  const shell = shellRef.value
  const canFadeBackdrop = previewKind.value === 'image' && !props.privateMode && !props.node?.hidden
  if (shell && canFadeBackdrop) {
    if (progress > 0 || durationMs > 0) {
      shell.style.transition = durationMs > 0 ? `background-color ${durationMs}ms ease-out` : 'none'
      shell.style.backgroundColor = `rgba(0,0,0,${1 - progress})`
    } else {
      shell.style.transition = ''
      shell.style.backgroundColor = ''
    }
  }
  const fadingChrome = progress > 0 || (durationMs > 0 && (dismissActive.value || dismissing.value))
  for (const el of [headerRef.value, footerRef.value]) {
    if (!el) continue
    if (fadingChrome) {
      el.style.transition = durationMs > 0 ? `opacity ${durationMs}ms ease-out` : 'none'
      el.style.opacity = chromeVisible.value ? String(1 - progress) : '0'
      el.style.pointerEvents = 'none'
    } else {
      el.style.transition = ''
      el.style.opacity = ''
      el.style.pointerEvents = ''
    }
  }
}

function currentTrackX(): number {
  const track = trackRef.value
  if (!track || typeof getComputedStyle === 'undefined') return trackOffsetForIndex(activeTrackIndex.value) + dragX
  const transform = getComputedStyle(track).transform
  if (!transform || transform === 'none') return 0
  const match = transform.match(/matrix\(([^)]+)\)/)
  if (match) {
    const tx = Number(match[1]!.split(',')[4])
    if (Number.isFinite(tx)) return tx
  }
  const match3d = transform.match(/matrix3d\(([^)]+)\)/)
  if (match3d) {
    const tx = Number(match3d[1]!.split(',')[12])
    if (Number.isFinite(tx)) return tx
  }
  return trackOffsetForIndex(activeTrackIndex.value) + dragX
}

function syncTrackToActive(force = false) {
  if (!isMedia.value) {
    const track = trackRef.value
    if (track) {
      track.style.transition = ''
      track.style.transform = ''
    }
    return
  }
  const idx = activeTrackIndex.value
  if (!force && settledTrackIndex === idx && Math.abs(dragX) < 0.5) {
    // Track is already parked at the exact monotonic coordinate — only ensure transition is cleared.
    if (trackRef.value) trackRef.value.style.transition = 'none'
    return
  }
  settledTrackIndex = idx
  dragX = 0
  applyHorizontalTrack(trackOffsetForIndex(idx), 0)
}

function resetPager(forceTrackSync = false) {
  clearTimeout(animation)
  animation = undefined
  finishAnimation = undefined
  settlingTarget = undefined
  touch = undefined
  settling.value = false
  dismissing.value = false
  dismissActive.value = false
  dismissFinished.value = false
  dragX = 0
  dragY = 0
  const layer = dismissLayerRef.value
  if (layer) {
    layer.style.transition = 'none'
    layer.style.transform = isMedia.value ? 'translate3d(0px, 0px, 0)' : ''
  }
  const shell = shellRef.value
  if (shell) {
    shell.style.transition = ''
    shell.style.backgroundColor = ''
  }
  for (const el of [headerRef.value, footerRef.value]) {
    if (!el) continue
    el.style.transition = ''
    el.style.opacity = ''
    el.style.pointerEvents = ''
  }
  syncTrackToActive(forceTrackSync)
}

watch([stage, trackRef], ([el]) => {
  resizeObserver?.disconnect()
  resizeObserver = undefined
  if (!el) return
  if (el.clientWidth > 0) stageWidth.value = el.clientWidth
  if (el.clientHeight > 0) dragHeight = el.clientHeight
  syncTrackToActive(true)
  if (typeof ResizeObserver !== 'undefined') {
    resizeObserver = new ResizeObserver(() => {
      if (!stage.value) return
      const nextW = stage.value.clientWidth
      const nextH = stage.value.clientHeight
      if (nextH > 0) dragHeight = nextH
      if (nextW > 0 && nextW !== stageWidth.value) {
        stageWidth.value = nextW
        if (!settling.value && !touch) syncTrackToActive(true)
      }
    })
    resizeObserver.observe(el)
  }
})

watch(
  () => [props.open, mediaKey(props.node), activeTrackIndex.value, props.versionId, props.privateMode] as const,
  ([open]) => {
    // Keep the dismissed image offscreen throughout the shell's leave transition.
    if (open || !dismissing.value) resetPager(!open || settledTrackIndex !== activeTrackIndex.value)
  },
  { flush: 'post' },
)

function animatePage(direction: -1 | 0 | 1, close = false, velocity = 0) {
  if (settling.value || !stage.value) return
  const target = direction < 0 ? prevMedia.value : direction > 0 ? nextMedia.value : undefined
  const current = mediaKey(props.node)
  const width = stage.value.clientWidth || stageWidth.value
  if (width > 0 && width !== stageWidth.value) stageWidth.value = width
  dragHeight = stage.value.clientHeight || dragHeight

  const currentIdx = activeTrackIndex.value
  const targetIdx = target ? currentIdx + direction : currentIdx
  const targetAbsX = trackOffsetForIndex(targetIdx)
  const currentAbsX = trackOffsetForIndex(currentIdx) + dragX
  const nextY = close ? dragHeight * 1.12 : 0
  const distance = Math.max(Math.abs(targetAbsX - currentAbsX), Math.abs(nextY - dragY))
  const duration = window.matchMedia('(prefers-reduced-motion: reduce)').matches
    ? 0
    : mediaSettleDuration(distance, velocity, close || dragY > 0 ? dragHeight : width, close)

  settling.value = true
  settlingTarget = target
  settlingTargetIndex = targetIdx
  dismissing.value = close
  if (close) dismissActive.value = true

  if (close || dragY > 0) {
    applyDismissLayer(nextY, duration, close ? 1 : 0)
  } else {
    applyHorizontalTrack(targetAbsX, duration)
    dragX = targetAbsX - trackOffsetForIndex(currentIdx)
  }

  const finish = async () => {
    if (finishAnimation !== finish) return
    finishAnimation = undefined
    const committedTarget = settlingTarget
    const committedIdx = settlingTargetIndex
    settlingTarget = undefined
    clearTimeout(animation)
    animation = undefined
    if (!props.open || mediaKey(props.node) !== current) {
      resetPager(true)
      return
    }
    if (close) {
      dismissFinished.value = true
      await nextTick()
      requestAnimationFrame(() => {
        if (!props.open || !dismissing.value) return
        emit('close')
      })
      return
    }
    if (committedTarget) {
      // Park the track right at targetIdx BEFORE emitting select:
      // Neither the track nor the newly active slide moves by even 1px when props.node updates!
      settledTrackIndex = committedIdx
      dragX = 0
      settling.value = false
      if (trackRef.value) trackRef.value.style.transition = 'none'
      emit('select', committedTarget)
      return
    }
    resetPager(false)
  }

  finishAnimation = finish
  animation = setTimeout(finish, distance < 0.5 ? 0 : duration + 50)
}

function onTrackTransitionEnd(e: TransitionEvent) {
  if (e.target === e.currentTarget && e.propertyName === 'transform') finishAnimation?.()
}

function onDismissTransitionEnd(e: TransitionEvent) {
  if (e.target === e.currentTarget && e.propertyName === 'transform') finishAnimation?.()
}

function onMediaStart(e: TouchEvent) {
  if (dismissing.value) {
    if (e.cancelable) e.preventDefault()
    e.stopPropagation()
    return
  }
  let baseOffsetX = 0
  if (settling.value) {
    if (settlingTarget) {
      // Commit the in-flight page switch immediately so rapid consecutive swipes never feel blocked.
      finishAnimation?.()
      return
    }
    // Seamlessly catch an in-flight bounce-back right where the track currently sits.
    const liveAbsX = currentTrackX()
    baseOffsetX = liveAbsX - trackOffsetForIndex(activeTrackIndex.value)
    clearTimeout(animation)
    animation = undefined
    finishAnimation = undefined
    settling.value = false
    dismissActive.value = false
    dragX = baseOffsetX
    applyHorizontalTrack(liveAbsX, 0)
  }
  if (e.touches.length !== 1) {
    if (touch?.axis === 'horizontal' || touch?.axis === 'dismiss') resetPager(true)
    touch = undefined
    return
  }
  const target = e.target as Element | null
  if (!isMedia.value || !stage.value || target?.closest('button,a,input,select,textarea,[role="button"],[data-media-no-swipe]')) return
  if (previewKind.value === 'video' && !videoPreviewer.value?.canPage()) return
  if (previewKind.value === 'image' && !imagePreviewer.value?.canPage()) return
  const t = e.touches[0]!
  const w = stage.value.clientWidth || stageWidth.value
  if (w > 0 && w !== stageWidth.value) stageWidth.value = w
  dragHeight = stage.value.clientHeight || dragHeight
  touch = {
    id: t.identifier,
    x: t.clientX,
    y: t.clientY,
    lockX: 0,
    lockY: 0,
    baseOffsetX,
    lastX: t.clientX,
    lastY: t.clientY,
    lastAt: performance.now(),
    vx: 0,
    vy: 0,
    axis: Math.abs(baseOffsetX) > 2 ? 'horizontal' : '',
    width: w,
    height: dragHeight,
  }
}

function onMediaMove(e: TouchEvent) {
  if (!touch || settling.value) return
  if (e.touches.length !== 1) { resetPager(true); return }
  const t = Array.from(e.touches).find((item) => item.identifier === touch?.id)
  if (!t) return
  const dx = t.clientX - touch.x
  const dy = t.clientY - touch.y
  if (!touch.axis) {
    if (previewKind.value === 'image' && !imagePreviewer.value?.canPage()) { touch = undefined; return }
    if (previewKind.value === 'video' && !videoPreviewer.value?.canPage()) { touch = undefined; return }
    touch.axis = mediaDragAxis(dx, dy, isMedia.value)
    if (touch.axis === 'horizontal' || touch.axis === 'dismiss') {
      touch.lockX = dx
      touch.lockY = dy
      imagePreviewer.value?.cancelPagingGesture()
      if (previewKind.value === 'video') videoPreviewer.value?.cancelPagingGesture()
      if (touch.axis === 'dismiss' && !dismissActive.value) dismissActive.value = true
    }
  }
  if (touch.axis !== 'horizontal' && touch.axis !== 'dismiss') return
  const now = performance.now()
  const dt = Math.max(1, now - touch.lastAt)
  if (dt >= 4) {
    touch.vx = smoothMediaVelocity(touch.vx, t.clientX - touch.lastX, dt)
    touch.vy = smoothMediaVelocity(touch.vy, t.clientY - touch.lastY, dt)
    touch.lastX = t.clientX
    touch.lastY = t.clientY
    touch.lastAt = now
  }
  if (e.cancelable) e.preventDefault()
  e.stopPropagation()
  if (touch.axis === 'horizontal') {
    const rawDx = touch.baseOffsetX + (dx - touch.lockX)
    dragX = pageDragOffset(rawDx, touch.width, Boolean(prevMedia.value), Boolean(nextMedia.value))
    applyHorizontalTrack(trackOffsetForIndex(activeTrackIndex.value) + dragX, 0)
  } else {
    const rawDy = dy - touch.lockY
    applyDismissLayer(dismissDragOffset(rawDy, touch.height), 0)
  }
}

function onMediaEnd(e: TouchEvent) {
  const drag = touch
  touch = undefined
  if (!drag || (drag.axis !== 'horizontal' && drag.axis !== 'dismiss')) {
    if (Math.abs(dragX) > 0.5 || Math.abs(dragY) > 0.5) animatePage(0)
    return
  }
  if (e.cancelable) e.preventDefault()
  e.stopPropagation()
  suppressClickUntil = Date.now() + 450
  if (e.type === 'touchcancel' || e.touches.length) { animatePage(0); return }
  const t = Array.from(e.changedTouches).find((item) => item.identifier === drag.id)
  const dx = drag.baseOffsetX + (t ? t.clientX - drag.x - drag.lockX : dragX)
  const dy = t ? t.clientY - drag.y - drag.lockY : dragY
  const freshness = Math.max(0, 1 - (performance.now() - drag.lastAt) / 140)
  const vx = drag.vx * freshness
  const vy = drag.vy * freshness
  if (drag.axis === 'dismiss') animatePage(0, shouldDismissMedia(dy, drag.height, vy), vy)
  else animatePage(mediaPageTarget(dx, drag.width, vx, Boolean(prevMedia.value), Boolean(nextMedia.value)), false, vx)
}

function suppressMediaClick(e: MouseEvent) {
  if (settling.value || Date.now() < suppressClickUntil) {
    e.preventDefault()
    e.stopPropagation()
  }
}

const isDarkBackdrop = computed(() => isMedia.value)

watch(
  () => [props.open, props.node?.spaceId, props.node?.id] as const,
  ([opened, spaceId, nodeId], previous) => {
    const wasOpen = previous?.[0] ?? false
    if (opened && spaceId && nodeId) {
      if (!wasOpen) chromeVisible.value = true
      void mobileDriveApi.recordAccess(spaceId, nodeId).catch(() => undefined)
    }
  },
  { immediate: true },
)

watch(
  () => [props.open, isDarkBackdrop.value, isDarkTheme.value],
  () => {
    void syncNativeStatusBar(props.open && isDarkBackdrop.value ? true : isDarkTheme.value)
  },
  { immediate: true },
)

onBeforeUnmount(() => {
  clearTimeout(animation)
  finishAnimation = undefined
  touch = undefined
  resizeObserver?.disconnect()
  resizeObserver = undefined
  void syncNativeStatusBar(isDarkTheme.value)
})

async function handleDownload() {
  if (!props.node || downloading.value) return
  downloading.value = true
  try {
    showToast('正在准备下载…')
    await downloadNode(props.node, props.versionId)
    showToast('下载已交付保存')
  } catch (err) {
    showToast(normalizeErrorMessage(err, '下载失败'))
  } finally {
    downloading.value = false
  }
}
</script>

<template>
  <Teleport to="body">
    <Transition :name="dismissFinished ? 'media-dismissed' : 'm-fade'">
      <div
        v-if="props.open && props.node && !directNativeVideo"
        ref="shellRef"
        class="media-preview fixed inset-0 z-50 flex flex-col overflow-hidden"
        :class="[
          isDarkBackdrop ? 'bg-black text-white' : 'bg-background text-foreground',
          {
            'media-preview-image': previewKind === 'image',
            'media-preview-video': previewKind === 'video',
            'media-dismiss-finished': dismissFinished,
          },
        ]"
        role="dialog"
        aria-modal="true"
        :aria-label="props.node.name"
      >
        <!-- 照片与视频统一使用悬浮工具栏，切换媒体类型时舞台尺寸完全恒定零跳动 -->
        <header
          ref="headerRef"
          :inert="!chromeVisible || dismissActive"
          :aria-hidden="!chromeVisible || dismissActive"
          class="viewer-header z-20 flex items-center gap-2 px-3 safe-top border-b shrink-0"
          :class="[
            !chromeVisible ? 'viewer-chrome-hidden' : '',
            isDarkBackdrop
              ? 'absolute inset-x-0 top-0 bg-black/75 border-white/10 text-white backdrop-blur'
              : 'bg-background/95 border-border text-foreground backdrop-blur',
          ]"
        >
          <button type="button" class="viewer-icon-button" aria-label="关闭预览" @click="emit('close')">
            <ArrowLeft :size="24" />
          </button>

          <div class="min-w-0 flex-1">
            <p class="text-sm font-medium truncate">{{ props.node.name }}</p>
            <p class="text-xs opacity-70 truncate">{{ counterText }}</p>
          </div>

          <button
            type="button"
            class="viewer-icon-button"
            aria-label="更多操作"
            @click="emit('more', props.node)"
          >
            <MoreHorizontal :size="24" />
          </button>
        </header>

        <div
          ref="stage"
          class="media-pager relative flex flex-col flex-1 min-h-0 w-full overflow-hidden"
          @touchstart.capture="onMediaStart"
          @touchmove.capture="onMediaMove"
          @touchend.capture="onMediaEnd"
          @touchcancel.capture="onMediaEnd"
          @click.capture="suppressMediaClick"
        >
          <div
            ref="dismissLayerRef"
            class="media-dismiss-layer relative flex flex-col flex-1 min-h-0 w-full"
            @transitionend="onDismissTransitionEnd"
          >
            <div
              ref="trackRef"
              class="media-page-track relative flex flex-col flex-1 min-h-0 w-full"
              :class="{ 'media-page-track-active': isMedia, 'media-page-track-dismissing': dismissActive }"
              @transitionend="onTrackTransitionEnd"
            >
              <!-- 统一照片与视频的 3 槽单调虚拟轮播：提交切换时不重置坐标，杜绝任何切换闪烁 -->
              <template v-if="isMedia">
                <div
                  v-for="slide in mediaSlides"
                  :key="slide.key"
                  class="media-image-page"
                  :class="{ 'media-image-page-neighbor': slide.index !== activeTrackIndex }"
                  :style="{ transform: `translate3d(${slide.index * stride}px, 0, 0)` }"
                  :inert="slide.index !== activeTrackIndex"
                  :aria-hidden="slide.index !== activeTrackIndex"
                >
                  <template v-if="slide.allowed">
                    <MobileImagePreviewer
                      v-if="slide.kind === 'image'"
                      :ref="(el) => setImageViewer(slide.key, el)"
                      :node="slide.node"
                      :active="slide.index === activeTrackIndex"
                      :version-id="slide.index === activeTrackIndex ? props.versionId : undefined"
                      :private-mode="privateMode"
                      :neighbors="slide.index === activeTrackIndex ? imageNeighbors : undefined"
                      :allow-cross-space-images="allowCrossSpaceImages"
                      :chrome-visible="chromeVisible && slide.index === activeTrackIndex"
                      @toggle-chrome="chromeVisible = !chromeVisible"
                    />
                    <MobileVideoPreviewer
                      v-else
                      :ref="(el) => setVideoViewer(slide.key, el)"
                      :node="slide.node"
                      :active="slide.index === activeTrackIndex"
                      :version-id="slide.index === activeTrackIndex ? props.versionId : undefined"
                      :private-mode="privateMode"
                      @toggle-chrome="chromeVisible = !chromeVisible"
                      @download="handleDownload"
                    />
                  </template>
                  <div v-else class="media-adjacent-placeholder"><ImageIcon :size="32" /></div>
                </div>
              </template>

              <MobileMarkdownPreviewer
                v-else-if="previewKind === 'markdown'"
                :node="props.node"
                :version-id="props.versionId"
                @toggle-chrome="chromeVisible = !chromeVisible"
                @download="handleDownload"
              />

              <MobileTextCodePreviewer
                v-else-if="previewKind === 'code' || previewKind === 'text'"
                :node="props.node"
                :version-id="props.versionId"
                :is-code="previewKind === 'code'"
                @toggle-chrome="chromeVisible = !chromeVisible"
                @download="handleDownload"
              />

              <MobilePdfPreviewer
                v-else-if="previewKind === 'pdf'"
                :node="props.node"
                :version-id="props.versionId"
                @toggle-chrome="chromeVisible = !chromeVisible"
              />

              <MobileOfficePreviewer
                v-else-if="previewKind === 'word' || previewKind === 'ppt'"
                :node="props.node"
                :version-id="props.versionId"
                :slide-mode="previewKind === 'ppt'"
                @toggle-chrome="chromeVisible = !chromeVisible"
                @download="handleDownload"
              />

              <MobileExcelPreviewer
                v-else-if="previewKind === 'excel'"
                :node="props.node"
                :version-id="props.versionId"
                @toggle-chrome="chromeVisible = !chromeVisible"
                @download="handleDownload"
              />

              <MobileAudioPreviewer
                v-else-if="previewKind === 'audio'"
                :private-mode="privateMode"
                :node="props.node"
                :version-id="props.versionId"
                @toggle-chrome="chromeVisible = !chromeVisible"
              />

              <MobileArchivePreviewer
                v-else-if="previewKind === 'archive'"
                :node="props.node"
                :version-id="props.versionId"
                @toggle-chrome="chromeVisible = !chromeVisible"
              />

              <MobileUnsupportedPreviewer
                v-else
                :node="props.node"
                :downloading="downloading"
                @toggle-chrome="chromeVisible = !chromeVisible"
                @download="handleDownload"
              />
            </div>
          </div>
        </div>

        <!-- 底部高频操作栏 -->
        <footer
          ref="footerRef"
          :inert="!chromeVisible || dismissActive"
          :aria-hidden="!chromeVisible || dismissActive"
          class="viewer-footer z-20 border-t px-3 safe-bottom shrink-0"
          :class="[
            !chromeVisible ? 'viewer-chrome-hidden' : '',
            isDarkBackdrop
              ? 'absolute inset-x-0 bottom-0 bg-black/75 border-white/10 text-white backdrop-blur'
              : 'bg-card/95 border-border text-foreground backdrop-blur',
          ]"
        >
          <div
            v-if="previewKind === 'image'"
            class="viewer-image-tools flex justify-center gap-4 border-b border-white/10 pb-2 mb-2"
            role="toolbar"
            aria-label="图片调整"
          >
            <button
              type="button"
              class="viewer-icon-button"
              aria-label="左旋 90 度"
              @click="imagePreviewer?.rotateLeft()"
            >
              <RotateCcw :size="22" />
            </button>
            <button
              type="button"
              class="viewer-icon-button"
              aria-label="右旋 90 度"
              @click="imagePreviewer?.rotateRight()"
            >
              <RotateCw :size="22" />
            </button>
            <button
              type="button"
              class="viewer-icon-button"
              aria-label="缩放"
              @click="imagePreviewer?.toggleZoom()"
            >
              <ZoomIn :size="22" />
            </button>
          </div>
          <div class="viewer-actions grid gap-1" :class="privateMode ? 'grid-cols-2' : 'grid-cols-4'" role="toolbar" aria-label="文件操作">
            <button
              type="button"
              class="viewer-action-button"
              :disabled="downloading"
              :aria-label="previewKind === 'image' ? '下载原图' : '下载'"
              :aria-busy="downloading"
              @click="handleDownload"
            >
              <Loader2 v-if="downloading" :size="22" class="animate-spin" />
              <Download v-else :size="22" />
              <span class="text-xs">
                {{ downloading ? '下载中' : previewKind === 'image' ? '原图' : '下载' }}
              </span>
            </button>

            <button v-if="!privateMode" type="button" class="viewer-action-button" @click="emit('share', props.node)">
              <Share2 :size="22" />
              <span class="text-xs">分享</span>
            </button>

            <button v-if="!privateMode" type="button" class="viewer-action-button" :disabled="favoriteBusy" :aria-busy="favoriteBusy" @click="emit('toggle-favorite', props.node)">
              <Loader2 v-if="favoriteBusy" :size="22" class="animate-spin" /><Star v-else :size="22" :class="props.favorite ? 'text-amber-500 fill-amber-500' : ''" />
              <span class="text-xs">{{ props.favorite ? '已收藏' : '收藏' }}</span>
            </button>

            <button type="button" class="viewer-action-button" @click="emit('detail', props.node)">
              <Info :size="22" />
              <span class="text-xs">详情</span>
            </button>
          </div>
        </footer>
      </div>
    </Transition>
  </Teleport>
</template>
