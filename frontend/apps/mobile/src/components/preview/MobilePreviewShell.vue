<script setup lang="ts">
import { computed, defineAsyncComponent, nextTick, onBeforeUnmount, ref, shallowReactive, shallowRef, watch } from 'vue'
import { showToast } from '@/lib/feedback'
import {
  ArrowLeft,
  Image as ImageIcon,
  Play,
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
import { cachedNodeThumbnail } from '@/lib/thumb-cache'
import { networkPrefs, networkStatus, getMobileThumbWidth } from '@/lib/network'
import { MEDIA_PAGE_GAP, mediaDragAxis, mediaPageTarget, pageDragOffset, dismissDragOffset, mediaSettleDuration, smoothMediaVelocity, shouldDismissMedia, type MediaDragAxis } from '@/lib/media-swipe'
import MobileImagePreviewer from './MobileImagePreviewer.vue'
import MobileUnsupportedPreviewer from './MobileUnsupportedPreviewer.vue'

// 重型渲染依赖（markdown-it / KaTeX / highlight.js / mermaid / pdfjs / xgplayer）按需懒加载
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
const MobileVideoPreviewer = defineAsyncComponent({
  loader: () => import('./MobileVideoPreviewer.vue'),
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

useOverlayLock(computed(() => props.open))
const chromeVisible = ref(true)
const downloading = ref(false)
const imageViewers = shallowReactive(new Map<string, InstanceType<typeof MobileImagePreviewer>>())
function setImageViewer(key: string, instance: unknown) {
  if (instance) imageViewers.set(key, instance as InstanceType<typeof MobileImagePreviewer>)
  else imageViewers.delete(key)
}
const videoPreviewer = ref<{ canPage: () => boolean; cancelPagingGesture: () => void } | null>(null)

const previewKind = computed(() =>
  props.node ? resolvePreviewKind(props.node.name, props.node.mimeType) : 'unsupported',
)

function mediaKindOf(node?: DriveNode | null): 'image' | 'video' | '' {
  if (!node || node.nodeType !== 'FILE') return ''
  const kind = resolvePreviewKind(node.name, node.mimeType)
  return kind === 'image' || kind === 'video' ? kind : ''
}

// Historical revisions remain isolated; normal browsing unifies adjacent photos and videos into one continuous gallery.
const mediaSiblings = computed(() =>
  props.versionId || !['image', 'video'].includes(previewKind.value)
    ? []
    : props.siblings.filter(n => mediaKindOf(n) !== ''),
)
const currentMediaIndex = computed(() => mediaSiblings.value.findIndex(n => n.id === props.node?.id && n.spaceId === props.node?.spaceId))
const prevMedia = computed(() => currentMediaIndex.value > 0 ? mediaSiblings.value[currentMediaIndex.value - 1] : undefined)
const nextMedia = computed(() => currentMediaIndex.value >= 0 ? mediaSiblings.value[currentMediaIndex.value + 1] : undefined)
const prevMediaKind = computed(() => mediaKindOf(prevMedia.value))
const nextMediaKind = computed(() => mediaKindOf(nextMedia.value))
const showPrevAdjacent = computed(() => Boolean(prevMedia.value) && (previewKind.value === 'video' || prevMediaKind.value === 'video'))
const showNextAdjacent = computed(() => Boolean(nextMedia.value) && (previewKind.value === 'video' || nextMediaKind.value === 'video'))
const imageNeighbors = computed(() => [prevMedia.value, nextMedia.value].filter((n): n is DriveNode => mediaKindOf(n) === 'image'))
const counterText = computed(() => currentMediaIndex.value >= 0 && mediaSiblings.value.length > 1
  ? `${currentMediaIndex.value + 1} / ${mediaSiblings.value.length}` : previewKindLabel(previewKind.value))

type SidePreview = { key: string; blob?: Blob; url?: string }
const mediaKey = (node?: DriveNode | null) => node ? JSON.stringify([node.spaceId, node.id, node.currentVersionId ?? node.revision, node.hidden]) : ''
const prevPreview = shallowRef<SidePreview>()
const nextPreview = shallowRef<SidePreview>()
const handoff = shallowRef<SidePreview>()
const imagePageKey = (node?: DriveNode | null) => JSON.stringify([mediaKey(node), props.versionId ?? '', Boolean(props.privateMode)])
const imagePreviewer = computed(() => imageViewers.get(imagePageKey(props.node)))
// Keep the actual image component/DOM node as it moves from neighbor to center.
// Video neighbors are rendered in the lightweight adjacent preview slot instead.
const imagePages = computed(() => {
  if (previewKind.value !== 'image' || !props.node) return []
  return [
    { node: prevMediaKind.value === 'image' ? prevMedia.value : undefined, offset: -1 },
    { node: props.node, offset: 0 },
    { node: nextMediaKind.value === 'image' ? nextMedia.value : undefined, offset: 1 },
  ]
    .flatMap(({ node, offset }) => node ? [{
      node, offset, key: imagePageKey(node),
      allowed: offset === 0 || (!props.privateMode && !props.versionId && !props.node?.hidden && !node.hidden && (node.spaceId === props.node?.spaceId || props.allowCrossSpaceImages)),
    }] : [])
    // Stable DOM order avoids moving retained nodes when their visual offsets change.
    .sort((a, b) => a.key.localeCompare(b.key))
})
const initialPreview = computed(() => !props.privateMode && !props.node?.hidden && !props.versionId && handoff.value?.key === mediaKey(props.node) ? handoff.value?.blob : undefined)
let sideAbort: AbortController | undefined
function releaseSide(side?: SidePreview) { if (side?.url) URL.revokeObjectURL(side.url) }

function prepareSide(node: DriveNode | undefined, target: typeof prevPreview, signal: AbortSignal) {
  releaseSide(target.value)
  target.value = node ? { key: mediaKey(node) } : undefined
  if (!node || props.privateMode || props.node?.hidden || node.hidden || (!props.allowCrossSpaceImages && node.spaceId !== props.node?.spaceId)) return
  const key = mediaKey(node)
  const install = (blob: Blob) => {
    if (signal.aborted || !blob.size || target.value?.key !== key) return
    releaseSide(target.value)
    target.value = { key, blob, url: URL.createObjectURL(blob) }
  }
  const cached = cachedNodeThumbnail(node)
  if (cached) { install(cached); return }
  if (!networkStatus.online) return
  const width = getMobileThumbWidth(networkPrefs, networkStatus)
  void mobileDriveApi.thumbnail(node.spaceId, node.id, width, node.currentVersionId ?? undefined, signal)
    .then(install).catch(() => undefined)
}

watch(
  () => [props.open, previewKind.value, mediaKey(prevMedia.value), mediaKey(nextMedia.value), props.privateMode, props.node?.hidden, props.allowCrossSpaceImages] as const,
  () => {
    sideAbort?.abort()
    const abort = new AbortController()
    sideAbort = abort
    prepareSide(props.open && showPrevAdjacent.value ? prevMedia.value : undefined, prevPreview, abort.signal)
    prepareSide(props.open && showNextAdjacent.value ? nextMedia.value : undefined, nextPreview, abort.signal)
  },
  { immediate: true },
)

const shellRef = ref<HTMLElement | null>(null)
const headerRef = ref<HTMLElement | null>(null)
const footerRef = ref<HTMLElement | null>(null)
const stage = ref<HTMLElement | null>(null)
const trackRef = ref<HTMLElement | null>(null)
const settling = ref(false)
const dismissing = ref(false)
const dismissActive = ref(false)
const dismissFinished = ref(false)
const isMedia = computed(() => ['image', 'video'].includes(previewKind.value))
let dragX = 0
let dragY = 0
let dragHeight = 600
let settlingTarget: DriveNode | undefined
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

function applyTrackStyles(x: number, y: number, durationMs = 0, forceDismissAlpha?: number) {
  dragX = x
  dragY = y
  const progress = forceDismissAlpha !== undefined
    ? forceDismissAlpha
    : Math.min(1, (Math.max(0, y) / Math.max(1, dragHeight)) * 1.35)
  const track = trackRef.value
  if (track && isMedia.value) {
    track.style.transition = durationMs > 0 ? `transform ${durationMs}ms cubic-bezier(.22,1,.36,1)` : 'none'
    const scale = progress > 0 ? 1 - progress * 0.12 : 1
    track.style.transform = scale !== 1
      ? `translate3d(${x}px, ${y}px, 0) scale(${scale})`
      : `translate3d(${x}px, ${y}px, 0)`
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
  if (!track || typeof getComputedStyle === 'undefined') return dragX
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
  return dragX
}

function resetPager() {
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
  const track = trackRef.value
  if (track) {
    track.style.transition = 'none'
    track.style.transform = isMedia.value ? 'translate3d(0px, 0px, 0)' : ''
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
}
watch(() => [props.open, mediaKey(props.node), props.versionId, props.privateMode] as const, ([open]) => {
  // Keep the dismissed image offscreen throughout the shell's leave transition.
  if (open || !dismissing.value) resetPager()
  if (!open || handoff.value?.key !== mediaKey(props.node) || props.privateMode) handoff.value = undefined
}, { flush: 'pre' })
function animatePage(direction: -1 | 0 | 1, close = false, velocity = 0) {
  if (settling.value || !stage.value) return
  const target = direction < 0 ? prevMedia.value : direction > 0 ? nextMedia.value : undefined
  const side = direction < 0 ? prevPreview.value : nextPreview.value
  const selected = target ? mediaKey(target) : ''
  const current = mediaKey(props.node)
  const width = stage.value.clientWidth
  dragHeight = stage.value.clientHeight
  const nextX = target ? -direction * (width + MEDIA_PAGE_GAP) : 0
  const nextY = close ? stage.value.clientHeight * 1.12 : 0
  const distance = Math.max(Math.abs(nextX - dragX), Math.abs(nextY - dragY))
  const duration = window.matchMedia('(prefers-reduced-motion: reduce)').matches
    ? 0
    : mediaSettleDuration(distance, velocity, close || dragY > 0 ? stage.value.clientHeight : width, close)
  settling.value = true
  settlingTarget = target
  dismissing.value = close
  if (close) dismissActive.value = true
  applyTrackStyles(nextX, nextY, duration, close ? 1 : 0)
  const finish = async () => {
    if (finishAnimation !== finish) return
    finishAnimation = undefined
    settlingTarget = undefined
    clearTimeout(animation)
    animation = undefined
    if (!props.open || mediaKey(props.node) !== current) { resetPager(); return }
    if (close) {
      // Commit an entirely invisible frame before the parent removes the overlay.
      // No second fade / track reset may expose the outgoing photo again.
      dismissFinished.value = true
      await nextTick()
      requestAnimationFrame(() => {
        if (!props.open || !dismissing.value) return
        emit('close')
      })
      return
    }
    if (target) {
      if (mediaKindOf(target) === 'video') handoff.value = !props.privateMode && side?.key === selected ? { key: selected, blob: side.blob } : undefined
      emit('select', target)
      await nextTick()
    }
    resetPager()
  }
  finishAnimation = finish
  // transitionend is the primary clock; timeout covers reduced motion and interrupted WebKit transitions.
  animation = setTimeout(finish, distance < 0.5 ? 0 : duration + 50)
}
function onTrackTransitionEnd(e: TransitionEvent) {
  if (e.target === e.currentTarget && e.propertyName === 'transform') finishAnimation?.()
}
function onMediaStart(e: TouchEvent) {
  if (dismissing.value) { if (e.cancelable) e.preventDefault(); e.stopPropagation(); return }
  let baseOffsetX = 0
  if (settling.value) {
    if (settlingTarget) {
      // Commit an in-flight page switch immediately instead of eating rapid consecutive swipes.
      finishAnimation?.()
      return
    }
    // Seamlessly catch an in-flight bounce-back right where the page currently sits.
    baseOffsetX = currentTrackX()
    clearTimeout(animation)
    animation = undefined
    finishAnimation = undefined
    settling.value = false
    dismissActive.value = false
    applyTrackStyles(baseOffsetX, 0, 0, 0)
  }
  if (e.touches.length !== 1) {
    if (touch?.axis === 'horizontal' || touch?.axis === 'dismiss') resetPager()
    touch = undefined
    return
  }
  const target = e.target as Element | null
  if (!isMedia.value || !stage.value || target?.closest('button,a,input,select,textarea,[role="button"],[data-media-no-swipe]')) return
  if (previewKind.value === 'video' && (!videoPreviewer.value?.canPage() || !(prevMedia.value || nextMedia.value))) return
  if (previewKind.value === 'video' && target?.closest('.xgplayer-controls,.xgplayer-start,xg-controls,xg-start,xg-icon,.xg-options-list,.viewer-rate-menu')) return
  if (previewKind.value === 'image' && !imagePreviewer.value?.canPage()) return
  const t = e.touches[0]!
  dragHeight = stage.value.clientHeight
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
    width: stage.value.clientWidth,
    height: stage.value.clientHeight,
  }
}
function onMediaMove(e: TouchEvent) {
  if (!touch || settling.value) return
  if (e.touches.length !== 1) { resetPager(); return }
  const t = Array.from(e.touches).find(t => t.identifier === touch?.id)
  if (!t) return
  const dx = t.clientX - touch.x, dy = t.clientY - touch.y
  if (!touch.axis) {
    if (previewKind.value === 'image' && !imagePreviewer.value?.canPage()) { touch = undefined; return }
    if (previewKind.value === 'video' && !videoPreviewer.value?.canPage()) { touch = undefined; return }
    touch.axis = mediaDragAxis(dx, dy, previewKind.value === 'image')
    if (touch.axis === 'horizontal' || touch.axis === 'dismiss') {
      touch.lockX = dx
      touch.lockY = dy
      imagePreviewer.value?.cancelPagingGesture()
      if (previewKind.value === 'video') videoPreviewer.value?.cancelPagingGesture()
      if (touch.axis === 'dismiss' && !dismissActive.value) dismissActive.value = true
    }
  }
  if (touch.axis !== 'horizontal' && touch.axis !== 'dismiss') return
  const now = performance.now(), dt = Math.max(1, now - touch.lastAt)
  if (dt >= 4) {
    touch.vx = smoothMediaVelocity(touch.vx, t.clientX - touch.lastX, dt)
    touch.vy = smoothMediaVelocity(touch.vy, t.clientY - touch.lastY, dt)
    touch.lastX = t.clientX; touch.lastY = t.clientY; touch.lastAt = now
  }
  if (e.cancelable) e.preventDefault()
  e.stopPropagation()
  if (touch.axis === 'horizontal') {
    const rawDx = touch.baseOffsetX + (dx - touch.lockX)
    applyTrackStyles(pageDragOffset(rawDx, touch.width, Boolean(prevMedia.value), Boolean(nextMedia.value)), 0, 0, 0)
  } else {
    const rawDy = dy - touch.lockY
    applyTrackStyles(0, dismissDragOffset(rawDy, touch.height), 0)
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
  const t = Array.from(e.changedTouches).find(t => t.identifier === drag.id)
  const dx = drag.baseOffsetX + (t ? t.clientX - drag.x - drag.lockX : dragX)
  const dy = t ? t.clientY - drag.y - drag.lockY : dragY
  const freshness = Math.max(0, 1 - (performance.now() - drag.lastAt) / 140)
  const vx = drag.vx * freshness, vy = drag.vy * freshness
  if (drag.axis === 'dismiss') animatePage(0, shouldDismissMedia(dy, drag.height, vy), vy)
  else animatePage(mediaPageTarget(dx, drag.width, vx, Boolean(prevMedia.value), Boolean(nextMedia.value)), false, vx)
}
function suppressMediaClick(e: MouseEvent) {
  if (settling.value || Date.now() < suppressClickUntil) { e.preventDefault(); e.stopPropagation() }
}

const isDarkBackdrop = computed(() => previewKind.value === 'image' || previewKind.value === 'video')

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
  sideAbort?.abort()
  releaseSide(prevPreview.value)
  releaseSide(nextPreview.value)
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
        v-if="props.open && props.node"
        ref="shellRef"
        class="media-preview fixed inset-0 z-50 flex flex-col overflow-hidden"
        :class="[
          isDarkBackdrop ? 'bg-black text-white' : 'bg-background text-foreground',
          { 'media-preview-image': previewKind === 'image', 'media-preview-video': previewKind === 'video', 'media-dismiss-finished': dismissFinished },
        ]"
        role="dialog"
        aria-modal="true"
        :aria-label="props.node.name"
      >
        <!-- 图片工具栏悬浮；视频工具栏参与布局，避免遮挡画面和播放器控件。 -->
        <header
          ref="headerRef"
          :inert="!chromeVisible || dismissActive" :aria-hidden="!chromeVisible || dismissActive"
          class="viewer-header z-20 flex items-center gap-2 px-3 safe-top border-b shrink-0"
          :class="[
            !chromeVisible ? 'viewer-chrome-hidden' : '',
            previewKind === 'image'
              ? 'absolute inset-x-0 top-0 bg-black/75 border-white/10 text-white backdrop-blur'
              : isDarkBackdrop
                ? 'bg-black border-white/10 text-white'
                : 'bg-background/95 border-border text-foreground backdrop-blur',
          ]"
        >
          <button type="button" class="viewer-icon-button" aria-label="关闭预览" @click="emit('close')">
            <ArrowLeft :size="24" />
          </button>

          <div class="min-w-0 flex-1">
            <template v-if="previewKind !== 'video'">
              <p class="text-sm font-medium truncate">{{ props.node.name }}</p>
              <p class="text-xs opacity-70 truncate">{{ counterText }}</p>
            </template>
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

        <!-- Keep one live viewer/player. Adjacent pages are still previews, never extra players. -->
        <div ref="stage" class="media-pager relative flex flex-col flex-1 min-h-0 w-full overflow-hidden"
          @touchstart.capture="onMediaStart" @touchmove.capture="onMediaMove"
          @touchend.capture="onMediaEnd" @touchcancel.capture="onMediaEnd" @click.capture="suppressMediaClick">
          <div ref="trackRef" class="media-page-track relative flex flex-col flex-1 min-h-0 w-full" :class="{ 'media-page-track-active': isMedia, 'media-page-track-dismissing': dismissActive }" @transitionend="onTrackTransitionEnd">
            <div v-if="showPrevAdjacent && prevMedia" class="media-adjacent-page media-adjacent-prev" aria-hidden="true">
              <img v-if="prevPreview?.url" :src="prevPreview.url" alt="" draggable="false" />
              <div v-else class="media-adjacent-placeholder"><component :is="prevMediaKind === 'video' ? Play : ImageIcon" :size="32" /><span>{{ prevMedia.name }}</span></div>
              <span v-if="prevMediaKind === 'video' && prevPreview?.url" class="media-adjacent-play"><Play :size="30" /></span>
            </div>
            <div v-if="showNextAdjacent && nextMedia" class="media-adjacent-page media-adjacent-next" aria-hidden="true">
              <img v-if="nextPreview?.url" :src="nextPreview.url" alt="" draggable="false" />
              <div v-else class="media-adjacent-placeholder"><component :is="nextMediaKind === 'video' ? Play : ImageIcon" :size="32" /><span>{{ nextMedia.name }}</span></div>
              <span v-if="nextMediaKind === 'video' && nextPreview?.url" class="media-adjacent-play"><Play :size="30" /></span>
            </div>

        <template v-if="previewKind === 'image'">
          <div v-for="page in imagePages" :key="page.key"
            class="media-image-page" :class="{ 'media-image-page-neighbor': page.offset !== 0 }"
            :style="{ transform: page.offset === 0 ? 'translate3d(0, 0, 0)' : page.offset < 0 ? 'translate3d(calc(-100% - 12px), 0, 0)' : 'translate3d(calc(100% + 12px), 0, 0)' }"
            :inert="page.offset !== 0" :aria-hidden="page.offset !== 0">
            <MobileImagePreviewer v-if="page.allowed"
              :ref="el => setImageViewer(page.key, el)"
              :node="page.node"
              :active="page.offset === 0"
              :version-id="page.offset === 0 ? props.versionId : undefined"
              :private-mode="privateMode"
              :neighbors="page.offset === 0 ? imageNeighbors : undefined"
              :allow-cross-space-images="allowCrossSpaceImages"
              :chrome-visible="chromeVisible && page.offset === 0"
              @toggle-chrome="chromeVisible = !chromeVisible"
            />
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

        <div v-else-if="previewKind === 'video'" class="relative flex flex-col flex-1 min-h-0">
          <MobileVideoPreviewer
            ref="videoPreviewer"
            :private-mode="privateMode"
            :node="props.node"
            :version-id="props.versionId"
            :initial-preview="initialPreview"
            @toggle-chrome="chromeVisible = !chromeVisible"
            @download="handleDownload"
          />
        </div>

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

        <!-- 底部高频操作栏 -->
        <footer
          ref="footerRef"
          :inert="!chromeVisible || dismissActive" :aria-hidden="!chromeVisible || dismissActive"
          class="viewer-footer z-20 border-t px-3 safe-bottom shrink-0"
          :class="[
            !chromeVisible ? 'viewer-chrome-hidden' : '',
            previewKind === 'image'
              ? 'absolute inset-x-0 bottom-0 bg-black/75 border-white/10 text-white backdrop-blur'
              : isDarkBackdrop
                ? 'bg-black border-white/10 text-white'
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
