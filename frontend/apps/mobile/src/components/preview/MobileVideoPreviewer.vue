<script setup lang="ts">
import { computed, nextTick, onBeforeUnmount, ref, watch } from 'vue'
import IosButton from '@/components/ios/IosButton.vue'
import { cachedNodeThumbnail } from '@/lib/thumb-cache'
import { Loader2, Maximize2, Pause, Play, RefreshCw, WifiOff, X } from '@lucide/vue'
import { formatBytes } from '@repo/drive-core/format'
import { createProgressReporter, formatResumePrompt, shouldPromptResume } from '@repo/drive-core/progress'
import {
  attachHlsPlayback,
  supportsNativeHls,
  type VideoAssetType,
} from '@repo/drive-core/video-streaming'
import { mobileDriveApi, type DriveNode } from '@/api/drive'
import { formatMediaTime } from '@/lib/archive-tree'
import { getMobileThumbWidth, networkPrefs, networkStatus, shouldWarnVideoOnNetwork } from '@/lib/network'
import { openNativeVideoPlayer, supportsNativeVideoPlayer } from '@/native/video-player'

type PlaybackPhase = 'idle' | 'loading' | 'ready' | 'playing' | 'buffering' | 'paused' | 'error'

const props = withDefaults(
  defineProps<{
    node: DriveNode
    versionId?: string
    privateMode?: boolean
    active?: boolean
    initialPreview?: Blob
  }>(),
  { active: true },
)

const emit = defineEmits<{
  'toggle-chrome': []
  download: []
}>()

const VIDEO_RATES = [0.5, 0.75, 1, 1.25, 1.5, 2] as const

const nativePlayerAvailable = supportsNativeVideoPlayer()
const videoRef = ref<HTMLVideoElement | null>(null)
const scrubTrackRef = ref<HTMLElement | null>(null)

const phase = ref<PlaybackPhase>('idle')
const videoMounted = ref(false)
const firstFrame = ref(false)
const needsCellularConfirm = ref(false)
const retrying = ref(false)
const playbackError = ref('')
const posterUrl = ref('')
const controlsVisible = ref(true)
const currentTime = ref(0)
const duration = ref(0)
const bufferedEnd = ref(0)
const scrubbing = ref(false)
const scrubPreviewTime = ref(0)
const currentRate = ref(1)
const rateMenuOpen = ref(false)
const gestureBadge = ref('')
const resumePromptSec = ref<number | null>(null)
const launchingNative = ref(false)
const loadingStatusText = ref('正在加载视频…')
const qualityMode = ref<'AUTO' | 'ORIGINAL'>('AUTO')
const hasPreviewVariant = ref(false)
const nativeDirectOnly = ref(nativePlayerAvailable)

let runSeq = 0
let posterSeq = 0
let posterAbort: AbortController | undefined
let waitingTimer: ReturnType<typeof setTimeout> | undefined
let controlsHideTimer: ReturnType<typeof setTimeout> | undefined
let longPressTimer: ReturnType<typeof setTimeout> | undefined
let seekUnlockTimer: ReturnType<typeof setTimeout> | undefined
let disposeHls: (() => void) | undefined
let activeAsset: VideoAssetType = 'ORIGINAL'
let activeStreamUrl = ''
let pendingStartPos = 0
let savedResumePosition: number | null = null
let resumePromptEvaluated = false
let seekLocked = false
let wasPlayingBeforeScrub = false
let speedBoosting = false
let prevRate = 1
let pressTracking = false
let pressStartX = 0
let pressStartY = 0
let suppressNextTap = false
let progressNode = { spaceId: props.node.spaceId, id: props.node.id }

const progressReporter = createProgressReporter(
  (sec) => mobileDriveApi.saveProgress(progressNode.spaceId, progressNode.id, 'VIDEO', sec),
  { intervalMs: 10_000 },
)

const displayedTime = computed(() => (scrubbing.value ? scrubPreviewTime.value : currentTime.value))
const progressPercent = computed(() => (duration.value > 0 ? Math.min(100, Math.max(0, (displayedTime.value / duration.value) * 100)) : 0))
const bufferedPercent = computed(() => (duration.value > 0 ? Math.min(100, Math.max(0, (bufferedEnd.value / duration.value) * 100)) : 0))
const showSingleSpinner = computed(
  () => props.active && !needsCellularConfirm.value && (phase.value === 'loading' || phase.value === 'buffering' || launchingNative.value),
)
const showCenterAction = computed(() => {
  if (!props.active || needsCellularConfirm.value || showSingleSpinner.value || phase.value === 'error' || phase.value === 'idle') return false
  if (nativeDirectOnly.value) return true
  if (phase.value === 'ready' || phase.value === 'paused') return true
  return phase.value === 'playing' && controlsVisible.value
})
const showBottomControls = computed(
  () => !nativeDirectOnly.value && props.active && videoMounted.value && !needsCellularConfirm.value && phase.value !== 'error' && (controlsVisible.value || phase.value === 'paused' || phase.value === 'ready' || scrubbing.value || rateMenuOpen.value),
)
const showNativeFooter = computed(
  () => nativeDirectOnly.value && props.active && !needsCellularConfirm.value && !showSingleSpinner.value && phase.value !== 'error' && phase.value !== 'idle',
)

function resolveVideoMime(name: string, mimeType?: string | null): string {
  if (activeAsset === 'VIDEO_MP4') return 'video/mp4'
  if (activeAsset === 'VIDEO_HLS') return 'application/vnd.apple.mpegurl'
  const clean = mimeType?.split(';')[0]?.trim().toLowerCase()
  if (clean && clean !== 'application/octet-stream') return clean
  const ext = name.toLowerCase().split('.').pop() ?? ''
  if (ext === 'mov') return 'video/quicktime'
  if (ext === 'mp4' || ext === 'm4v') return 'video/mp4'
  if (ext === 'webm') return 'video/webm'
  if (ext === 'mkv') return 'video/x-matroska'
  return 'video/mp4'
}

function clearTimers() {
  if (waitingTimer) { clearTimeout(waitingTimer); waitingTimer = undefined }
  if (controlsHideTimer) { clearTimeout(controlsHideTimer); controlsHideTimer = undefined }
  if (seekUnlockTimer) { clearTimeout(seekUnlockTimer); seekUnlockTimer = undefined }
  clearLongPress()
}

function clearLongPress() {
  if (longPressTimer) { clearTimeout(longPressTimer); longPressTimer = undefined }
  pressTracking = false
  window.removeEventListener('touchend', onStageTouchEnd, true)
  window.removeEventListener('touchcancel', onStageTouchEnd, true)
}

function scheduleHideControls() {
  if (controlsHideTimer) clearTimeout(controlsHideTimer)
  if (phase.value !== 'playing' || scrubbing.value || rateMenuOpen.value) return
  controlsHideTimer = setTimeout(() => {
    if (phase.value === 'playing' && !scrubbing.value && !rateMenuOpen.value) {
      controlsVisible.value = false
    }
  }, 3000)
}

function clearPoster() {
  posterAbort?.abort()
  posterAbort = undefined
  if (posterUrl.value) {
    URL.revokeObjectURL(posterUrl.value)
    posterUrl.value = ''
  }
}

async function ensurePoster() {
  const seq = ++posterSeq
  clearPoster()
  if (props.versionId && props.versionId !== props.node.currentVersionId) return
  const isPrivate = Boolean(props.privateMode || props.node.hidden)
  const immediate = props.initialPreview ?? cachedNodeThumbnail(props.node, isPrivate)
  if (immediate && immediate.size > 0) {
    posterUrl.value = URL.createObjectURL(immediate)
    return
  }
  if (!networkStatus.online) return
  const abort = new AbortController()
  posterAbort = abort
  const width = Math.max(480, getMobileThumbWidth(networkPrefs, networkStatus))
  try {
    const blob = await mobileDriveApi.thumbnail(
      props.node.spaceId,
      props.node.id,
      width,
      props.versionId ?? props.node.currentVersionId ?? undefined,
      abort.signal,
    )
    if (seq !== posterSeq || abort.signal.aborted || !blob.size || !blob.type.startsWith('image/')) return
    posterUrl.value = URL.createObjectURL(blob)
  } catch {
    // Poster fetch is independent of playback.
  }
}

function teardownVideo() {
  clearTimers()
  disposeHls?.()
  disposeHls = undefined
  progressReporter.flush()
  progressReporter.reset()
  const el = videoRef.value
  if (el) {
    try { el.pause() } catch { /* ignore */ }
    try {
      el.removeAttribute('src')
      el.load()
    } catch { /* ignore */ }
  }
  videoMounted.value = false
  firstFrame.value = false
  currentTime.value = 0
  duration.value = 0
  bufferedEnd.value = 0
  scrubbing.value = false
  seekLocked = false
  wasPlayingBeforeScrub = false
  pendingStartPos = 0
  rateMenuOpen.value = false
  gestureBadge.value = ''
  resumePromptSec.value = null
  savedResumePosition = null
  resumePromptEvaluated = false
  speedBoosting = false
}

function evaluateResumePrompt() {
  if (savedResumePosition === null || resumePromptEvaluated) return
  if (!Number.isFinite(duration.value) || duration.value <= 0) return
  resumePromptEvaluated = true
  if (shouldPromptResume('VIDEO', savedResumePosition, duration.value)) {
    resumePromptSec.value = savedResumePosition
  }
}

function describeMediaError(code?: number): string {
  switch (code) {
    case 1:
      return '视频加载被中断，请重试'
    case 2:
      return '网络连接不稳定，无法从存储读取该视频，请检查网络后重试'
    case 3:
    case 4:
      return nativePlayerAvailable
        ? '内置播放器不支持该视频编码，请点击「系统播放器播放」'
        : '当前浏览器暂不支持该视频格式或编码，建议下载原件观看'
    default:
      return '视频加载失败，可能是当前网络或存储连接不稳定，请重试'
  }
}

function failPlayback(message: string) {
  clearTimers()
  disposeHls?.()
  disposeHls = undefined
  playbackError.value = message
  phase.value = 'error'
  controlsVisible.value = true
}

/**
 * 存储即源站：视频在 R2 / OSS / S3 就直接从源站拉取，在服务器本地就从服务器拉取；
 * 彻底移除超时切代理、看门狗强杀与失败死循环，明确区分网络异常与格式不支持。
 */
async function startPlaybackFlow(bypassCellular = false, startPos = 0) {
  const seq = ++runSeq
  teardownVideo()
  progressNode = { spaceId: props.node.spaceId, id: props.node.id }
  playbackError.value = ''
  activeAsset = 'ORIGINAL'
  activeStreamUrl = ''
  nativeDirectOnly.value = false
  pendingStartPos = startPos

  if (!props.active) {
    phase.value = 'idle'
    return
  }

  if (!bypassCellular && shouldWarnVideoOnNetwork(networkPrefs, networkStatus)) {
    needsCellularConfirm.value = true
    phase.value = 'idle'
    return
  }

  needsCellularConfirm.value = false
  phase.value = 'loading'
  loadingStatusText.value = nativePlayerAvailable ? '正在准备播放…' : '正在加载视频…'
  controlsVisible.value = true

  const progressPromise = startPos <= 0
    ? mobileDriveApi
        .getProgress(props.node.spaceId, props.node.id)
        .then((saved) => {
          if (seq !== runSeq || !saved || saved.progressType !== 'VIDEO') return null
          savedResumePosition = saved.positionValue
          if (!nativePlayerAvailable) evaluateResumePrompt()
          return saved.positionValue
        })
        .catch(() => null)
    : Promise.resolve(startPos)

  const versionId = props.versionId ?? props.node.currentVersionId ?? undefined
  let ticket
  try {
    ticket = await mobileDriveApi.streamTicket(props.node.spaceId, props.node.id, {
      versionId,
      assetType: 'ORIGINAL',
      forceProxy: false,
      quality: qualityMode.value,
    })
  } catch {
    if (seq !== runSeq) return
    failPlayback('获取视频播放地址失败，请检查网络后重试')
    return
  }
  if (seq !== runSeq) return

  const resolvedAsset: VideoAssetType = ticket.assetType ?? 'ORIGINAL'
  activeAsset = resolvedAsset
  activeStreamUrl = ticket.streamUrl
  if (resolvedAsset === 'VIDEO_MP4') hasPreviewVariant.value = true

  // iOS 原生 App：所有视频统一直接交由系统原生 AVPlayerViewController 播放，
  // 彻底避免 WKWebView 内置 <video> 对大视频缓冲卡死与编码受限问题；自定义 H5 播放器仅在非原生环境使用。
  if (nativePlayerAvailable) {
    nativeDirectOnly.value = true
    const resumedPos = await Promise.race([
      progressPromise,
      new Promise<null>(resolve => setTimeout(() => resolve(null), 250)),
    ])
    if (seq !== runSeq) return
    const initialPos = startPos > 0 ? startPos : (resumedPos && resumedPos > 5 ? resumedPos : 0)
    if (initialPos > 0) currentTime.value = initialPos
    phase.value = 'ready'
    controlsVisible.value = true
    void launchNativePlayback(seq, initialPos)
    return
  }

  videoMounted.value = true
  await nextTick()
  const el = videoRef.value
  if (!el || seq !== runSeq) return

  el.muted = false
  el.defaultPlaybackRate = currentRate.value
  el.playbackRate = currentRate.value

  const isHls = resolvedAsset === 'VIDEO_HLS'
  if (isHls && !supportsNativeHls(el)) {
    try {
      el.removeAttribute('src')
      const dispose = await attachHlsPlayback(el, ticket.streamUrl, (reason) => {
        if (seq !== runSeq) return
        failPlayback(
          reason === 'media'
            ? '当前设备暂不支持该视频编码，建议下载原件观看'
            : '网络连接不稳定，无法加载视频流，请检查网络后重试',
        )
      })
      if (seq !== runSeq || videoRef.value !== el) {
        dispose()
        return
      }
      disposeHls = dispose
    } catch {
      if (seq !== runSeq) return
      failPlayback('当前浏览器暂不支持该流式视频格式，建议下载原件观看')
      return
    }
  } else {
    el.src = ticket.streamUrl
    el.load()
  }
}

async function handleRetryPlayback() {
  if (retrying.value) return
  retrying.value = true
  try {
    await startPlaybackFlow(true, currentTime.value)
  } finally {
    retrying.value = false
  }
}

function playVideoNow() {
  if (nativeDirectOnly.value && nativePlayerAvailable) {
    void launchNativePlayback()
    return
  }
  const el = videoRef.value
  if (!el) return
  el.muted = false
  el.playbackRate = currentRate.value
  const promise = el.play()
  if (promise && typeof promise.then === 'function') {
    promise.then(() => {
      if (el.readyState >= 3) {
        firstFrame.value = true
        phase.value = 'playing'
        scheduleHideControls()
      } else {
        phase.value = 'buffering'
        loadingStatusText.value = '正在缓冲视频…'
      }
    }).catch((err: unknown) => {
      const name = (err as { name?: string } | null)?.name
      if (name === 'NotAllowedError') {
        phase.value = 'ready'
        controlsVisible.value = true
      } else if (el.error) {
        failPlayback(describeMediaError(el.error.code))
      } else {
        phase.value = 'paused'
        controlsVisible.value = true
      }
    })
  } else {
    if (el.readyState >= 3) {
      firstFrame.value = true
      phase.value = 'playing'
      scheduleHideControls()
    } else {
      phase.value = 'buffering'
      loadingStatusText.value = '正在缓冲视频…'
    }
  }
}

function togglePlayPause() {
  if (nativeDirectOnly.value && nativePlayerAvailable) {
    void launchNativePlayback()
    return
  }
  const el = videoRef.value
  if (!el || phase.value === 'error') return
  rateMenuOpen.value = false
  if (el.paused || el.ended) {
    if (el.ended) el.currentTime = 0
    playVideoNow()
  } else {
    el.pause()
    phase.value = 'paused'
    controlsVisible.value = true
    if (controlsHideTimer) clearTimeout(controlsHideTimer)
  }
}

function onStageClick() {
  if (suppressNextTap) {
    suppressNextTap = false
    return
  }
  if (rateMenuOpen.value) {
    rateMenuOpen.value = false
    return
  }
  if (phase.value === 'ready' || phase.value === 'paused') {
    playVideoNow()
    return
  }
  if (phase.value === 'playing' || phase.value === 'buffering') {
    controlsVisible.value = !controlsVisible.value
    if (controlsVisible.value) scheduleHideControls()
  }
}

function toggleQualityMode() {
  const next = qualityMode.value === 'ORIGINAL' ? 'AUTO' : 'ORIGINAL'
  qualityMode.value = next
  const pos = videoRef.value ? Number(videoRef.value.currentTime || 0) : currentTime.value
  void startPlaybackFlow(true, pos)
}

function applyPlaybackRate(rate: number) {
  currentRate.value = rate
  rateMenuOpen.value = false
  const el = videoRef.value
  if (el) {
    el.defaultPlaybackRate = rate
    el.playbackRate = rate
  }
  scheduleHideControls()
}

function resumeVideoFromSaved() {
  const el = videoRef.value
  if (!el || resumePromptSec.value === null) return
  const target = resumePromptSec.value
  resumePromptSec.value = null
  seekToTarget(target, true)
}

async function launchNativePlayback(seq = runSeq, explicitStartPos?: number) {
  if (!nativePlayerAvailable || launchingNative.value || seq !== runSeq) return
  launchingNative.value = true
  playbackError.value = ''
  loadingStatusText.value = '正在打开系统播放器…'
  const el = videoRef.value
  const startPos = explicitStartPos !== undefined
    ? Math.max(0, explicitStartPos)
    : (el ? Number(el.currentTime || 0) : currentTime.value)
  const rate = currentRate.value || 1
  if (el && !el.paused) {
    try { el.pause() } catch { /* ignore */ }
  }
  try {
    const versionId = props.versionId ?? props.node.currentVersionId ?? undefined
    let url = activeStreamUrl
    if (!url) {
      loadingStatusText.value = '正在获取播放地址…'
      const ticket = await mobileDriveApi.streamTicket(props.node.spaceId, props.node.id, {
        versionId,
        assetType: activeAsset,
        forceProxy: false,
        quality: qualityMode.value,
      })
      if (seq !== runSeq) return
      url = ticket.streamUrl
      activeStreamUrl = url
      activeAsset = ticket.assetType ?? activeAsset
      if (activeAsset === 'VIDEO_MP4') hasPreviewVariant.value = true
      loadingStatusText.value = '正在打开系统播放器…'
    }
    const result = await openNativeVideoPlayer({
      url,
      mimeType: resolveVideoMime(props.node.name, props.node.mimeType),
      startPosition: startPos,
      playbackRate: rate,
    })
    if (seq !== runSeq) return
    if (Number.isFinite(result.duration) && result.duration > 0) {
      duration.value = result.duration
    }
    if (result.currentTime >= 1 || result.ended) {
      const nextPos = result.ended ? 0 : result.currentTime
      currentTime.value = nextPos
      if (el && !result.ended) {
        try { el.currentTime = nextPos } catch { /* ignore */ }
      }
      void mobileDriveApi.saveProgress(props.node.spaceId, props.node.id, 'VIDEO', nextPos).catch(() => undefined)
    }
    if (result.failed) {
      failPlayback(result.error?.trim() || '系统播放器加载失败，可能是网络或存储连接不稳定，请重试')
      return
    }
    phase.value = 'paused'
    controlsVisible.value = true
  } catch (err: unknown) {
    if (seq !== runSeq) return
    const msg = err instanceof Error ? err.message : ''
    if (nativeDirectOnly.value) {
      failPlayback(msg || '无法打开系统播放器，请重试或下载原件')
    }
  } finally {
    launchingNative.value = false
  }
}

function handleFullscreen() {
  rateMenuOpen.value = false
  if (nativePlayerAvailable) {
    void launchNativePlayback()
    return
  }
  const el = videoRef.value as (HTMLVideoElement & { webkitEnterFullscreen?: () => void }) | null
  if (!el) return
  if (typeof el.requestFullscreen === 'function') {
    void el.requestFullscreen().catch(() => undefined)
  } else if (typeof el.webkitEnterFullscreen === 'function') {
    el.webkitEnterFullscreen()
  }
}

function clearWaitingTimer() {
  if (waitingTimer) {
    clearTimeout(waitingTimer)
    waitingTimer = undefined
  }
}

function onVideoLoadedMetadata() {
  const el = videoRef.value
  if (!el) return
  if (Number.isFinite(el.duration) && el.duration > 0) {
    duration.value = el.duration
    evaluateResumePrompt()
  }
  if (pendingStartPos > 0 && Number.isFinite(el.duration) && pendingStartPos < el.duration - 1) {
    const target = pendingStartPos
    pendingStartPos = 0
    seekToTarget(target, true)
    return
  }
  pendingStartPos = 0
  playVideoNow()
}

function onVideoLoadedData() {
  const el = videoRef.value
  if (!el) return
  if (el.videoWidth > 0 && el.videoHeight > 0) {
    firstFrame.value = true
  }
  if (phase.value === 'loading' && el.paused) {
    phase.value = 'ready'
    controlsVisible.value = true
  }
}

function onVideoPlaying() {
  clearWaitingTimer()
  firstFrame.value = true
  phase.value = 'playing'
  scheduleHideControls()
}

function onVideoWaiting() {
  if (phase.value === 'error' || phase.value === 'paused' || scrubbing.value) return
  clearWaitingTimer()
  waitingTimer = setTimeout(() => {
    waitingTimer = undefined
    const el = videoRef.value
    if (el && !el.paused && el.readyState < 3 && phase.value !== 'error') {
      loadingStatusText.value = '正在缓冲…'
      phase.value = 'buffering'
    }
  }, 300)
}

function onVideoCanPlay() {
  clearWaitingTimer()
  const el = videoRef.value
  if (!el || phase.value === 'error') return
  if (el.videoWidth > 0 && el.videoHeight > 0) firstFrame.value = true
  if (phase.value === 'buffering' && !el.paused && !scrubbing.value) {
    phase.value = 'playing'
    scheduleHideControls()
  } else if (phase.value === 'loading' && el.paused) {
    phase.value = 'ready'
    controlsVisible.value = true
  }
}

function onVideoPause() {
  clearWaitingTimer()
  progressReporter.flush()
  if (scrubbing.value) return
  if (phase.value === 'playing' || phase.value === 'buffering') {
    phase.value = 'paused'
    controlsVisible.value = true
    if (controlsHideTimer) clearTimeout(controlsHideTimer)
  }
}

function onVideoEnded() {
  clearWaitingTimer()
  progressReporter.flush()
  phase.value = 'paused'
  controlsVisible.value = true
  if (controlsHideTimer) clearTimeout(controlsHideTimer)
}

function onVideoSeeking() {
  if (phase.value !== 'error' && !scrubbing.value) {
    phase.value = 'buffering'
  }
}

function onVideoSeeked() {
  if (seekUnlockTimer) {
    clearTimeout(seekUnlockTimer)
    seekUnlockTimer = undefined
  }
  seekLocked = false
  const el = videoRef.value
  if (!el) return
  if (Number.isFinite(el.currentTime)) {
    currentTime.value = el.currentTime
  }
  updateBuffered(el)
  if (wasPlayingBeforeScrub) {
    wasPlayingBeforeScrub = false
    playVideoNow()
  } else if (phase.value === 'buffering') {
    phase.value = el.paused ? 'paused' : 'playing'
  }
}

function onVideoTimeUpdate() {
  const el = videoRef.value
  if (!el || scrubbing.value || seekLocked || el.seeking) return
  const sec = Number(el.currentTime)
  if (Number.isFinite(sec)) {
    currentTime.value = sec
    if (sec > 0 && (phase.value === 'buffering' || phase.value === 'loading') && !el.paused) {
      firstFrame.value = true
      phase.value = 'playing'
      scheduleHideControls()
    }
    if (sec >= 1) progressReporter.report(sec)
  }
  if (Number.isFinite(el.duration) && el.duration > 0) {
    duration.value = el.duration
  }
  updateBuffered(el)
}

function onVideoProgress() {
  if (videoRef.value) updateBuffered(videoRef.value)
}

function updateBuffered(el: HTMLVideoElement) {
  if (!el.buffered.length) return
  const now = el.currentTime
  for (let i = 0; i < el.buffered.length; i++) {
    if (el.buffered.start(i) <= now + 0.5 && el.buffered.end(i) >= now) {
      bufferedEnd.value = el.buffered.end(i)
      return
    }
  }
  bufferedEnd.value = el.buffered.end(el.buffered.length - 1)
}

function onVideoError() {
  const el = videoRef.value
  if (!el?.error) return
  failPlayback(describeMediaError(el.error.code))
}

function seekToTarget(target: number, resumeAfterSeek: boolean) {
  const el = videoRef.value
  if (!el || !Number.isFinite(target)) return
  const clamped = duration.value > 0 ? Math.min(duration.value, Math.max(0, target)) : Math.max(0, target)
  seekLocked = true
  wasPlayingBeforeScrub = resumeAfterSeek
  currentTime.value = clamped
  if (seekUnlockTimer) clearTimeout(seekUnlockTimer)
  seekUnlockTimer = setTimeout(() => {
    seekUnlockTimer = undefined
    seekLocked = false
  }, 4000)
  try {
    el.currentTime = clamped
  } catch {
    seekLocked = false
  }
}

// Progress bar pointer scrubbing: pause immediately on drag so audio interrupts cleanly,
// capture pointer so dragging outside the track still commits on release,
// and hold seek lock until `seeked` completes so `timeupdate` never snaps back.
function seekRatioFromClientX(clientX: number): number {
  const track = scrubTrackRef.value
  if (!track) return 0
  const rect = track.getBoundingClientRect()
  if (rect.width <= 0) return 0
  return Math.min(1, Math.max(0, (clientX - rect.left) / rect.width))
}

function onScrubPointerDown(e: PointerEvent) {
  if (duration.value <= 0) return
  const track = scrubTrackRef.value
  if (track && typeof track.setPointerCapture === 'function') {
    try { track.setPointerCapture(e.pointerId) } catch { /* ignore */ }
  }
  const el = videoRef.value
  wasPlayingBeforeScrub = Boolean(el && !el.paused && !el.ended)
  if (el && !el.paused) {
    try { el.pause() } catch { /* ignore */ }
  }
  scrubbing.value = true
  if (controlsHideTimer) clearTimeout(controlsHideTimer)
  scrubPreviewTime.value = seekRatioFromClientX(e.clientX) * duration.value
}

function onScrubPointerMove(e: PointerEvent) {
  if (!scrubbing.value || duration.value <= 0) return
  scrubPreviewTime.value = seekRatioFromClientX(e.clientX) * duration.value
}

function onScrubPointerUp() {
  if (!scrubbing.value) return
  scrubbing.value = false
  const target = scrubPreviewTime.value
  seekToTarget(target, wasPlayingBeforeScrub)
  scheduleHideControls()
}

// Long-press 2.0x boost gesture (non-interfering with horizontal swipe paging)
function onStageTouchStart(e: TouchEvent) {
  if (phase.value !== 'playing' || e.touches.length !== 1) return
  const target = e.target as HTMLElement | null
  if (target?.closest('button,[data-media-no-swipe]')) return
  const t = e.touches[0]!
  pressTracking = true
  pressStartX = t.clientX
  pressStartY = t.clientY
  window.addEventListener('touchend', onStageTouchEnd, true)
  window.addEventListener('touchcancel', onStageTouchEnd, true)
  longPressTimer = setTimeout(() => {
    if (!pressTracking || phase.value !== 'playing' || !videoRef.value) return
    speedBoosting = true
    suppressNextTap = true
    prevRate = currentRate.value || 1
    videoRef.value.playbackRate = 2
    gestureBadge.value = '2.0x 倍速播放中'
  }, 450)
}

function onStageTouchMove(e: TouchEvent) {
  if (!pressTracking || e.touches.length !== 1) return
  const t = e.touches[0]!
  if (Math.hypot(t.clientX - pressStartX, t.clientY - pressStartY) > 10) {
    clearLongPress()
  }
}

function onStageTouchEnd() {
  clearLongPress()
  if (speedBoosting && videoRef.value) {
    speedBoosting = false
    const restore = prevRate || 1
    videoRef.value.playbackRate = restore
    gestureBadge.value = ''
  }
}

function canPage() {
  return !scrubbing.value && !rateMenuOpen.value && !speedBoosting
}

function cancelPagingGesture() {
  clearLongPress()
  if (speedBoosting && videoRef.value) {
    speedBoosting = false
    videoRef.value.playbackRate = prevRate || 1
    gestureBadge.value = ''
  }
}

defineExpose({ canPage, cancelPagingGesture })

watch(
  () => [props.node.spaceId, props.node.id, props.versionId ?? props.node.currentVersionId ?? props.node.revision, props.node.hidden, props.privateMode] as const,
  () => {
    qualityMode.value = 'AUTO'
    hasPreviewVariant.value = false
    void ensurePoster()
    if (props.active) {
      void startPlaybackFlow(false)
    } else {
      runSeq += 1
      teardownVideo()
      phase.value = 'idle'
    }
  },
  { immediate: true },
)

watch(
  () => props.active,
  (active) => {
    if (active) {
      void startPlaybackFlow(false)
    } else {
      runSeq += 1
      teardownVideo()
      phase.value = 'idle'
    }
  },
)

onBeforeUnmount(() => {
  runSeq += 1
  posterSeq += 1
  teardownVideo()
  clearPoster()
})
</script>

<template>
  <div
    class="viewer-video-stage relative flex-1 min-h-0 flex flex-col items-center justify-center bg-black text-white overflow-hidden select-none"
    @touchstart.passive="onStageTouchStart"
    @touchmove.passive="onStageTouchMove"
    @click="onStageClick"
  >
    <!-- 内部画布：位于顶部/底部栏安全区域内，确保封面与视频画面像素级对齐 -->
    <div class="relative flex-1 min-h-0 w-full flex items-center justify-center overflow-hidden">
      <!-- 封面图：与视频共享完全一致的全画幅容器尺寸，首帧出现前无缝承接 -->
      <img
        v-if="posterUrl"
        :src="posterUrl"
        alt=""
        aria-hidden="true"
        draggable="false"
        class="viewer-video-poster pointer-events-none absolute inset-0 h-full w-full !max-h-none !p-0 object-contain transition-opacity duration-150"
        :class="firstFrame ? 'z-[1] opacity-0' : 'z-[3] opacity-100'"
      />

      <!-- 非当前页（邻页滑动预览）仅显示轻量化封面 + 播放图标，绝不创建多余视频流 -->
      <span
        v-if="!active"
        class="pointer-events-none relative z-[4] inline-flex h-14 w-14 items-center justify-center rounded-full bg-black/50 text-white backdrop-blur-sm"
        aria-hidden="true"
      >
        <Play :size="26" class="translate-x-0.5 fill-white" />
      </span>

      <!-- 原生 HTML5 视频画面：preload="metadata" 按需 Range 拉取，零冗余预下载 -->
      <video
        v-if="active && videoMounted"
        ref="videoRef"
        playsinline
        webkit-playsinline="true"
        preload="metadata"
        disablepictureinpicture
        controlslist="nodownload noplaybackrate noremoteplayback"
        class="viewer-video-element absolute inset-0 z-[2] h-full w-full object-contain transition-opacity duration-150"
        :class="firstFrame ? 'opacity-100' : 'opacity-0'"
        @loadedmetadata="onVideoLoadedMetadata"
        @loadeddata="onVideoLoadedData"
        @playing="onVideoPlaying"
        @waiting="onVideoWaiting"
        @canplay="onVideoCanPlay"
        @pause="onVideoPause"
        @ended="onVideoEnded"
        @seeking="onVideoSeeking"
        @seeked="onVideoSeeked"
        @timeupdate="onVideoTimeUpdate"
        @progress="onVideoProgress"
        @error="onVideoError"
      />

      <!-- 蜂窝流量提醒 -->
      <div
        v-if="active && needsCellularConfirm"
        class="pointer-events-none absolute inset-0 z-20 flex items-center justify-center p-6"
      >
        <div
          class="pointer-events-auto w-full max-w-xs max-h-full overflow-y-auto rounded-2xl border border-white/15 bg-black/75 p-5 text-center space-y-3 backdrop-blur"
          @click.stop
        >
          <div class="mx-auto flex h-11 w-11 items-center justify-center rounded-full bg-amber-500/20 text-amber-300">
            <WifiOff :size="20" />
          </div>
          <p class="text-sm font-semibold">当前处于移动网络</p>
          <p class="text-xs text-white/75">
            该视频大小为 {{ formatBytes(props.node.size) }}，继续播放将消耗移动流量。
          </p>
          <div class="flex gap-2 pt-1">
            <IosButton block size="small" round type="primary" @click="startPlaybackFlow(true)">继续播放</IosButton>
          </div>
        </div>
      </div>

      <!-- 唯一统一的加载/缓冲动效（带明确状态文案，让用户准确感知当前阶段） -->
      <div
        v-else-if="showSingleSpinner"
        class="pointer-events-none absolute inset-0 z-20 flex items-center justify-center px-6"
      >
        <div
          class="inline-flex items-center gap-2.5 rounded-full border border-white/15 bg-black/65 px-4 py-2.5 text-xs font-medium text-white/95 shadow-lg backdrop-blur-md"
          role="status"
          :aria-label="loadingStatusText"
        >
          <Loader2 :size="18" class="animate-spin text-white" />
          <span>{{ loadingStatusText }}</span>
        </div>
      </div>

      <!-- 极简不可播重试卡片（仅在最优直连失败时出现，明确区分网络与格式原因） -->
      <div
        v-else-if="active && phase === 'error'"
        class="pointer-events-none absolute inset-0 z-20 flex items-center justify-center p-6"
      >
        <div
          class="pointer-events-auto w-full max-w-xs max-h-full overflow-y-auto rounded-2xl border border-white/15 bg-black/70 p-5 text-center space-y-3 backdrop-blur"
          @click.stop
        >
          <p class="text-sm font-medium text-white/90">暂时无法播放</p>
          <p v-if="playbackError" class="text-xs text-white/80 break-words">{{ playbackError }}</p>
          <IosButton
            v-if="nativePlayerAvailable"
            block
            size="small"
            round
            type="primary"
            :loading="launchingNative"
            @click="launchNativePlayback()"
          >
            系统播放器播放
          </IosButton>
          <IosButton
            block
            size="small"
            round
            plain
            type="primary"
            :loading="retrying"
            @click="handleRetryPlayback"
          >
            <span class="inline-flex items-center gap-1">
              <RefreshCw :size="13" />
              <span>重试</span>
            </span>
          </IosButton>
          <IosButton block plain size="small" :disabled="retrying" @click="emit('download')">下载原件</IosButton>
        </div>
      </div>

      <!-- 中央播放/暂停键（仅在视频已就绪可播或已暂停/展示控件时出现，加载中绝不出现） -->
      <button
        v-if="showCenterAction"
        type="button"
        class="absolute z-20 inline-flex h-16 w-16 items-center justify-center rounded-full bg-black/55 text-white backdrop-blur-md border border-white/15 active:scale-95 transition-transform"
        :aria-label="phase === 'playing' ? '暂停' : '播放'"
        @click.stop="togglePlayPause"
      >
        <Pause v-if="phase === 'playing'" :size="28" class="fill-white" />
        <Play v-else :size="28" class="translate-x-0.5 fill-white" />
      </button>

      <!-- 长按倍速提示胶囊 -->
      <div
        v-if="active && gestureBadge"
        class="pointer-events-none absolute top-4 left-1/2 z-20 -translate-x-1/2 rounded-full bg-black/75 px-3.5 py-1.5 text-xs font-medium text-white backdrop-blur"
      >
        {{ gestureBadge }}
      </div>

      <!-- 跨端播放进度接力提示 -->
      <div
        v-if="active && resumePromptSec !== null"
        class="viewer-resume-prompt absolute top-3 right-3 z-20 flex h-9 max-w-[calc(100%-1.5rem)] items-center gap-1 rounded-xl bg-black/65 pl-3 pr-1 text-xs text-white backdrop-blur border border-white/10"
        role="status"
        @click.stop
      >
        <span class="min-w-0 truncate">{{ formatResumePrompt('VIDEO', resumePromptSec) }}</span>
        <button
          type="button"
          class="shrink-0 rounded-lg px-2 text-xs font-medium text-primary active:bg-white/10"
          @click="resumeVideoFromSaved"
        >
          跳转
        </button>
        <button
          type="button"
          class="inline-flex shrink-0 items-center justify-center rounded-lg text-white/60 active:bg-white/10"
          aria-label="关闭提示"
          @click="resumePromptSec = null"
        >
          <X :size="16" />
        </button>
      </div>

      <!-- iOS 原生播放底栏（展示播放进度、从头播放与画质切换，点击画面或中央播放键即唤起原生播放器） -->
      <div
        v-if="showNativeFooter"
        data-media-no-swipe
        class="viewer-video-bar absolute inset-x-0 bottom-0 z-20 flex flex-col gap-2.5 px-4 pb-3 pt-6 bg-gradient-to-t from-black/85 via-black/45 to-transparent"
        @click.stop
      >
        <div v-if="duration > 0" class="relative h-1 w-full overflow-hidden rounded-full bg-white/25">
          <div class="absolute inset-y-0 left-0 rounded-full bg-white" :style="{ width: `${progressPercent}%` }" />
        </div>
        <div class="flex items-center justify-between gap-2 text-xs text-white/85">
          <div class="flex min-w-0 items-center gap-2">
            <span v-if="currentTime >= 1 && duration > 0" class="tabular-nums truncate">
              已观看 {{ formatMediaTime(currentTime) }} / {{ formatMediaTime(duration) }}
            </span>
            <span v-else-if="currentTime >= 1" class="tabular-nums truncate">
              已观看 {{ formatMediaTime(currentTime) }}
            </span>
            <span v-else class="truncate text-white/75">
              {{ formatBytes(props.node.size) }} · 轻点画面开始播放
            </span>
          </div>
          <div class="flex shrink-0 items-center gap-2">
            <button
              v-if="currentTime >= 5"
              type="button"
              class="inline-flex h-8 items-center justify-center rounded-full bg-white/12 px-3 text-xs font-medium text-white active:bg-white/25"
              @click="launchNativePlayback(runSeq, 0)"
            >
              从头播放
            </button>
            <button
              v-if="hasPreviewVariant || qualityMode === 'ORIGINAL'"
              type="button"
              class="inline-flex h-8 items-center justify-center rounded-full bg-white/12 px-3 text-xs font-medium text-white active:bg-white/25"
              @click="toggleQualityMode"
            >
              {{ qualityMode === 'ORIGINAL' ? '原画' : '流畅' }}
            </button>
          </div>
        </div>
      </div>

      <!-- 底部内嵌播放控制栏（仅 H5 / 非原生环境使用） -->
      <div
        v-if="showBottomControls"
        data-media-no-swipe
        class="viewer-video-bar absolute inset-x-0 bottom-0 z-20 flex items-center gap-2 px-3 py-2 bg-gradient-to-t from-black/80 via-black/45 to-transparent"
        @click.stop
      >
        <button
          type="button"
          class="inline-flex h-10 w-10 shrink-0 items-center justify-center rounded-full text-white active:bg-white/15"
          :aria-label="phase === 'playing' ? '暂停' : '播放'"
          @click="togglePlayPause"
        >
          <Pause v-if="phase === 'playing'" :size="20" class="fill-white" />
          <Play v-else :size="20" class="translate-x-0.5 fill-white" />
        </button>

        <span class="shrink-0 text-[11px] font-medium text-white/85 tabular-nums w-10 text-right">
          {{ formatMediaTime(displayedTime) }}
        </span>

        <div
          ref="scrubTrackRef"
          data-media-no-swipe
          class="relative flex h-10 flex-1 items-center touch-none cursor-pointer"
          @pointerdown.stop="onScrubPointerDown"
          @pointermove.stop="onScrubPointerMove"
          @pointerup.stop="onScrubPointerUp"
          @pointercancel.stop="onScrubPointerUp"
        >
          <div class="relative h-1 w-full overflow-hidden rounded-full bg-white/25">
            <div class="absolute inset-y-0 left-0 bg-white/40" :style="{ width: `${bufferedPercent}%` }" />
            <div class="absolute inset-y-0 left-0 bg-white" :style="{ width: `${progressPercent}%` }" />
          </div>
          <span
            class="pointer-events-none absolute top-1/2 h-3.5 w-3.5 -translate-x-1/2 -translate-y-1/2 rounded-full bg-white shadow"
            :style="{ left: `${progressPercent}%` }"
          />
        </div>

        <span class="shrink-0 text-[11px] font-medium text-white/70 tabular-nums w-10">
          {{ formatMediaTime(duration) }}
        </span>

        <button
          v-if="hasPreviewVariant || qualityMode === 'ORIGINAL'"
          type="button"
          class="inline-flex h-9 shrink-0 items-center justify-center rounded-full bg-white/10 px-2.5 text-xs font-medium text-white active:bg-white/20"
          @click="toggleQualityMode"
        >
          {{ qualityMode === 'ORIGINAL' ? '原画' : '流畅' }}
        </button>

        <div class="relative shrink-0">
          <button
            type="button"
            class="inline-flex h-9 min-w-11 items-center justify-center rounded-full bg-white/10 px-2.5 text-xs font-medium text-white tabular-nums active:bg-white/20"
            aria-label="切换播放倍速"
            :aria-expanded="rateMenuOpen"
            @click="rateMenuOpen = !rateMenuOpen"
          >
            {{ currentRate }}x
          </button>

          <Transition name="m-slide-up">
            <div
              v-if="rateMenuOpen"
              class="viewer-rate-menu flex flex-col rounded-2xl bg-black/90 p-1.5 text-sm text-white shadow-lg backdrop-blur border border-white/10"
            >
              <button
                v-for="r in VIDEO_RATES"
                :key="r"
                type="button"
                class="min-h-10 min-w-16 rounded-xl px-4 py-1.5 text-center tabular-nums"
                :class="currentRate === r ? 'bg-primary text-primary-foreground font-semibold' : 'active:bg-white/15'"
                :aria-pressed="currentRate === r"
                @click="applyPlaybackRate(r)"
              >
                {{ r }}x
              </button>
            </div>
          </Transition>
        </div>

        <button
          type="button"
          class="inline-flex h-10 w-10 shrink-0 items-center justify-center rounded-full text-white active:bg-white/15"
          aria-label="全屏播放"
          @click="handleFullscreen"
        >
          <Maximize2 :size="19" />
        </button>
      </div>
    </div>
  </div>
</template>
