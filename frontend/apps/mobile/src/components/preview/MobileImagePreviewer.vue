<script setup lang="ts">
import { computed, nextTick, onBeforeUnmount, onMounted, ref, watch } from 'vue'
import { normalizeErrorMessage } from '@repo/drive-core/errors'
import { mobileDriveApi, type DriveNode } from '@/api/drive'
import { cachedNodeThumbnail } from '@/lib/thumb-cache'
import { imagePreviewCache, originalImageCache, previewImageKey } from '@/lib/image-preview-cache'
import { mobileMediaCache } from '@/lib/media-cache'
import { getServerOrigin } from '@/native/server-config'
import { userState } from '@/stores/user'
import { networkPrefs, networkStatus, getMobileThumbWidth } from '@/lib/network'
import { RequestError } from '@repo/session/request'
import LivePhotoOverlay from '@repo/ui/LivePhotoOverlay.vue'
import { kPreloader } from 'konsta/vue'

const props = withDefaults(
  defineProps<{
    node: DriveNode
    versionId?: string
    active?: boolean
    chromeVisible?: boolean
    privateMode?: boolean
    neighbors?: DriveNode[]
    allowCrossSpaceImages?: boolean
  }>(),
  { chromeVisible: true, active: true },
)

const emit = defineEmits<{
  'toggle-chrome': []
}>()

const stageRef = ref<HTMLElement | null>(null)
const loading = ref(true)
const showLoading = ref(false)
let loadingTimer: ReturnType<typeof setTimeout> | undefined

const errorText = ref('')
const imageUrl = ref<string | null>(null)
const retiringUrl = ref<string | null>(null)
const pendingUrl = ref<string | null>(null)
let retiringRafA = 0
let retiringRafB = 0
watch(() => props.active && loading.value && !imageUrl.value, waiting => {
  clearTimeout(loadingTimer)
  showLoading.value = false
  if (waiting) loadingTimer = setTimeout(() => { showLoading.value = true }, 380)
}, { immediate: true })
const renderUrls = computed(() =>
  [retiringUrl.value, imageUrl.value, pendingUrl.value].filter(
    (url, idx, arr): url is string => Boolean(url) && arr.indexOf(url) === idx,
  ),
)
let displayedQuality: 'thumbnail' | 'screen' | 'original' | undefined
let loadingActiveImage = false
let imageAbort: AbortController | undefined
let prefetchAbort: AbortController | undefined
const originalRequested = ref(false)
const originalReady = ref(false)
const liveInspectReady = ref(false)
const isJpeg = (node: DriveNode) => node.mimeType?.toLowerCase() === 'image/jpeg' && /\.jpe?g$/i.test(node.name)
const canViewOriginal = computed(() => isJpeg(props.node) && props.node.size > 512 * 1024 && !originalReady.value)
function cacheKey(node: DriveNode, version?: string, quality: 'screen' | 'original' = 'screen') {
  return previewImageKey(getServerOrigin(), userState.profile?.id ?? '', node, version, quality, Boolean(props.privateMode))
}
function clearRetiring() {
  if (retiringRafA) { cancelAnimationFrame(retiringRafA); retiringRafA = 0 }
  if (retiringRafB) { cancelAnimationFrame(retiringRafB); retiringRafB = 0 }
  if (retiringUrl.value) {
    URL.revokeObjectURL(retiringUrl.value)
    retiringUrl.value = null
  }
}
function seedThumbnail() {
  if (imageUrl.value || (props.versionId && props.versionId !== props.node.currentVersionId)) return
  const isPrivate = Boolean(props.privateMode || props.node.hidden)
  if (!isPrivate) {
    const version = props.versionId ?? props.node.currentVersionId ?? undefined
    // If a higher-resolution preview is already cached for this neighbor/active page,
    // bind it before the first paint so swiping lands on the crisp frame without swapping.
    const origKey = cacheKey(props.node, version, 'original')
    const cachedOrig = origKey ? originalImageCache.get(origKey) : undefined
    if (cachedOrig) {
      imageUrl.value = URL.createObjectURL(cachedOrig)
      displayedQuality = 'original'
      originalReady.value = true
      return
    }
    const scrKey = cacheKey(props.node, version, 'screen')
    const cachedScr = scrKey ? imagePreviewCache.get(scrKey) : undefined
    if (cachedScr) {
      imageUrl.value = URL.createObjectURL(cachedScr)
      displayedQuality = 'screen'
      return
    }
  }
  const thumbnail = cachedNodeThumbnail(props.node, isPrivate)
  if (!thumbnail) return
  // Bind the already-loaded list resource before the first paint; the next
  // quality layer is decoded without removing this image.
  imageUrl.value = URL.createObjectURL(thumbnail)
  displayedQuality = 'thumbnail'
}
let isMounted = false
let resolveMount: (() => void) | null = null
const mountedPromise = new Promise<void>((resolve) => { resolveMount = resolve })
onMounted(() => {
  isMounted = true
  resolveMount?.()
  resolveMount = null
})

function isRenderableImageBlob(blob: Blob | null | undefined): blob is Blob {
  if (!blob || blob.size === 0) return false
  const type = (blob.type || '').toLowerCase()
  if (type.startsWith('application/json') || type.startsWith('application/problem+json') || type.startsWith('text/')) {
    return false
  }
  return true
}

async function decodeImageElement(element: HTMLImageElement, signal: AbortSignal): Promise<void> {
  if (signal.aborted) return
  try {
    await element.decode()
    if (element.naturalWidth > 0) return
  } catch {
    if (signal.aborted) return
    if (element.complete && element.naturalWidth > 0) return
  }
  if (element.complete) {
    if (element.naturalWidth > 0) return
    throw new Error('图片解码失败')
  }
  await new Promise<void>((resolve, reject) => {
    const cleanup = () => {
      element.removeEventListener('load', onLoad)
      element.removeEventListener('error', onError)
      signal.removeEventListener('abort', onAbort)
    }
    const onLoad = () => {
      cleanup()
      if (element.naturalWidth > 0) resolve()
      else reject(new Error('图片解码失败'))
    }
    const onError = () => {
      cleanup()
      reject(new Error('图片解码失败'))
    }
    const onAbort = () => {
      cleanup()
      resolve()
    }
    element.addEventListener('load', onLoad, { once: true })
    element.addEventListener('error', onError, { once: true })
    signal.addEventListener('abort', onAbort, { once: true })
  })
}

function onImageElementError(url: string) {
  if (url === imageUrl.value) {
    URL.revokeObjectURL(url)
    imageUrl.value = null
    displayedQuality = undefined
  }
}

// Mount the next image as an invisible layer, decode the actual DOM element,
// then keep the previous layer painted underneath for two compositor frames
// after the new layer becomes visible so WebKit never flashes black on promotion.
async function replaceImage(blob: Blob, seq: number, signal: AbortSignal) {
  if (seq !== loadSeq || signal.aborted) return false
  if (!isRenderableImageBlob(blob)) throw new Error('图片数据无效')
  if (!isMounted) {
    await mountedPromise
    if (seq !== loadSeq || signal.aborted) return false
  }
  const url = URL.createObjectURL(blob)
  if (pendingUrl.value) URL.revokeObjectURL(pendingUrl.value)
  pendingUrl.value = url
  try {
    await nextTick()
    if (seq !== loadSeq || signal.aborted || pendingUrl.value !== url) return false
    const element = stageRef.value?.querySelector<HTMLImageElement>('img[data-pending-image]')
    if (!element) throw new Error('图片渲染失败')
    await decodeImageElement(element, signal)
    if (seq !== loadSeq || signal.aborted || pendingUrl.value !== url) return false
    const previous = imageUrl.value
    clearRetiring()
    if (previous) retiringUrl.value = previous
    imageUrl.value = url
    pendingUrl.value = null
    await nextTick()
    if (previous) {
      retiringRafA = requestAnimationFrame(() => {
        retiringRafA = 0
        retiringRafB = requestAnimationFrame(() => {
          retiringRafB = 0
          if (retiringUrl.value === previous) {
            retiringUrl.value = null
            URL.revokeObjectURL(previous)
          }
        })
      })
    }
    return true
  } finally {
    if (pendingUrl.value === url) pendingUrl.value = null
    if (imageUrl.value !== url && retiringUrl.value !== url) URL.revokeObjectURL(url)
  }
}
function isHeif(node: DriveNode): boolean {
  const name = (node.name || '').toLowerCase()
  const mime = (node.mimeType || '').toLowerCase()
  return name.endsWith('.heic') || name.endsWith('.heif') || mime.includes('heic') || mime.includes('heif')
}
async function fetchScreen(node: DriveNode, version: string | undefined, signal: AbortSignal): Promise<Blob> {
  return (isJpeg(node) || isHeif(node)) ? mobileDriveApi.screenImage(node, version, signal) : mobileDriveApi.imagePreview(node, version, signal)
}
async function prefetchNeighbors() {
  prefetchAbort?.abort()
  if (!props.active || !networkStatus.online || networkStatus.saveData || networkStatus.kind === 'cellular') return
  const abort = new AbortController()
  prefetchAbort = abort
  const screenGen = imagePreviewCache.generation()
  const origGen = originalImageCache.generation()
  for (const node of props.neighbors ?? []) {
    if (abort.signal.aborted) break
    if (props.privateMode || props.node.hidden || node.hidden || (!props.allowCrossSpaceImages && node.spaceId !== props.node.spaceId)) continue
    const version = node.currentVersionId ?? undefined
    const screenKey = cacheKey(node, version, 'screen')
    const originalKey = cacheKey(node, version, 'original')
    if (!screenKey || !originalKey || imagePreviewCache.get(screenKey) || originalImageCache.get(originalKey)) continue
    try {
      if (!await mobileDriveApi.imageCacheAllowed(node, version, abort.signal)) continue
      const blob = await fetchScreen(node, version, abort.signal)
      if (!abort.signal.aborted) {
        if (isJpeg(node) && node.size > 512 * 1024) imagePreviewCache.set(screenKey, blob, screenGen)
        else originalImageCache.set(originalKey, blob, origGen)
      }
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
  clearRetiring()
  if (imageUrl.value) URL.revokeObjectURL(imageUrl.value)
  if (pendingUrl.value) URL.revokeObjectURL(pendingUrl.value)
  imageUrl.value = null
  pendingUrl.value = null
  displayedQuality = undefined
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
  const img = stage?.querySelector<HTMLImageElement>('img[data-current-image]')
  if (!stage || !img) return [rawX, rawY]
  const stageW = stage.clientWidth
  const stageH = stage.clientHeight
  const boxW = img.offsetWidth || stageW
  const boxH = img.offsetHeight || stageH
  let renderedW = boxW
  let renderedH = boxH
  if (img.naturalWidth > 0 && img.naturalHeight > 0 && boxW > 0 && boxH > 0) {
    const ratio = img.naturalWidth / img.naturalHeight
    const boxRatio = boxW / boxH
    if (ratio > boxRatio) {
      renderedW = boxW
      renderedH = boxW / ratio
    } else {
      renderedH = boxH
      renderedW = boxH * ratio
    }
  }
  const rotated = Math.abs(rotateDeg.value % 180) === 90
  const baseW = rotated ? renderedH : renderedW
  const baseH = rotated ? renderedW : renderedH
  const maxX = Math.max(0, (baseW * nextScale - stageW) / 2)
  const maxY = Math.max(0, (baseH * nextScale - stageH) / 2)
  return [Math.min(maxX, Math.max(-maxX, rawX)), Math.min(maxY, Math.max(-maxY, rawY))]
}

async function loadImage(original = false) {
  const seq = ++loadSeq
  const startedActive = props.active
  loadingActiveImage = startedActive
  imageAbort?.abort()
  prefetchAbort?.abort()
  const abort = new AbortController()
  imageAbort = abort
  loading.value = true
  errorText.value = ''
  originalRequested.value = original
  const node = props.node
  const version = props.versionId ?? node.currentVersionId ?? undefined
  const screenKey = cacheKey(node, version, 'screen')
  const originalKey = cacheKey(node, version, 'original')
  const screenGeneration = imagePreviewCache.generation()
  const originalGeneration = originalImageCache.generation()
  const stale = () => seq !== loadSeq || abort.signal.aborted
  try {
    seedThumbnail()
    if (!startedActive) {
      if (!imageUrl.value && networkStatus.online && !props.versionId) {
        const blob = await mobileDriveApi.thumbnail(node.spaceId, node.id, getMobileThumbWidth(networkPrefs, networkStatus), version, abort.signal)
        if (!stale() && blob.size && await replaceImage(blob, seq, abort.signal)) displayedQuality = 'thumbnail'
      }
      return
    }
    // Cache authorization is separate from bytes. Never treat a cached blob
    // as proof that a previously shared/hidden resource is still accessible.
    let allowed = false
    let offlineCacheHit = false
    if (screenKey && originalKey) {
      try { allowed = await mobileDriveApi.imageCacheAllowed(node, version, abort.signal) }
      catch (err) {
        if (stale()) return
        if (err instanceof RequestError && [401, 403, 404].some(status => status === err.httpStatus || status === err.code)) throw err
        // 网络不可用时保留本地已缓存的非私密图片，允许离线查看
        if (displayedQuality === 'screen' || displayedQuality === 'original') {
          offlineCacheHit = true
        }
      }
      if (stale()) return
      if (!allowed && !offlineCacheHit) {
        imagePreviewCache.remove(screenKey)
        originalImageCache.remove(originalKey)
        if (displayedQuality === 'screen' || displayedQuality === 'original') revokeCurrentUrl()
      }
    }
    if (offlineCacheHit || (allowed && (displayedQuality === 'original' || !original && displayedQuality === 'screen'))) {
      liveInspectReady.value = true
      if (!props.versionId) void prefetchNeighbors()
      return
    }
    // Once explicitly viewed, keep full resolution on subsequent visits. For
    // non-JPEG formats the normal preview is already the original-compatible image.
    let cachedOriginal = allowed && originalKey ? originalImageCache.get(originalKey) : undefined
    let cachedScreen = !original && allowed && screenKey ? imagePreviewCache.get(screenKey) : undefined
    if (allowed && !cachedOriginal && originalKey) {
      const persistedOrig = await mobileMediaCache.get('image', originalKey)
      if (stale()) return
      if (persistedOrig) {
        originalImageCache.set(originalKey, persistedOrig, originalGeneration)
        cachedOriginal = persistedOrig
      }
    }
    if (!original && allowed && !cachedOriginal && !cachedScreen && screenKey) {
      const persistedScreen = await mobileMediaCache.get('image', screenKey)
      if (stale()) return
      if (persistedScreen) {
        imagePreviewCache.set(screenKey, persistedScreen, screenGeneration)
        cachedScreen = persistedScreen
      }
    }
    let quality: 'original' | 'screen' = original || cachedOriginal || !isJpeg(node) || node.size <= 512 * 1024 ? 'original' : 'screen'
    let blob = cachedOriginal ?? (quality === 'screen' ? cachedScreen : undefined)
    let fromCache = Boolean(blob)
    if (blob && !isRenderableImageBlob(blob)) {
      if (quality === 'original' && originalKey) {
        originalImageCache.remove(originalKey)
        void mobileMediaCache.remove('image', originalKey)
      }
      if (quality === 'screen' && screenKey) {
        imagePreviewCache.remove(screenKey)
        void mobileMediaCache.remove('image', screenKey)
      }
      blob = undefined
      fromCache = false
    }
    const fetchFresh = async (targetQuality: 'original' | 'screen'): Promise<Blob> => {
      if (targetQuality === 'original') {
        return mobileDriveApi.imagePreview(node, version, abort.signal)
      }
      try {
        const screenBlob = await fetchScreen(node, version, abort.signal)
        if (isRenderableImageBlob(screenBlob)) return screenBlob
      } catch (screenErr) {
        if (stale()) throw screenErr
        if (screenErr instanceof RequestError && [401, 403, 404].some(status => status === screenErr.httpStatus || status === screenErr.code)) {
          throw screenErr
        }
      }
      quality = 'original'
      return mobileDriveApi.imagePreview(node, version, abort.signal)
    }
    if (!blob) blob = await fetchFresh(quality)
    if (stale()) return
    let rendered = false
    try {
      rendered = await replaceImage(blob, seq, abort.signal)
    } catch (decodeErr) {
      if (stale()) return
      if (fromCache) {
        // Cached bytes failed to decode (e.g. stale/corrupt local cache) -> evict and retry from network.
        if (quality === 'original' && originalKey) {
          originalImageCache.remove(originalKey)
          void mobileMediaCache.remove('image', originalKey)
        }
        if (quality === 'screen' && screenKey) {
          imagePreviewCache.remove(screenKey)
          void mobileMediaCache.remove('image', screenKey)
        }
        fromCache = false
        blob = await fetchFresh(quality)
        if (stale()) return
        rendered = await replaceImage(blob, seq, abort.signal)
      } else if (quality === 'screen') {
        quality = 'original'
        blob = await mobileDriveApi.imagePreview(node, version, abort.signal)
        if (stale()) return
        rendered = await replaceImage(blob, seq, abort.signal)
      } else {
        throw decodeErr
      }
    }
    if (!rendered || stale()) return
    // Cache only verified, successfully decoded image bytes.
    if (allowed && !fromCache && isRenderableImageBlob(blob)) {
      if (quality === 'original' && originalKey) {
        originalImageCache.set(originalKey, blob, originalGeneration)
        void mobileMediaCache.set('image', originalKey, blob)
      }
      if (quality === 'screen' && screenKey) {
        imagePreviewCache.set(screenKey, blob, screenGeneration)
        void mobileMediaCache.set('image', screenKey, blob)
      }
    }
    displayedQuality = quality
    originalReady.value = quality === 'original'
    liveInspectReady.value = true
    if (!props.privateMode && !props.versionId) void prefetchNeighbors()
  } catch (err) {
    if (stale()) return
    if (err instanceof RequestError && [401, 403, 404].some(status => status === err.httpStatus || status === err.code)) {
      revokeCurrentUrl()
      if (screenKey) imagePreviewCache.remove(screenKey)
      if (originalKey) originalImageCache.remove(originalKey)
    }
    if (props.active) errorText.value = normalizeErrorMessage(err, '加载图片失败')
  } finally {
    if (seq === loadSeq) {
      loading.value = false
      loadingActiveImage = false
      // Do not abort the adjacent thumbnail just as its page becomes visible.
      if (!startedActive && props.active && !abort.signal.aborted) void loadImage()
    }
  }
}

watch(() => [props.node.spaceId, props.node.id, props.versionId ?? props.node.currentVersionId ?? props.node.revision, props.node.hidden, props.privateMode] as const,
  () => {
    clearSingleTapTimer()
    resetTransform()
    revokeCurrentUrl()
    originalReady.value = false
    liveInspectReady.value = false
    void loadImage()
  }, { immediate: true })
watch(() => props.active, active => {
  clearSingleTapTimer()
  if (!active) {
    liveInspectReady.value = false
    resetTransform()
    // Do not start another load simply because the page is now adjacent.
    // Keep any existing image and let its authorized request finish.
    prefetchAbort?.abort()
    return
  }
  if (!loadingActiveImage && !loading.value) void loadImage()
})

onBeforeUnmount(() => {
  loadSeq += 1
  resolveMount?.()
  resolveMount = null
  imageAbort?.abort()
  prefetchAbort?.abort()
  clearTimeout(loadingTimer)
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
  if (e.touches.length >= 2 || scale.value > 1.02) {
    isInteracting.value = true
  }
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
    if (!isInteracting.value) isInteracting.value = true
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
      if (!isInteracting.value) isInteracting.value = true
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

  if (isInteracting.value) isInteracting.value = false

  // 松手后平滑回弹至合法缩放与边界范围
  if (scale.value !== 1 || offsetX.value !== 0 || offsetY.value !== 0) {
    const clampedScale = Math.min(4, Math.max(1, scale.value))
    scale.value = clampedScale
    const [cx, cy] = clampOffsets(clampedScale, offsetX.value, offsetY.value)
    offsetX.value = cx
    offsetY.value = cy
  }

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

async function loadLiveVideoBlob(): Promise<Blob | null> {
  const version = props.versionId ?? props.node.currentVersionId ?? undefined
  const canPersist = !props.privateMode && !props.node.hidden
  const liveKey = canPersist ? `${getServerOrigin()}|${userState.profile?.id ?? ''}|${props.node.spaceId}|${props.node.id}|${version ?? ''}` : ''
  if (liveKey) {
    const cached = await mobileMediaCache.get('live', liveKey)
    if (cached && cached.size > 0) return cached
  }
  const address = await mobileDriveApi.livePhotoAddress(props.node, version)
  const res = await fetch(address, { credentials: 'include' })
  if (!res.ok) throw new Error(`HTTP ${res.status}`)
  const blob = await res.blob()
  if (blob.size > 0 && liveKey) {
    void mobileMediaCache.set('live', liveKey, blob)
  }
  return blob.size > 0 ? blob : null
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
        v-if="active && showLoading && loading && !imageUrl"
        role="status"
        class="absolute z-10 flex flex-col items-center gap-3 rounded-2xl bg-black/50 p-4 text-white/80 text-sm"
      >
        <k-preloader class="!h-7 !w-7" />
        正在加载图片…
      </div>

      <div v-if="active && errorText" class="absolute z-10 rounded-xl bg-black/65 p-4 text-center text-white/85 space-y-3" @click.stop @touchstart.stop @touchmove.stop @touchend.stop>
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
          v-for="url in renderUrls"
          :key="url"
          :src="url"
          :data-current-image="url === imageUrl ? '' : undefined"
          :data-pending-image="url === pendingUrl ? '' : undefined"
          :alt="props.node.name"
          class="viewer-image-layer h-full w-full object-contain will-change-transform"
          :class="{
            'viewer-image-settle': !isInteracting,
            'viewer-image-retiring': url === retiringUrl,
            'viewer-image-current': url === imageUrl,
            'viewer-image-pending': url === pendingUrl,
          }"
          :style="imageStyle"
          draggable="false"
          @error="onImageElementError(url)"
        />
      <LivePhotoOverlay
        v-if="active"
        :enabled="liveInspectReady"
        :identity="`${props.node.spaceId}:${props.node.id}:${props.versionId ?? props.node.currentVersionId}`"
        :inspect="(retry) => mobileDriveApi.livePhoto(props.node, props.versionId ?? props.node.currentVersionId ?? undefined, retry)"
        :address="() => mobileDriveApi.livePhotoAddress(props.node, props.versionId ?? props.node.currentVersionId ?? undefined)"
        :load-video-blob="loadLiveVideoBlob"
        controls-offset="0.5rem"
        @gesture="(until) => { liveGestureUntil = until; clearSingleTapTimer() }"
      />
    </div>

    <button v-if="active && canViewOriginal && imageUrl && chromeVisible && !errorText"
      type="button" :disabled="loading"
      class="absolute bottom-4 left-1/2 z-10 -translate-x-1/2 rounded-full bg-black/65 px-4 py-2 text-xs text-white disabled:opacity-70"
      @click.stop="loadImage(true)" @touchstart.stop @touchend.stop>
      {{ loading && originalRequested ? '正在加载原图…' : '查看原图' }}
    </button>

  </div>
</template>
