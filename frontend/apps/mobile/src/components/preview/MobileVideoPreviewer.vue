<script setup lang="ts">
import { computed, nextTick, onBeforeUnmount, ref, watch } from 'vue'
import IosButton from '@/components/ios/IosButton.vue'
import { cachedNodeThumbnail } from '@/lib/thumb-cache'
import { Loader2, Maximize2, Pause, Play, RefreshCw, WifiOff, X } from '@lucide/vue'
import { isConflictError } from '@repo/drive-core/errors'
import { formatBytes } from '@repo/drive-core/format'
import { createProgressReporter, formatResumePrompt, shouldPromptResume } from '@repo/drive-core/progress'
import { canUseCompleteVideoFallback, classifyMediaFailure, COMPLETE_VIDEO_FALLBACK_MESSAGE, hasDecodedVideoFrame, isQuickTimeVideo, monitorPlaybackClock } from '@repo/drive-core/media-playback'
import {
  attachHlsPlayback,
  supportsNativeHls,
  type VideoAssetType,
  type VideoStreamState,
} from '@repo/drive-core/video-streaming'
import { mobileDriveApi, type DriveNode, type PreviewAsset } from '@/api/drive'
import { formatMediaTime } from '@/lib/archive-tree'
import { getMobileThumbWidth, networkPrefs, networkStatus, shouldWarnVideoOnNetwork } from '@/lib/network'
import { openNativeVideoPlayer, supportsNativeVideoPlayer } from '@/native/video-player'

type PlaybackOutcome = 'playing' | 'ready' | 'failed' | 'decode-error'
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

defineEmits<{
  'toggle-chrome': []
  download: []
}>()

const VIDEO_RATES = [0.5, 0.75, 1, 1.25, 1.5, 2] as const

const preferProgressiveVideo = import.meta.env.VITE_PROGRESSIVE_VIDEO !== 'false'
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
const qualityMode = ref<'AUTO' | 'ORIGINAL'>('AUTO')
const hasPreviewVariant = ref(false)
const nativeDirectOnly = ref(false)

let runSeq = 0
let posterSeq = 0
let posterAbort: AbortController | undefined
let pollTimer: ReturnType<typeof setTimeout> | undefined
let waitingTimer: ReturnType<typeof setTimeout> | undefined
let controlsHideTimer: ReturnType<typeof setTimeout> | undefined
let longPressTimer: ReturnType<typeof setTimeout> | undefined
let disposeClock: (() => void) | undefined
let disposeHls: (() => void) | undefined
let activeAsset: VideoAssetType = 'ORIGINAL'
let activeStreamUrl = ''
let activeStreamMode: 'DIRECT' | 'PROXY' | undefined
let activeProxyFallbackAllowed = false
let progressiveVideo = preferProgressiveVideo
let midPlaybackRecovered = false
let recoveringMidPlayback = false
let lastPlayingTime = 0
let savedResumePosition: number | null = null
let resumePromptEvaluated = false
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
const showSingleSpinner = computed(() => props.active && !needsCellularConfirm.value && (phase.value === 'loading' || phase.value === 'buffering'))
const showCenterAction = computed(() => {
  if (!props.active || needsCellularConfirm.value || showSingleSpinner.value || phase.value === 'error' || phase.value === 'idle') return false
  if (phase.value === 'ready' || phase.value === 'paused') return true
  return phase.value === 'playing' && controlsVisible.value
})
const showBottomControls = computed(
  () => props.active && videoMounted.value && !needsCellularConfirm.value && phase.value !== 'loading' && phase.value !== 'error' && (controlsVisible.value || phase.value === 'paused' || phase.value === 'ready'),
)

function clearTimers() {
  if (pollTimer) { clearTimeout(pollTimer); pollTimer = undefined }
  if (waitingTimer) { clearTimeout(waitingTimer); waitingTimer = undefined }
  if (controlsHideTimer) { clearTimeout(controlsHideTimer); controlsHideTimer = undefined }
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
  if (props.privateMode || props.node.hidden || (props.versionId && props.versionId !== props.node.currentVersionId)) return
  const immediate = props.initialPreview ?? cachedNodeThumbnail(props.node)
  if (immediate && immediate.size > 0) {
    posterUrl.value = URL.createObjectURL(immediate)
    return
  }
  if (!networkStatus.online) return
  const abort = new AbortController()
  posterAbort = abort
  const width = getMobileThumbWidth(networkPrefs, networkStatus)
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
  disposeClock?.()
  disposeClock = undefined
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
  rateMenuOpen.value = false
  gestureBadge.value = ''
  resumePromptSec.value = null
  savedResumePosition = null
  resumePromptEvaluated = false
  speedBoosting = false
}

type VideoWithFrameCallback = HTMLVideoElement & {
  requestVideoFrameCallback?: (cb: (now: number, metadata: { presentedFrames?: number; mediaTime?: number }) => void) => number
  cancelVideoFrameCallback?: (handle: number) => void
}

async function waitForPlayable(
  el: HTMLVideoElement,
  seq: number,
  startPos: number,
  timeoutMs: number,
): Promise<PlaybackOutcome> {
  return new Promise((resolve) => {
    const video = el as VideoWithFrameCallback
    let settled = false
    let warmupStarted = false
    let frameCallbackId: number | undefined
    let frameRafId = 0
    let warmupStartTime = 0
    let finalizing = false

    // Keep audio strictly muted during initial buffering & hardware video-frame warmup
    // so sound can NEVER start playing before the first video frame is actually decoded and painted.
    el.muted = true

    const cleanup = () => {
      clearTimeout(timer)
      if (frameCallbackId !== undefined && typeof video.cancelVideoFrameCallback === 'function') {
        try { video.cancelVideoFrameCallback(frameCallbackId) } catch { /* ignore */ }
        frameCallbackId = undefined
      }
      if (frameRafId) {
        cancelAnimationFrame(frameRafId)
        frameRafId = 0
      }
      el.removeEventListener('progress', extendDeadline)
      el.removeEventListener('loadedmetadata', onMetadata)
      el.removeEventListener('loadeddata', onMediaProgress)
      el.removeEventListener('canplay', onMediaProgress)
      el.removeEventListener('timeupdate', onTimeUpdate)
      el.removeEventListener('error', onError)
    }

    const done = (result: PlaybackOutcome) => {
      if (settled) return
      settled = true
      cleanup()
      resolve(result)
    }

    const commitSyncedStart = async () => {
      if (finalizing || settled || seq !== runSeq) return
      finalizing = true
      cleanup()

      // If silent warmup advanced the clock past startPos while the first video frame decoded,
      // rewind cleanly to startPos before unmuting so opening audio and picture stay 100% in sync.
      const targetPos = startPos > 0 && Number.isFinite(el.duration) && startPos < el.duration - 1 ? startPos : 0
      if (Math.abs(el.currentTime - targetPos) > 0.08) {
        try { el.currentTime = targetPos } catch { /* ignore */ }
      }

      el.muted = false
      el.playbackRate = currentRate.value

      try {
        const playPromise = el.play()
        if (playPromise && typeof playPromise.then === 'function') {
          await playPromise
        }
        if (seq !== runSeq) {
          done('failed')
          return
        }
        if (!el.paused) {
          done('playing')
          return
        }
      } catch (err: unknown) {
        if (seq !== runSeq) {
          done('failed')
          return
        }
        const name = (err as { name?: string } | null)?.name
        if (name === 'NotAllowedError') {
          // Autoplay with audio blocked by strict web browser: leave decoded first frame visible and ready for 1 tap.
          try { el.pause() } catch { /* ignore */ }
          done('ready')
          return
        }
      }

      try { el.pause() } catch { /* ignore */ }
      done('ready')
    }

    const armVideoFrameGate = () => {
      if (settled || finalizing || seq !== runSeq) return
      if (typeof video.requestVideoFrameCallback === 'function') {
        if (frameCallbackId !== undefined) return
        frameCallbackId = video.requestVideoFrameCallback((_now, meta) => {
          frameCallbackId = undefined
          if (settled || finalizing || seq !== runSeq) return
          if (el.videoWidth > 0 && el.videoHeight > 0 && (meta?.presentedFrames ?? 1) >= 1) {
            void commitSyncedStart()
          } else {
            armVideoFrameGate()
          }
        })
      } else if (el.videoWidth > 0 && el.videoHeight > 0 && el.readyState >= 3 && hasDecodedVideoFrame(el)) {
        frameRafId = requestAnimationFrame(() => {
          frameRafId = 0
          if (!settled && !finalizing && seq === runSeq && el.videoWidth > 0) {
            void commitSyncedStart()
          }
        })
      }
    }

    const startMutedWarmup = () => {
      if (warmupStarted || settled || finalizing || seq !== runSeq) return
      warmupStarted = true
      warmupStartTime = performance.now()
      el.muted = true
      el.playbackRate = currentRate.value
      armVideoFrameGate()
      try {
        const promise = el.play()
        if (promise && typeof promise.catch === 'function') {
          promise.catch((err: unknown) => {
            if (settled || finalizing || seq !== runSeq) return
            const name = (err as { name?: string } | null)?.name
            if (name === 'NotAllowedError' && el.videoWidth > 0 && el.readyState >= 2) {
              el.muted = false
              done('ready')
            }
          })
        }
      } catch {
        // Error/timeout handlers cover real failures.
      }
    }

    const onMetadata = () => {
      if (settled || finalizing || seq !== runSeq) return
      if (Number.isFinite(el.duration) && el.duration > 0) {
        duration.value = el.duration
        evaluateResumePrompt()
      }
      if (startPos > 0 && Number.isFinite(el.duration) && startPos < el.duration - 1) {
        try { el.currentTime = startPos } catch { /* ignore */ }
      }
      startMutedWarmup()
    }

    const onMediaProgress = () => {
      if (settled || finalizing || seq !== runSeq) return
      if (Number.isFinite(el.duration) && el.duration > 0) {
        duration.value = el.duration
        evaluateResumePrompt()
      }
      if (!warmupStarted) startMutedWarmup()
      armVideoFrameGate()
    }

    const onTimeUpdate = () => {
      if (settled || finalizing || seq !== runSeq) return
      // Audio-only / undecodable video codec guard: only fail when there is truly no decoded video geometry.
      if (warmupStarted && !el.seeking && !el.paused && performance.now() - warmupStartTime >= 1800 && el.currentTime - startPos >= 1.5 && (el.videoWidth === 0 || el.videoHeight === 0)) {
        try { el.pause() } catch { /* ignore */ }
        done('decode-error')
        return
      }
      // Fallback if WebKit/WKWebView skips or delays requestVideoFrameCallback while the video is already advancing.
      if (el.videoWidth > 0 && el.videoHeight > 0 && el.readyState >= 2 && (el.currentTime > startPos + 0.05 || hasDecodedVideoFrame(el))) {
        void commitSyncedStart()
      }
    }

    const onError = () => {
      if (settled || finalizing || seq !== runSeq) return
      done(classifyMediaFailure(el.error?.code) === 'media' ? 'decode-error' : 'failed')
    }

    const deadline = performance.now() + 120_000
    const onTimeout = () => {
      if (seq !== runSeq) { done('failed'); return }
      if (settled || finalizing) return
      if (el.videoWidth > 0 && el.videoHeight > 0 && el.readyState >= 2) {
        void commitSyncedStart()
      } else {
        try { el.pause() } catch { /* ignore */ }
        done('failed')
      }
    }
    let timer = window.setTimeout(onTimeout, timeoutMs)
    const extendDeadline = () => {
      window.clearTimeout(timer)
      timer = window.setTimeout(onTimeout, Math.max(0, Math.min(timeoutMs, deadline - performance.now())))
    }
    el.addEventListener('progress', extendDeadline)
    el.addEventListener('loadedmetadata', onMetadata)
    el.addEventListener('loadeddata', onMediaProgress)
    el.addEventListener('canplay', onMediaProgress)
    el.addEventListener('timeupdate', onTimeUpdate)
    el.addEventListener('error', onError)

    if (el.readyState >= 1) onMetadata()
    if (el.readyState >= 2) onMediaProgress()
  })
}

async function attachAndVerify(
  streamUrl: string,
  assetType: VideoAssetType,
  seq: number,
  startPos = 0,
  timeoutMs = 10_000,
): Promise<PlaybackOutcome> {
  if (seq !== runSeq) return 'failed'
  disposeClock?.()
  disposeClock = undefined
  disposeHls?.()
  disposeHls = undefined
  activeAsset = assetType
  activeStreamUrl = streamUrl
  videoMounted.value = true
  await nextTick()
  const el = videoRef.value
  if (!el || seq !== runSeq) return 'failed'

  const isHls = assetType === 'VIDEO_HLS'
  const useNativeHls = isHls && supportsNativeHls()

  try { el.pause() } catch { /* ignore */ }
  el.muted = true
  el.playbackRate = currentRate.value

  if (isHls && !useNativeHls) {
    el.removeAttribute('src')
    let hlsFatal = false
    const dispose = await attachHlsPlayback(el, streamUrl, () => {
      hlsFatal = true
    })
    if (seq !== runSeq || videoRef.value !== el) {
      dispose()
      return 'failed'
    }
    disposeHls = dispose
    if (hlsFatal) return 'failed'
  } else {
    el.src = streamUrl
    el.load()
  }

  const outcome = await waitForPlayable(el, seq, startPos, timeoutMs)
  if (seq === runSeq && (outcome === 'playing' || outcome === 'ready')) {
    disposeClock = monitorPlaybackClock(el, reason => { void recoverMidPlaybackError(reason) })
  }
  return outcome
}

async function waitForCompatibleAsset(seq: number, forceRetry = false): Promise<VideoAssetType | null> {
  const versionId = props.versionId ?? props.node.currentVersionId ?? undefined
  const maxWaitUntil = Date.now() + 90_000
  let triggeredRetry = forceRetry

  while (seq === runSeq && Date.now() < maxWaitUntil) {
    let asset: VideoStreamState | PreviewAsset
    try {
      if (progressiveVideo) {
        try {
          asset = await mobileDriveApi.videoSession(props.node.spaceId, props.node.id, versionId, triggeredRetry)
          triggeredRetry = false
        } catch (err) {
          const status = (err as { httpStatus?: number })?.httpStatus
          if (!isConflictError(err) && status !== 404) throw err
          if (seq !== runSeq) return null
          progressiveVideo = false
          continue
        }
      } else {
        const size = props.versionId && props.versionId !== props.node.currentVersionId ? undefined : props.node.size
        if (!canUseCompleteVideoFallback(size)) {
          playbackError.value = COMPLETE_VIDEO_FALLBACK_MESSAGE
          return null
        }
        if (triggeredRetry) {
          await mobileDriveApi.retryPreviewAsset(props.node.spaceId, props.node.id, 'VIDEO_MP4', versionId)
          triggeredRetry = false
        }
        asset = await mobileDriveApi.previewAsset(props.node.spaceId, props.node.id, 'VIDEO_MP4', versionId)
      }
    } catch {
      return null
    }
    if (seq !== runSeq) return null
    if (asset.status === 'PLAYABLE' || asset.status === 'READY') {
      return progressiveVideo ? 'VIDEO_HLS' : 'VIDEO_MP4'
    }
    if (asset.status === 'FAILED') {
      if (progressiveVideo) {
        progressiveVideo = false
        continue
      }
      return null
    }
    await new Promise<void>((resolve) => {
      pollTimer = setTimeout(() => {
        pollTimer = undefined
        resolve()
      }, 600)
    })
  }
  return null
}

async function tryAssetStream(assetType: VideoAssetType, seq: number, startPos: number, forceProxy = false, retry = true): Promise<PlaybackOutcome> {
  const versionId = props.versionId ?? props.node.currentVersionId ?? undefined
  let ticket
  try {
    ticket = await mobileDriveApi.streamTicket(props.node.spaceId, props.node.id, {
      versionId,
      assetType,
      forceProxy,
      quality: qualityMode.value,
    })
  } catch {
    return 'failed'
  }
  if (seq !== runSeq) return 'failed'
  activeStreamMode = ticket.mode
  activeProxyFallbackAllowed = Boolean(ticket.proxyFallbackAllowed)
  const resolvedAsset = ticket.assetType ?? assetType
  if (resolvedAsset === 'VIDEO_MP4') hasPreviewVariant.value = true
  const timeoutMs = ticket.mode === 'DIRECT' && ticket.proxyFallbackAllowed && !forceProxy ? 15_000 : 25_000
  const outcome = await attachAndVerify(ticket.streamUrl, resolvedAsset, seq, startPos, timeoutMs)
  if (seq !== runSeq) return 'failed'
  if ((outcome === 'failed' || outcome === 'decode-error') && ticket.mode === 'DIRECT' && ticket.proxyFallbackAllowed && !forceProxy) {
    return tryAssetStream(resolvedAsset, seq, startPos, true)
  }
  if (retry && outcome === 'failed') return tryAssetStream(resolvedAsset, seq, startPos, forceProxy, false)
  return outcome
}

function evaluateResumePrompt() {
  if (savedResumePosition === null || resumePromptEvaluated) return
  if (!Number.isFinite(duration.value) || duration.value <= 0) return
  resumePromptEvaluated = true
  if (shouldPromptResume('VIDEO', savedResumePosition, duration.value)) {
    resumePromptSec.value = savedResumePosition
  }
}

async function startPlaybackFlow(bypassCellular = false, startPos = 0, forceTranscodeRetry = false) {
  const seq = ++runSeq
  teardownVideo()
  progressNode = { spaceId: props.node.spaceId, id: props.node.id }
  progressiveVideo = preferProgressiveVideo
  playbackError.value = ''
  midPlaybackRecovered = false
  recoveringMidPlayback = false
  lastPlayingTime = 0
  activeAsset = 'ORIGINAL'
  activeStreamUrl = ''
  activeStreamMode = undefined
  activeProxyFallbackAllowed = false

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
  controlsVisible.value = true

  void mobileDriveApi
    .getProgress(props.node.spaceId, props.node.id)
    .then((saved) => {
      if (seq !== runSeq || !saved || saved.progressType !== 'VIDEO') return
      savedResumePosition = saved.positionValue
      evaluateResumePrompt()
    })
    .catch(() => undefined)

  let outcome: PlaybackOutcome = 'failed'
  nativeDirectOnly.value = false

  // iOS App 遇到原始 QuickTime .MOV：若 R2 上尚无轻量 faststart MP4 预览副本，直接唤起 iOS 原生 AVPlayerViewController，
  // 100% 硬件直解 HEVC / LPCM / HDR / 旋转矩阵，彻底绕开 WKWebView <video> 兼容性问题。
  if (!forceTranscodeRetry && nativePlayerAvailable && isQuickTimeVideo(props.node.name, props.node.mimeType)) {
    try {
      const versionId = props.versionId ?? props.node.currentVersionId ?? undefined
      const ticket = await mobileDriveApi.streamTicket(props.node.spaceId, props.node.id, {
        versionId,
        assetType: 'ORIGINAL',
        forceProxy: false,
        quality: qualityMode.value,
      })
      if (seq !== runSeq) return
      activeStreamUrl = ticket.streamUrl
      activeStreamMode = ticket.mode
      activeProxyFallbackAllowed = Boolean(ticket.proxyFallbackAllowed)
      const resolvedAsset = ticket.assetType ?? 'ORIGINAL'
      if (resolvedAsset === 'VIDEO_MP4') {
        hasPreviewVariant.value = true
        outcome = await attachAndVerify(ticket.streamUrl, 'VIDEO_MP4', seq, startPos, 15_000)
        if (seq !== runSeq) return
      } else {
        nativeDirectOnly.value = true
        phase.value = 'ready'
        controlsVisible.value = true
        void launchNativePlayback(seq)
        return
      }
    } catch {
      if (seq !== runSeq) return
    }
  } else if (!forceTranscodeRetry) {
    outcome = await tryAssetStream('ORIGINAL', seq, startPos, false)
    if (seq !== runSeq) return
  }

  if (forceTranscodeRetry || outcome === 'decode-error') {
    const compatAsset = await waitForCompatibleAsset(seq, forceTranscodeRetry)
    if (seq !== runSeq) return
    if (compatAsset) {
      outcome = await tryAssetStream(compatAsset, seq, startPos, false)
      if (seq !== runSeq) return
      if (outcome === 'decode-error' && compatAsset === 'VIDEO_HLS') {
        progressiveVideo = false
        const mp4Asset = await waitForCompatibleAsset(seq, false)
        if (seq !== runSeq) return
        if (mp4Asset) outcome = await tryAssetStream(mp4Asset, seq, startPos, false)
      }
    }
  }

  if (seq !== runSeq) return

  if (outcome === 'playing' || outcome === 'ready') {
    firstFrame.value = true
    phase.value = outcome
    if (outcome === 'playing') {
      scheduleHideControls()
    } else {
      controlsVisible.value = true
    }
  } else {
    teardownVideo()
    phase.value = 'error'
  }
}

async function handleRetryPlayback(compatible = false) {
  if (retrying.value) return
  retrying.value = true
  try {
    await startPlaybackFlow(true, currentTime.value, compatible)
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
      firstFrame.value = true
      phase.value = 'playing'
      scheduleHideControls()
    }).catch(() => {
      if (el.error) void recoverMidPlaybackError()
      else phase.value = 'paused'
    })
  } else {
    firstFrame.value = true
    phase.value = 'playing'
    scheduleHideControls()
  }
}

function togglePlayPause() {
  const el = videoRef.value
  if (!el || phase.value === 'loading' || phase.value === 'error') return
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
  void startPlaybackFlow(true, pos, false)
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
  el.currentTime = resumePromptSec.value
  currentTime.value = resumePromptSec.value
  resumePromptSec.value = null
  playVideoNow()
}

async function launchNativePlayback(seq = runSeq, forceProxy = false) {
  if (!nativePlayerAvailable || launchingNative.value || seq !== runSeq) return
  launchingNative.value = true
  const el = videoRef.value
  const startPos = el ? Number(el.currentTime || 0) : currentTime.value
  const rate = currentRate.value || 1
  if (el && !el.paused) {
    try { el.pause() } catch { /* ignore */ }
  }
  try {
    const versionId = props.versionId ?? props.node.currentVersionId ?? undefined
    let url = !forceProxy ? activeStreamUrl : ''
    let mode = activeStreamMode
    let fallbackAllowed = activeProxyFallbackAllowed
    if (!url) {
      const ticket = await mobileDriveApi.streamTicket(props.node.spaceId, props.node.id, {
        versionId,
        assetType: activeAsset,
        forceProxy,
      })
      if (seq !== runSeq) return
      url = ticket.streamUrl
      mode = ticket.mode
      fallbackAllowed = Boolean(ticket.proxyFallbackAllowed)
      activeStreamUrl = url
      activeStreamMode = mode
      activeProxyFallbackAllowed = fallbackAllowed
    }
    const result = await openNativeVideoPlayer({
      url,
      startPosition: startPos,
      playbackRate: rate,
    })
    if (seq !== runSeq) return
    if (result.currentTime >= 1) {
      const nextPos = result.ended ? 0 : result.currentTime
      currentTime.value = nextPos
      if (el && !result.ended) {
        try { el.currentTime = nextPos } catch { /* ignore */ }
      }
      void mobileDriveApi.saveProgress(props.node.spaceId, props.node.id, 'VIDEO', nextPos).catch(() => undefined)
    }
    if (result.failed) {
      if (mode === 'DIRECT' && fallbackAllowed && !forceProxy) {
        launchingNative.value = false
        activeStreamUrl = ''
        await launchNativePlayback(seq, true)
        return
      }
      if (activeAsset === 'ORIGINAL') {
        await startPlaybackFlow(true, startPos)
        return
      }
    }
    if (phase.value === 'playing') phase.value = 'paused'
    controlsVisible.value = true
  } catch {
    // Keep inline player usable if native player cannot present.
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

// Mid-playback HTMLVideoElement event handlers
function clearWaitingTimer() {
  if (waitingTimer) {
    clearTimeout(waitingTimer)
    waitingTimer = undefined
  }
}

function onVideoPlaying() {
  if (phase.value === 'loading') return
  clearWaitingTimer()
  firstFrame.value = true
  phase.value = 'playing'
  scheduleHideControls()
}

function onVideoWaiting() {
  if (phase.value !== 'playing' || recoveringMidPlayback) return
  clearWaitingTimer()
  waitingTimer = setTimeout(() => {
    waitingTimer = undefined
    const el = videoRef.value
    if (phase.value === 'playing' && el && !el.paused && el.readyState < 3) {
      phase.value = 'buffering'
    }
  }, 300)
}

function onVideoCanPlay() {
  clearWaitingTimer()
  if (phase.value === 'buffering' && !recoveringMidPlayback && videoRef.value && !videoRef.value.paused) {
    firstFrame.value = true
    phase.value = 'playing'
    scheduleHideControls()
  }
}

function onVideoPause() {
  clearWaitingTimer()
  progressReporter.flush()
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

function onVideoTimeUpdate() {
  const el = videoRef.value
  if (!el || scrubbing.value) return
  const sec = Number(el.currentTime)
  if (Number.isFinite(sec)) {
    const advanced = Math.abs(sec - lastPlayingTime) >= 0.05
    if (advanced) {
      lastPlayingTime = sec
      clearWaitingTimer()
      if (phase.value === 'buffering' && !recoveringMidPlayback && !el.paused && !el.seeking && el.readyState >= 3) {
        firstFrame.value = true
        phase.value = 'playing'
        scheduleHideControls()
      }
    }
    currentTime.value = sec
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

async function recoverMidPlaybackError(reason = classifyMediaFailure(videoRef.value?.error?.code)) {
  if (phase.value === 'loading' || phase.value === 'error' || phase.value === 'idle' || recoveringMidPlayback) return
  const el = videoRef.value
  // If this was a stall callback without a real media error, verify the video didn't already resume playing.
  if (el && !el.error && !el.paused && el.readyState >= 3 && Math.abs(el.currentTime - lastPlayingTime) >= 0.1) {
    clearWaitingTimer()
    firstFrame.value = true
    phase.value = 'playing'
    scheduleHideControls()
    return
  }
  const seq = runSeq
  const resumePos = el ? Number(el.currentTime || 0) : currentTime.value
  if (midPlaybackRecovered) {
    teardownVideo()
    phase.value = 'error'
    return
  }
  midPlaybackRecovered = true
  recoveringMidPlayback = true
  clearWaitingTimer()
  phase.value = 'buffering'

  try {
    let outcome: PlaybackOutcome = 'failed'
    if (activeAsset === 'ORIGINAL' && reason === 'network') {
      outcome = await tryAssetStream('ORIGINAL', seq, resumePos, activeStreamMode === 'DIRECT' && activeProxyFallbackAllowed)
    }
    if (seq !== runSeq) return
    if (activeAsset === 'ORIGINAL' && (reason === 'media' || outcome === 'decode-error')) {
      const compatAsset = await waitForCompatibleAsset(seq, false)
      if (seq !== runSeq) return
      if (compatAsset) outcome = await tryAssetStream(compatAsset, seq, resumePos, false)
    }
    if (seq !== runSeq) return
    if (outcome === 'playing' || outcome === 'ready') {
      firstFrame.value = true
      phase.value = outcome
      if (outcome === 'playing') scheduleHideControls()
    } else {
      teardownVideo()
      phase.value = 'error'
    }
  } finally {
    if (seq === runSeq) recoveringMidPlayback = false
  }
}

function onVideoError() {
  if (phase.value === 'loading') return
  void recoverMidPlaybackError()
}

// Progress bar touch/pointer scrubbing
function seekRatioFromClientX(clientX: number): number {
  const track = scrubTrackRef.value
  if (!track) return 0
  const rect = track.getBoundingClientRect()
  if (rect.width <= 0) return 0
  return Math.min(1, Math.max(0, (clientX - rect.left) / rect.width))
}

function onScrubStart(e: TouchEvent | MouseEvent) {
  if (duration.value <= 0) return
  scrubbing.value = true
  if (controlsHideTimer) clearTimeout(controlsHideTimer)
  const clientX = 'touches' in e ? e.touches[0]!.clientX : e.clientX
  scrubPreviewTime.value = seekRatioFromClientX(clientX) * duration.value
}

function onScrubMove(e: TouchEvent | MouseEvent) {
  if (!scrubbing.value || duration.value <= 0) return
  if ('touches' in e && e.cancelable) e.preventDefault()
  const clientX = 'touches' in e ? e.touches[0]!.clientX : e.clientX
  scrubPreviewTime.value = seekRatioFromClientX(clientX) * duration.value
}

function onScrubEnd() {
  if (!scrubbing.value) return
  scrubbing.value = false
  const target = scrubPreviewTime.value
  currentTime.value = target
  if (videoRef.value && Number.isFinite(target)) {
    try { videoRef.value.currentTime = target } catch { /* ignore */ }
  }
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
      <!-- 封面图：邻页预展与起播首帧解码前无缝承接，彻底避免黑屏闪烁 -->
      <img
        v-if="posterUrl"
        :src="posterUrl"
        alt=""
        aria-hidden="true"
        draggable="false"
        class="viewer-video-poster pointer-events-none absolute inset-0 h-full w-full object-contain transition-opacity duration-150"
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

      <!-- 原生 HTML5 视频画面（首帧解码期间保持 opacity-[0.001] 以避免 WebKit 跳过合成与 requestVideoFrameCallback） -->
      <video
        v-if="active && videoMounted"
        ref="videoRef"
        playsinline
        webkit-playsinline="true"
        preload="auto"
        disablepictureinpicture
        controlslist="nodownload noplaybackrate noremoteplayback"
        class="viewer-video-element relative z-[2] h-full w-full object-contain transition-opacity duration-150"
        :class="firstFrame ? 'opacity-100' : 'opacity-[0.001]'"
        @playing="onVideoPlaying"
        @waiting="onVideoWaiting"
        @canplay="onVideoCanPlay"
        @pause="onVideoPause"
        @ended="onVideoEnded"
        @timeupdate="onVideoTimeUpdate"
        @progress="onVideoProgress"
        @error="onVideoError"
      />

      <!-- 蜂窝流量提醒 -->
      <div
        v-if="active && needsCellularConfirm"
        class="relative z-20 mx-6 rounded-2xl border border-white/15 bg-black/75 p-5 text-center max-w-xs space-y-3 backdrop-blur"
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

      <!-- 唯一统一的加载/缓冲动效 -->
      <div
        v-else-if="showSingleSpinner"
        class="pointer-events-none absolute inset-0 z-20 flex items-center justify-center"
      >
        <span class="inline-flex h-12 w-12 items-center justify-center rounded-full bg-black/50 backdrop-blur-sm">
          <Loader2 :size="26" class="animate-spin text-white/90" role="status" aria-label="正在加载视频" />
        </span>
      </div>

      <!-- 极简不可播重试卡片（仅在全部播放路径失败时出现） -->
      <div
        v-else-if="active && phase === 'error'"
        class="relative z-20 mx-6 rounded-2xl border border-white/15 bg-black/70 p-5 text-center max-w-xs space-y-3 backdrop-blur"
        @click.stop
      >
        <p class="text-sm font-medium text-white/90">暂时无法播放</p>
        <p v-if="playbackError" class="text-xs text-white/80">{{ playbackError }}</p>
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
          @click="handleRetryPlayback()"
        >
          <span class="inline-flex items-center gap-1">
            <RefreshCw :size="13" />
            <span>重试</span>
          </span>
        </IosButton>
        <IosButton block plain size="small" :disabled="retrying" @click="handleRetryPlayback(true)">兼容播放</IosButton>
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

      <!-- 底部内嵌播放控制栏 -->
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
        @touchstart.stop="onScrubStart"
        @touchmove.stop="onScrubMove"
        @touchend.stop="onScrubEnd"
        @touchcancel.stop="onScrubEnd"
        @mousedown.stop="onScrubStart"
        @mousemove.stop="onScrubMove"
        @mouseup.stop="onScrubEnd"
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
