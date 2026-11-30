<script setup lang="ts">
import { computed, onBeforeUnmount, ref, watch } from 'vue'
import { ChevronLeft, ChevronRight } from '@lucide/vue'
import { normalizeErrorMessage } from '@repo/drive-core/errors'
import { mobileDriveApi, type DriveNode } from '@/api/drive'
import { cachedNodeThumbnail } from '@/lib/thumb-cache'
import { imagePreviewCache } from '@/lib/image-preview-cache'
import { getServerOrigin } from '@/native/server-config'
import { userState } from '@/stores/user'
import { networkStatus } from '@/lib/network'
import { RequestError } from '@repo/session/request'
import LivePhotoOverlay from '@repo/ui/LivePhotoOverlay.vue'
import { kPreloader } from 'konsta/vue'

const props = withDefaults(
  defineProps<{
    node: DriveNode
    versionId?: string
    hasPrev?: boolean
    hasNext?: boolean
    chromeVisible?: boolean
    privateMode?: boolean
    neighbors?: DriveNode[]
    initialPreview?: Blob
  }>(),
  { chromeVisible: true },
)

const emit = defineEmits<{
  'toggle-chrome': []
  prev: []
  next: []
}>()

const stageRef = ref<HTMLElement | null>(null)
const imgRef = ref<HTMLImageElement | null>(null)
const loading = ref(true)
const errorText = ref('')
const imageUrl = ref<string | null>(null)
let imageAbort: AbortController | undefined
let prefetchAbort: AbortController | undefined
const originalRequested = ref(false)
const originalReady = ref(false)
const liveInspectReady = ref(false)
const isJpeg = (node: DriveNode) => node.mimeType?.toLowerCase() === 'image/jpeg' && /\.jpe?g$/i.test(node.name)
const canViewOriginal = computed(() => isJpeg(props.node) && props.node.size > 512 * 1024 && !originalReady.value)
function cacheKey(node: DriveNode, version?: string) {
  const user = userState.profile?.id
  if (props.privateMode || node.hidden || !user || !isJpeg(node)) return undefined
  return JSON.stringify([getServerOrigin(), user, node.spaceId, node.id, version ?? node.currentVersionId ?? node.revision, 'screen'])
}
function replaceImage(blob: Blob) {
  const previous = imageUrl.value
  imageUrl.value = URL.createObjectURL(blob)
  if (previous) URL.revokeObjectURL(previous)
}
async function fetchScreen(node: DriveNode, version: string | undefined, signal: AbortSignal): Promise<Blob> {
  return isJpeg(node) ? mobileDriveApi.screenImage(node, version, signal) : mobileDriveApi.imagePreview(node, version, signal)
}
async function prefetchNeighbors() {
  prefetchAbort?.abort()
  if (!networkStatus.online || networkStatus.saveData || networkStatus.kind === 'cellular') return
  const abort = new AbortController()
  prefetchAbort = abort
  const generation = imagePreviewCache.generation()
  for (const node of props.neighbors ?? []) {
    if (abort.signal.aborted) break
    if (node.spaceId !== props.node.spaceId || !isJpeg(node)) continue
    const version = node.currentVersionId ?? undefined
    const key = cacheKey(node, version)
    if (!key || imagePreviewCache.get(key)) continue
    try {
      if (!await mobileDriveApi.imageCacheAllowed(node, version, abort.signal)) continue
      const blob = await fetchScreen(node, version, abort.signal)
      if (!abort.signal.aborted) imagePreviewCache.set(key, blob, generation)
    } catch { /* speculative loading must not interrupt the current image */ }
  }
}

// Transform state
const scale = ref(1)
const rotateDeg = ref(0)
const offsetX = ref(0)
const offsetY = ref(0)
// 交互中关闭 CSS transition，消除每帧 touchmove 重启过渡动画导致的抖动
const isInteracting = ref(false)

// Gesture tracking
let loadSeq = 0
let liveGestureUntil = 0
let lastTapAt = 0
let lastTouchEndAt = 0
let singleTapTimer: ReturnType<typeof setTimeout> | null = null
let startTouches: { x: number; y: number }[] = []
let startScale = 1
let startOffsetX = 0
let startOffsetY = 0
let startPinchDist = 0
let startMidX = 0
let startMidY = 0
let moved = false
let wasPinching = false

function clearSingleTapTimer() {
  if (singleTapTimer) {
    clearTimeout(singleTapTimer)
    singleTapTimer = null
  }
}

function revokeCurrentUrl() {
  if (imageUrl.value) URL.revokeObjectURL(imageUrl.value)
  imageUrl.value = null
}

function resetTransform() {
  isInteracting.value = false
  wasPinching = false
  startTouches = []
  liveGestureUntil = 0
  scale.value = 1
  rotateDeg.value = 0
  offsetX.value = 0
  offsetY.value = 0
}

function clampOffsets(nextScale: number, rawX: number, rawY: number): [number, number] {
  if (nextScale <= 1.01) return [0, 0]
  const stage = stageRef.value
  const img = imgRef.value
  if (!stage || !img) return [rawX, rawY]
  const stageW = stage.clientWidth
  const stageH = stage.clientHeight
  const rotated = Math.abs(rotateDeg.value % 180) === 90
  const baseW = rotated ? img.offsetHeight : img.offsetWidth
  const baseH = rotated ? img.offsetWidth : img.offsetHeight
  const maxX = Math.max(0, (baseW * nextScale - stageW) / 2)
  const maxY = Math.max(0, (baseH * nextScale - stageH) / 2)
  return [Math.min(maxX, Math.max(-maxX, rawX)), Math.min(maxY, Math.max(-maxY, rawY))]
}

async function loadImage(original = false) {
  const seq = ++loadSeq
  imageAbort?.abort()
  prefetchAbort?.abort()
  const abort = new AbortController()
  imageAbort = abort
  loading.value = true
  errorText.value = ''
  originalRequested.value = original
  if (!original) {
    originalReady.value = false
    liveInspectReady.value = false
    clearSingleTapTimer()
    resetTransform()
    revokeCurrentUrl()
  }
  const node = props.node
  const version = props.versionId ?? node.currentVersionId ?? undefined
  const key = cacheKey(node, version)
  const generation = imagePreviewCache.generation()
  if (!original && !props.privateMode && !node.hidden && (!props.versionId || props.versionId === node.currentVersionId)) {
    const thumbnail = props.initialPreview ?? cachedNodeThumbnail(node)
    if (thumbnail) replaceImage(thumbnail)
  }
  try {
    let blob: Blob | undefined
    if (!original && key) {
      const cached = imagePreviewCache.get(key)
      if (cached) {
        if (await mobileDriveApi.imageCacheAllowed(node, version, abort.signal)) blob = cached
        else imagePreviewCache.remove(key)
      }
    }
    if (!blob) blob = original
      ? await mobileDriveApi.imagePreview(node, version, abort.signal)
      : await fetchScreen(node, version, abort.signal)
    if (seq !== loadSeq || abort.signal.aborted) return
    const url = URL.createObjectURL(blob)
    try {
      const decoded = new Image()
      decoded.src = url
      await decoded.decode()
      if (seq !== loadSeq || abort.signal.aborted) return
      const previous = imageUrl.value
      imageUrl.value = url
      if (previous) URL.revokeObjectURL(previous)
      originalReady.value = original || !canViewOriginal.value
      liveInspectReady.value = true
      if (!original && key && !imagePreviewCache.get(key)) {
        const loaded = blob
        void mobileDriveApi.imageCacheAllowed(node, version, abort.signal).then(allowed => {
          if (allowed && !abort.signal.aborted) imagePreviewCache.set(key, loaded, generation)
        }).catch(() => undefined)
      }
      if (!original && !props.privateMode && !props.versionId) void prefetchNeighbors()
    } finally {
      if (imageUrl.value !== url) URL.revokeObjectURL(url)
    }
  } catch (err) {
    if (seq !== loadSeq || abort.signal.aborted) return
    if (err instanceof RequestError && [401, 403, 404].some(status => status === err.httpStatus || status === err.code)) {
      revokeCurrentUrl()
      if (key) imagePreviewCache.remove(key)
    }
    errorText.value = normalizeErrorMessage(err, '加载图片失败')
  } finally {
    if (seq === loadSeq) loading.value = false
  }
}

watch(
  () => [props.node.spaceId, props.node.id, props.versionId ?? props.node.currentVersionId, props.node.revision, props.node.hidden, props.privateMode] as const,
  () => { void loadImage() },
  { immediate: true },
)

onBeforeUnmount(() => {
  loadSeq += 1
  imageAbort?.abort()
  prefetchAbort?.abort()
  clearSingleTapTimer()
  revokeCurrentUrl()
})

const imageStyle = computed(() => ({
  transform: `translate3d(${offsetX.value}px, ${offsetY.value}px, 0) scale(${scale.value}) rotate(${rotateDeg.value}deg)`,
}))

function distanceBetween(a: { x: number; y: number }, b: { x: number; y: number }): number {
  return Math.hypot(a.x - b.x, a.y - b.y)
}

function stageRelativePoint(clientX: number, clientY: number): { x: number; y: number } {
  const rect = stageRef.value?.getBoundingClientRect()
  if (!rect) return { x: 0, y: 0 }
  return {
    x: clientX - (rect.left + rect.width / 2),
    y: clientY - (rect.top + rect.height / 2),
  }
}

function captureTouchBaseline(touches: TouchList) {
  startTouches = Array.from(touches).map((t) => ({ x: t.clientX, y: t.clientY }))
  startScale = scale.value
  startOffsetX = offsetX.value
  startOffsetY = offsetY.value
  if (startTouches.length >= 2) {
    wasPinching = true
    startPinchDist = distanceBetween(startTouches[0]!, startTouches[1]!)
    const mid = stageRelativePoint(
      (startTouches[0]!.x + startTouches[1]!.x) / 2,
      (startTouches[0]!.y + startTouches[1]!.y) / 2,
    )
    startMidX = mid.x
    startMidY = mid.y
  } else {
    startPinchDist = 0
  }
}

function onTouchStart(e: TouchEvent) {
  clearSingleTapTimer()
  isInteracting.value = true
  if (e.touches.length === 1) {
    moved = false
    wasPinching = false
  } else {
    moved = true
  }
  captureTouchBaseline(e.touches)
}

function onTouchMove(e: TouchEvent) {
  if (e.touches.length >= 2 && startPinchDist > 0) {
    moved = true
    const currA = { x: e.touches[0]!.clientX, y: e.touches[0]!.clientY }
    const currB = { x: e.touches[1]!.clientX, y: e.touches[1]!.clientY }
    const ratio = distanceBetween(currA, currB) / startPinchDist
    // 允许轻微橡皮筋缩放（0.85x–4.5x），松手再平滑回弹，避免边界硬跳
    const nextScale = Math.min(4.5, Math.max(0.85, startScale * ratio))
    const currMid = stageRelativePoint((currA.x + currB.x) / 2, (currA.y + currB.y) / 2)
    const scaleFactor = nextScale / startScale
    scale.value = nextScale
    offsetX.value = currMid.x - (startMidX - startOffsetX) * scaleFactor
    offsetY.value = currMid.y - (startMidY - startOffsetY) * scaleFactor
    return
  }

  if (e.touches.length === 1 && startTouches.length === 1) {
    const dx = e.touches[0]!.clientX - startTouches[0]!.x
    const dy = e.touches[0]!.clientY - startTouches[0]!.y
    if (Math.abs(dx) > 6 || Math.abs(dy) > 6) moved = true
    if (scale.value > 1.02) {
      offsetX.value = startOffsetX + dx
      offsetY.value = startOffsetY + dy
    }
  }
}

function onTouchEnd(e: TouchEvent) {
  lastTouchEndAt = Date.now()

  // 双指抬起一只手指变为单指时，立即重置基准点防止画面突跳
  if (e.touches.length > 0) {
    captureTouchBaseline(e.touches)
    return
  }

  isInteracting.value = false

  // 松手后平滑回弹至合法缩放与边界范围
  const clampedScale = Math.min(4, Math.max(1, scale.value))
  scale.value = clampedScale
  const [cx, cy] = clampOffsets(clampedScale, offsetX.value, offsetY.value)
  offsetX.value = cx
  offsetY.value = cy

  const tapEligible = !moved && !wasPinching && Date.now() >= liveGestureUntil
  wasPinching = false
  if (tapEligible) {
    const now = Date.now()
    if (now - lastTapAt < 260) {
      lastTapAt = 0
      clearSingleTapTimer()
      if (scale.value > 1.2) {
        scale.value = 1
        offsetX.value = 0
        offsetY.value = 0
      } else {
        const tap = e.changedTouches[0]
          ? stageRelativePoint(e.changedTouches[0].clientX, e.changedTouches[0].clientY)
          : { x: 0, y: 0 }
        const targetScale = 2.2
        scale.value = targetScale
        const [bx, by] = clampOffsets(targetScale, -tap.x * (targetScale - 1), -tap.y * (targetScale - 1))
        offsetX.value = bx
        offsetY.value = by
      }
    } else {
      lastTapAt = now
      clearSingleTapTimer()
      singleTapTimer = setTimeout(() => {
        if (lastTapAt === now) {
          emit('toggle-chrome')
        }
      }, 270)
    }
  }
}

// Shell owns paging/dismissal; the image viewer only owns taps, pinch and pan.
function canPage() { return scale.value <= 1.02 && !wasPinching && Date.now() >= liveGestureUntil }
function cancelPagingGesture() {
  clearSingleTapTimer()
  isInteracting.value = false
  moved = true
  startTouches = []
  lastTouchEndAt = Date.now()
  lastTapAt = 0
}
function onTouchCancel() {
  cancelPagingGesture()
  scale.value = Math.min(4, Math.max(1, scale.value))
  const [x, y] = clampOffsets(scale.value, offsetX.value, offsetY.value)
  offsetX.value = x
  offsetY.value = y
  wasPinching = false
}
function onStageClick() {
  // 忽略由触控刚刚派发的合成 click，避免单次轻点触发两次 toggle-chrome 闪烁
  if (Date.now() - lastTouchEndAt < 450) return
  emit('toggle-chrome')
}

function onWheel(e: WheelEvent) {
  isInteracting.value = false
  const delta = e.deltaY < 0 ? 0.25 : -0.25
  const nextScale = Math.min(4, Math.max(1, Number((scale.value + delta).toFixed(2))))
  scale.value = nextScale
  const [cx, cy] = clampOffsets(nextScale, offsetX.value, offsetY.value)
  offsetX.value = cx
  offsetY.value = cy
}

function rotateLeft() {
  isInteracting.value = false
  rotateDeg.value -= 90
  const [cx, cy] = clampOffsets(scale.value, offsetX.value, offsetY.value)
  offsetX.value = cx
  offsetY.value = cy
}

function rotateRight() {
  isInteracting.value = false
  rotateDeg.value += 90
  const [cx, cy] = clampOffsets(scale.value, offsetX.value, offsetY.value)
  offsetX.value = cx
  offsetY.value = cy
}

function toggleZoom() {
  isInteracting.value = false
  if (scale.value > 1.2) {
    scale.value = 1
    offsetX.value = 0
    offsetY.value = 0
  } else {
    scale.value = 2
  }
}

defineExpose({ rotateLeft, rotateRight, toggleZoom, canPage, cancelPagingGesture })
</script>

<template>
  <div
    ref="stageRef"
    class="viewer-image-stage relative flex-1 min-h-0 w-full flex items-center justify-center overflow-hidden touch-none select-none"
    @touchstart="onTouchStart"
    @touchmove.prevent="onTouchMove"
    @touchend="onTouchEnd"
    @touchcancel="onTouchCancel"
    @wheel.prevent="onWheel"
    @click="onStageClick"
  >
    <div class="viewer-image-canvas relative flex min-h-0 w-full items-center justify-center">
      <div
        v-if="loading && !imageUrl"
        role="status"
        class="absolute z-10 flex flex-col items-center gap-3 rounded-2xl bg-black/50 p-4 text-white/80 text-sm"
      >
        <k-preloader class="!h-7 !w-7" />
        正在加载图片…
      </div>

      <div v-if="errorText" class="absolute z-10 rounded-xl bg-black/65 p-4 text-center text-white/85 space-y-3" @click.stop @touchstart.stop @touchmove.stop @touchend.stop>
        <p class="text-sm">{{ errorText }}</p>
        <button
          type="button"
          class="min-h-11 rounded-full bg-white/15 px-5 py-2 text-sm text-white"
          @click="loadImage(originalRequested)"
        >
          重试
        </button>
      </div>

      <img
          v-if="imageUrl"
          :key="imageUrl"
          ref="imgRef"
          :src="imageUrl"
          :alt="props.node.name"
          class="max-h-full max-w-full object-contain will-change-transform"
          :class="{ 'viewer-image-settle': !isInteracting }"
          :style="imageStyle"
          draggable="false"
        />
    </div>

    <button v-if="canViewOriginal && imageUrl && chromeVisible && !errorText"
      type="button" :disabled="loading"
      class="absolute bottom-4 left-1/2 z-10 -translate-x-1/2 rounded-full bg-black/65 px-4 py-2 text-xs text-white disabled:opacity-70"
      @click.stop="loadImage(true)" @touchstart.stop @touchend.stop>
      {{ loading ? '正在加载高清图…' : '查看原图' }}
    </button>
    <LivePhotoOverlay
      :enabled="liveInspectReady"
      defer-playback
      :identity="`${props.node.spaceId}:${props.node.id}:${props.versionId ?? props.node.currentVersionId}`"
      :inspect="(retry) => mobileDriveApi.livePhoto(props.node, props.versionId ?? props.node.currentVersionId ?? undefined, retry)"
      :address="() => mobileDriveApi.livePhotoAddress(props.node, props.versionId ?? props.node.currentVersionId ?? undefined)"
      controls-offset="calc(var(--safe-top) + 4rem)"
      @gesture="(until) => { liveGestureUntil = until; clearSingleTapTimer() }"
    />

    <!-- 左右切换按钮（大屏/点击兜底） -->
    <button
      v-if="props.hasPrev"
      v-show="chromeVisible"
      type="button"
      class="viewer-icon-button absolute left-2 top-1/2 -translate-y-1/2 z-10 bg-black/45 text-white"
      aria-label="上一张"
      @click.stop="emit('prev')"
      @touchstart.stop
      @touchmove.stop
      @touchend.stop
    >
      <ChevronLeft :size="20" />
    </button>
    <button
      v-if="props.hasNext"
      v-show="chromeVisible"
      type="button"
      class="viewer-icon-button absolute right-2 top-1/2 -translate-y-1/2 z-10 bg-black/45 text-white"
      aria-label="下一张"
      @click.stop="emit('next')"
      @touchstart.stop
      @touchmove.stop
      @touchend.stop
    >
      <ChevronRight :size="20" />
    </button>
  </div>
</template>
