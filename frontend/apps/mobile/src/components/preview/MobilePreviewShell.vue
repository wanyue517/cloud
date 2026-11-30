<script setup lang="ts">
import { computed, defineAsyncComponent, nextTick, onBeforeUnmount, ref, shallowRef, watch } from 'vue'
import { showToast } from '@/lib/feedback'
import {
  ArrowLeft,
  ChevronLeft,
  ChevronRight,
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
import { MEDIA_PAGE_GAP, mediaDragAxis, mediaPageTarget, pageDragOffset, shouldDismissMedia, type MediaDragAxis } from '@/lib/media-swipe'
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
const imagePreviewer = ref<InstanceType<typeof MobileImagePreviewer> | null>(null)
const videoPreviewer = ref<{ canPage: () => boolean; cancelPagingGesture: () => void } | null>(null)

const previewKind = computed(() =>
  props.node ? resolvePreviewKind(props.node.name, props.node.mimeType) : 'unsupported',
)

// Historical revisions remain isolated; normal image/video browsing stays within the same media kind.
const mediaSiblings = computed(() =>
  props.versionId || !['image', 'video'].includes(previewKind.value) ? [] :
    props.siblings.filter(n => n.nodeType === 'FILE' && resolvePreviewKind(n.name, n.mimeType) === previewKind.value),
)
const currentMediaIndex = computed(() => mediaSiblings.value.findIndex(n => n.id === props.node?.id && n.spaceId === props.node?.spaceId))
const prevMedia = computed(() => currentMediaIndex.value > 0 ? mediaSiblings.value[currentMediaIndex.value - 1] : undefined)
const nextMedia = computed(() => currentMediaIndex.value >= 0 ? mediaSiblings.value[currentMediaIndex.value + 1] : undefined)
const neighbors = computed(() => [prevMedia.value, nextMedia.value].filter((n): n is DriveNode => Boolean(n)))
const counterText = computed(() => currentMediaIndex.value >= 0 && mediaSiblings.value.length > 1
  ? `${currentMediaIndex.value + 1} / ${mediaSiblings.value.length}` : previewKindLabel(previewKind.value))

type SidePreview = { key: string; blob?: Blob; url?: string }
const mediaKey = (node?: DriveNode | null) => node ? JSON.stringify([node.spaceId, node.id, node.currentVersionId ?? node.revision, node.hidden]) : ''
const prevPreview = shallowRef<SidePreview>()
const nextPreview = shallowRef<SidePreview>()
const handoff = shallowRef<SidePreview>()
const initialPreview = computed(() => !props.privateMode && !props.node?.hidden && !props.versionId && handoff.value?.key === mediaKey(props.node) ? handoff.value?.blob : undefined)
let sideAbort: AbortController | undefined
function releaseSide(side?: SidePreview) { if (side?.url) URL.revokeObjectURL(side.url) }

function prepareSide(node: DriveNode | undefined, target: typeof prevPreview, signal: AbortSignal) {
  releaseSide(target.value)
  target.value = node ? { key: mediaKey(node) } : undefined
  if (!node || props.privateMode || props.node?.hidden || node.hidden || node.spaceId !== props.node?.spaceId) return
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

watch(() => [props.open, mediaKey(prevMedia.value), mediaKey(nextMedia.value), props.privateMode, props.node?.hidden] as const, () => {
  sideAbort?.abort()
  const abort = new AbortController()
  sideAbort = abort
  prepareSide(props.open ? prevMedia.value : undefined, prevPreview, abort.signal)
  prepareSide(props.open ? nextMedia.value : undefined, nextPreview, abort.signal)
}, { immediate: true })

const stage = ref<HTMLElement | null>(null)
const slideX = ref(0)
const dismissY = ref(0)
const settling = ref(false)
const dismissing = ref(false)
const slideDuration = ref(260)
const isMedia = computed(() => ['image', 'video'].includes(previewKind.value))
const dismissProgress = computed(() => Math.min(1, dismissY.value / Math.max(1, stage.value?.clientHeight ?? 600) * 1.6))
const trackStyle = computed(() => isMedia.value ? {
  transform: `translate3d(${slideX.value}px, ${dismissY.value}px, 0) scale(${1 - dismissProgress.value * .15})`,
  transition: settling.value ? `transform ${slideDuration.value}ms cubic-bezier(.22,.75,.24,1)` : 'none',
} : undefined)
const backdropStyle = computed(() => previewKind.value === 'image' && !props.privateMode && !props.node?.hidden ? {
  backgroundColor: `rgba(0,0,0,${1 - dismissProgress.value})`,
  transition: settling.value ? `background-color ${slideDuration.value}ms ease-out` : 'none',
} : undefined)
const chromeStyle = computed(() => dismissY.value > 0 ? { opacity: 1 - dismissProgress.value, pointerEvents: 'none' as const, transition: settling.value ? `opacity ${slideDuration.value}ms ease-out` : 'none' } : undefined)
let touch: { id: number; x: number; y: number; lastX: number; lastY: number; lastAt: number; vx: number; vy: number; axis: MediaDragAxis; width: number; height: number; videoStrip: boolean } | undefined
let animation: ReturnType<typeof setTimeout> | undefined
let suppressClickUntil = 0
function resetPager() {
  clearTimeout(animation)
  animation = undefined
  touch = undefined
  settling.value = false
  dismissing.value = false
  slideX.value = 0
  dismissY.value = 0
}
watch(() => [props.open, mediaKey(props.node), props.versionId, props.privateMode] as const, ([open]) => {
  // Keep the dismissed image offscreen throughout the shell's leave transition.
  if (open || !dismissing.value) resetPager()
  if (!open || handoff.value?.key !== mediaKey(props.node) || props.privateMode) handoff.value = undefined
}, { flush: 'pre' })
function animatePage(direction: -1 | 0 | 1, close = false) {
  if (settling.value || !stage.value) return
  const target = direction < 0 ? prevMedia.value : direction > 0 ? nextMedia.value : undefined
  const side = direction < 0 ? prevPreview.value : nextPreview.value
  const selected = target ? mediaKey(target) : ''
  const current = mediaKey(props.node)
  const width = stage.value.clientWidth
  slideDuration.value = window.matchMedia('(prefers-reduced-motion: reduce)').matches ? 0 : 260
  settling.value = true
  dismissing.value = close
  slideX.value = target ? -direction * (width + MEDIA_PAGE_GAP) : 0
  dismissY.value = close ? stage.value.clientHeight * 1.08 : 0
  animation = setTimeout(async () => {
    if (!props.open || mediaKey(props.node) !== current) { resetPager(); return }
    if (close) {
      emit('close')
      await nextTick()
      if (props.open) resetPager()
      return
    }
    if (target) {
      handoff.value = !props.privateMode && side?.key === selected ? { key: selected, blob: side.blob } : undefined
      emit('select', target)
      await nextTick()
    }
    resetPager()
  }, slideDuration.value + 20)
}
function onMediaStart(e: TouchEvent) {
  if (settling.value || dismissing.value) { if (e.cancelable) e.preventDefault(); e.stopPropagation(); return }
  if (e.touches.length !== 1) {
    if (touch?.axis === 'horizontal' || touch?.axis === 'dismiss') resetPager()
    touch = undefined
    return
  }
  const target = e.target as Element | null
  if (!isMedia.value || !stage.value || target?.closest('button,a,input,select,textarea,[role="button"],[data-media-no-swipe]')) return
  const videoStrip = Boolean(target?.closest('[data-video-page-swipe]'))
  if (previewKind.value === 'video' && !videoStrip && (!videoPreviewer.value?.canPage() || !(prevMedia.value || nextMedia.value))) return
  if (previewKind.value === 'video' && target?.closest('.xgplayer-controls,.xgplayer-start,xg-controls,xg-start,xg-icon,.xg-options-list,.viewer-rate-menu')) return
  if (previewKind.value === 'image' && !imagePreviewer.value?.canPage()) return
  const t = e.touches[0]!
  touch = { id: t.identifier, x: t.clientX, y: t.clientY, lastX: t.clientX, lastY: t.clientY, lastAt: performance.now(), vx: 0, vy: 0, axis: '', width: stage.value.clientWidth, height: stage.value.clientHeight, videoStrip }
}
function onMediaMove(e: TouchEvent) {
  if (!touch || settling.value) return
  if (e.touches.length !== 1) { resetPager(); return }
  const t = Array.from(e.touches).find(t => t.identifier === touch?.id)
  if (!t) return
  const dx = t.clientX - touch.x, dy = t.clientY - touch.y
  if (!touch.axis) {
    if (previewKind.value === 'image' && !imagePreviewer.value?.canPage()) { touch = undefined; return }
    if (previewKind.value === 'video' && !touch.videoStrip && !videoPreviewer.value?.canPage()) { touch = undefined; return }
    touch.axis = mediaDragAxis(dx, dy, previewKind.value === 'image')
    if (touch.axis === 'horizontal' || touch.axis === 'dismiss') {
      imagePreviewer.value?.cancelPagingGesture()
      if (previewKind.value === 'video') videoPreviewer.value?.cancelPagingGesture()
    }
  }
  if (touch.axis !== 'horizontal' && touch.axis !== 'dismiss') return
  const now = performance.now(), dt = Math.max(1, now - touch.lastAt)
  if (dt >= 8) {
    touch.vx = (t.clientX - touch.lastX) / dt
    touch.vy = (t.clientY - touch.lastY) / dt
    touch.lastX = t.clientX; touch.lastY = t.clientY; touch.lastAt = now
  }
  if (e.cancelable) e.preventDefault()
  e.stopPropagation()
  if (touch.axis === 'horizontal') slideX.value = pageDragOffset(dx, touch.width, Boolean(prevMedia.value), Boolean(nextMedia.value))
  else dismissY.value = Math.max(0, dy)
}
function onMediaEnd(e: TouchEvent) {
  const drag = touch
  touch = undefined
  if (!drag || (drag.axis !== 'horizontal' && drag.axis !== 'dismiss')) return
  if (e.cancelable) e.preventDefault()
  e.stopPropagation()
  suppressClickUntil = Date.now() + 450
  if (e.type === 'touchcancel' || e.touches.length) { animatePage(0); return }
  const t = Array.from(e.changedTouches).find(t => t.identifier === drag.id)
  const dx = t ? t.clientX - drag.x : slideX.value, dy = t ? t.clientY - drag.y : dismissY.value
  const recent = performance.now() - drag.lastAt < 100
  if (drag.axis === 'dismiss') animatePage(0, shouldDismissMedia(dy, drag.height, recent ? drag.vy : 0))
  else animatePage(mediaPageTarget(dx, drag.width, recent ? drag.vx : 0, Boolean(prevMedia.value), Boolean(nextMedia.value)))
}
function suppressMediaClick(e: MouseEvent) {
  if (settling.value || Date.now() < suppressClickUntil) { e.preventDefault(); e.stopPropagation() }
}

const isDarkBackdrop = computed(() => previewKind.value === 'image' || previewKind.value === 'video')

watch(
  () => [props.open, props.node?.spaceId, props.node?.id] as const,
  ([opened, spaceId, nodeId]) => {
    if (opened && spaceId && nodeId) {
      chromeVisible.value = true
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
  resetPager()
  sideAbort?.abort()
  releaseSide(prevPreview.value)
  releaseSide(nextPreview.value)
  void syncNativeStatusBar(isDarkTheme.value)
})

function goPrevImage() { if (prevMedia.value) animatePage(-1) }
function goNextImage() { if (nextMedia.value) animatePage(1) }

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
    <Transition name="m-fade">
      <div
        v-if="props.open && props.node"
        class="media-preview fixed inset-0 z-50 flex flex-col overflow-hidden"
        :class="[
          isDarkBackdrop ? 'bg-black text-white' : 'bg-background text-foreground',
          { 'media-preview-image': previewKind === 'image', 'media-preview-video': previewKind === 'video' },
        ]"
        :style="backdropStyle"
        role="dialog"
        aria-modal="true"
        :aria-label="props.node.name"
      >
        <!-- 图片工具栏悬浮；视频工具栏参与布局，避免遮挡画面和播放器控件。 -->
        <header
            :inert="!chromeVisible || dismissY > 0" :aria-hidden="!chromeVisible || dismissY > 0"
          :style="chromeStyle"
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

        <!-- Keep one live viewer/player. Adjacent pages are still previews, never extra players. -->
        <div ref="stage" class="media-pager relative flex flex-col flex-1 min-h-0 w-full overflow-hidden"
          @touchstart.capture="onMediaStart" @touchmove.capture="onMediaMove"
          @touchend.capture="onMediaEnd" @touchcancel.capture="onMediaEnd" @click.capture="suppressMediaClick">
          <div class="media-page-track relative flex flex-col flex-1 min-h-0 w-full" :class="{ 'media-page-track-active': isMedia, 'media-page-track-dismissing': dismissY > 0 }" :style="trackStyle">
            <div v-if="isMedia && prevMedia" class="media-adjacent-page media-adjacent-prev" :class="{ 'media-adjacent-image': previewKind === 'image' }" aria-hidden="true">
              <img v-if="prevPreview?.url" :src="prevPreview.url" alt="" draggable="false" />
              <div v-else class="media-adjacent-placeholder"><component :is="previewKind === 'video' ? Play : ImageIcon" :size="32" /><span>{{ prevMedia.name }}</span></div>
              <span v-if="previewKind === 'video' && prevPreview?.url" class="media-adjacent-play"><Play :size="30" /></span>
            </div>
            <div v-if="isMedia && nextMedia" class="media-adjacent-page media-adjacent-next" :class="{ 'media-adjacent-image': previewKind === 'image' }" aria-hidden="true">
              <img v-if="nextPreview?.url" :src="nextPreview.url" alt="" draggable="false" />
              <div v-else class="media-adjacent-placeholder"><component :is="previewKind === 'video' ? Play : ImageIcon" :size="32" /><span>{{ nextMedia.name }}</span></div>
              <span v-if="previewKind === 'video' && nextPreview?.url" class="media-adjacent-play"><Play :size="30" /></span>
            </div>

        <MobileImagePreviewer
          v-if="previewKind === 'image'"
          ref="imagePreviewer"
          :node="props.node"
          :version-id="props.versionId"
          :private-mode="privateMode"
          :neighbors="neighbors"
          :initial-preview="initialPreview"
          :has-prev="Boolean(prevMedia)"
          :has-next="Boolean(nextMedia)"
          :chrome-visible="chromeVisible"
          @toggle-chrome="chromeVisible = !chromeVisible"
          @prev="goPrevImage"
          @next="goNextImage"
        />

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
          <div v-if="prevMedia || nextMedia" class="media-video-swipe-bar" data-video-page-swipe>
            <button type="button" class="media-video-page-button" aria-label="上一个视频" :disabled="!prevMedia || settling" @click="goPrevImage"><ChevronLeft :size="20" /></button>
            <span class="media-video-swipe-label">左右滑动切换视频 · 播放区保留快进手势</span>
            <button type="button" class="media-video-page-button" aria-label="下一个视频" :disabled="!nextMedia || settling" @click="goNextImage"><ChevronRight :size="20" /></button>
          </div>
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
          :inert="!chromeVisible || dismissY > 0" :aria-hidden="!chromeVisible || dismissY > 0"
          :style="chromeStyle"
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
