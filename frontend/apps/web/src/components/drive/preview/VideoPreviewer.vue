<script setup lang="ts">
import { computed, nextTick, onBeforeUnmount, onMounted, ref, watch } from 'vue'
import {
  Download,
  Loader2,
  Maximize,
  Minimize,
  Pause,
  PictureInPicture2,
  Play,
  RefreshCw,
  Volume2,
  VolumeX,
  X,
} from '@lucide/vue'
import { Button } from '@repo/ui/button'
import { formatDuration } from '@repo/drive-core/format'
import { createProgressReporter, formatResumePrompt, shouldPromptResume } from '@repo/drive-core/progress'
import { canUseCompleteVideoFallback, classifyMediaFailure, COMPLETE_VIDEO_FALLBACK_MESSAGE, hasDecodedVideoFrame, monitorPlaybackClock } from '@repo/drive-core/media-playback'
import {
  attachHlsPlayback,
  supportsNativeHls,
  type VideoAssetType,
  type VideoStreamState,
} from '@repo/drive-core/video-streaming'
import { drive, type DriveNode, type PreviewAsset, type Version } from '@/api/drive'

type PlaybackOutcome = 'playing' | 'ready' | 'failed' | 'decode-error'
type PlaybackPhase = 'loading' | 'ready' | 'playing' | 'buffering' | 'paused' | 'error'
type VideoWithFrameCallback = HTMLVideoElement & {
  requestVideoFrameCallback?: (cb: (now: number, metadata: { presentedFrames?: number; mediaTime?: number }) => void) => number
  cancelVideoFrameCallback?: (handle: number) => void
  webkitEnterFullscreen?: () => void
}

const props = defineProps<{ node: DriveNode; version?: Version }>()
const emit = defineEmits<{ download: [] }>()

const PLAYBACK_RATES = [0.5, 0.75, 1, 1.25, 1.5, 2] as const

const preferProgressiveVideo = import.meta.env.VITE_PROGRESSIVE_VIDEO !== 'false'
const rootRef = ref<HTMLElement | null>(null)
const videoRef = ref<HTMLVideoElement | null>(null)
const scrubTrackRef = ref<HTMLElement | null>(null)

const phase = ref<PlaybackPhase>('loading')
const videoMounted = ref(false)
const firstFrame = ref(false)
const posterUrl = ref('')
const retrying = ref(false)
const playbackError = ref('')
const controlsVisible = ref(true)
const currentTime = ref(0)
const duration = ref(0)
const bufferedEnd = ref(0)
const scrubbing = ref(false)
const scrubPreviewTime = ref(0)
const playbackRate = ref(1)
const rateMenuOpen = ref(false)
const userMuted = ref(false)
const volume = ref(1)
const isFullscreen = ref(false)
const resumePromptSec = ref<number | null>(null)
const qualityMode = ref<'AUTO' | 'ORIGINAL'>('AUTO')
const hasPreviewVariant = ref(false)

const supportsPip = typeof document !== 'undefined' && 'pictureInPictureEnabled' in document && Boolean(document.pictureInPictureEnabled)

let runSeq = 0
let posterSeq = 0
let pollTimer: number | null = null
let waitingTimer: number | null = null
let controlsHideTimer: number | null = null
let disposeClock: (() => void) | undefined
let disposeHls: (() => void) | undefined
let activeAsset: VideoAssetType = 'ORIGINAL'
let activeStreamMode: 'DIRECT' | 'PROXY' | undefined
let activeProxyFallbackAllowed = false
let progressiveVideo = preferProgressiveVideo
let midPlaybackRecovered = false
let recoveringMidPlayback = false
let lastPlayingTime = 0
let savedResumePosition: number | null = null
let resumePromptEvaluated = false

const progressReporter = createProgressReporter(
  (sec) => drive.saveProgress(props.node, 'VIDEO', sec),
  { intervalMs: 10_000 },
)

const displayedTime = computed(() => (scrubbing.value ? scrubPreviewTime.value : currentTime.value))
const progressPercent = computed(() => (duration.value > 0 ? Math.min(100, Math.max(0, (displayedTime.value / duration.value) * 100)) : 0))
const bufferedPercent = computed(() => (duration.value > 0 ? Math.min(100, Math.max(0, (bufferedEnd.value / duration.value) * 100)) : 0))
const showSingleSpinner = computed(() => phase.value === 'loading' || phase.value === 'buffering')
const showCenterAction = computed(() => {
  if (showSingleSpinner.value || phase.value === 'error') return false
  if (phase.value === 'ready' || phase.value === 'paused') return true
  return false
})
const showBottomControls = computed(
  () => videoMounted.value && phase.value !== 'loading' && phase.value !== 'error' && (controlsVisible.value || phase.value === 'paused' || phase.value === 'ready' || scrubbing.value || rateMenuOpen.value),
)

function clearTimers() {
  if (pollTimer !== null) {
    window.clearTimeout(pollTimer)
    pollTimer = null
  }
  if (waitingTimer !== null) {
    window.clearTimeout(waitingTimer)
    waitingTimer = null
  }
  if (controlsHideTimer !== null) {
    window.clearTimeout(controlsHideTimer)
    controlsHideTimer = null
  }
}

function scheduleHideControls() {
  if (controlsHideTimer !== null) window.clearTimeout(controlsHideTimer)
  if (phase.value !== 'playing' || scrubbing.value || rateMenuOpen.value) return
  controlsHideTimer = window.setTimeout(() => {
    if (phase.value === 'playing' && !scrubbing.value && !rateMenuOpen.value) {
      controlsVisible.value = false
    }
  }, 3000)
}

function revealControls() {
  controlsVisible.value = true
  scheduleHideControls()
}

function clearPoster() {
  if (posterUrl.value) {
    URL.revokeObjectURL(posterUrl.value)
    posterUrl.value = ''
  }
}

async function loadPoster(currentPosterSeq: number) {
  clearPoster()
  try {
    const blob = await drive.thumbnail(props.node, 480, props.version?.id ?? props.node.currentVersionId ?? undefined)
    if (currentPosterSeq !== posterSeq || firstFrame.value) return
    if (blob.size && blob.type.startsWith('image/')) {
      posterUrl.value = URL.createObjectURL(blob)
    }
  } catch {
    // Poster fetch never blocks playback.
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
  resumePromptSec.value = null
  savedResumePosition = null
  resumePromptEvaluated = false
}

function evaluateResumePrompt() {
  if (savedResumePosition === null || resumePromptEvaluated) return
  if (!Number.isFinite(duration.value) || duration.value <= 0) return
  resumePromptEvaluated = true
  if (shouldPromptResume('VIDEO', savedResumePosition, duration.value)) {
    resumePromptSec.value = savedResumePosition
  }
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

    // Keep audio muted until a real video frame is decoded and painted so sound never leads picture.
    el.muted = true

    const cleanup = () => {
      window.clearTimeout(timer)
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

      const targetPos = startPos > 0 && Number.isFinite(el.duration) && startPos < el.duration - 1 ? startPos : 0
      if (Math.abs(el.currentTime - targetPos) > 0.08) {
        try { el.currentTime = targetPos } catch { /* ignore */ }
      }

      el.muted = userMuted.value
      el.volume = volume.value
      el.playbackRate = playbackRate.value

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
      el.playbackRate = playbackRate.value
      armVideoFrameGate()
      try {
        const promise = el.play()
        if (promise && typeof promise.catch === 'function') {
          promise.catch((err: unknown) => {
            if (settled || finalizing || seq !== runSeq) return
            const name = (err as { name?: string } | null)?.name
            if (name === 'NotAllowedError' && el.videoWidth > 0 && el.readyState >= 2) {
              el.muted = userMuted.value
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
      if (warmupStarted && !el.seeking && !el.paused && performance.now() - warmupStartTime >= 1800 && el.currentTime - startPos >= 1.5 && (el.videoWidth === 0 || el.videoHeight === 0)) {
        try { el.pause() } catch { /* ignore */ }
        done('decode-error')
        return
      }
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
  videoMounted.value = true
  await nextTick()
  const el = videoRef.value
  if (!el || seq !== runSeq) return 'failed'

  const isHls = assetType === 'VIDEO_HLS'
  const useNativeHls = isHls && supportsNativeHls()

  try { el.pause() } catch { /* ignore */ }
  el.muted = true
  el.volume = volume.value
  el.playbackRate = playbackRate.value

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
  const versionId = props.version?.id ?? props.node.currentVersionId ?? undefined
  const maxWaitUntil = Date.now() + 90_000
  let triggeredRetry = forceRetry

  while (seq === runSeq && Date.now() < maxWaitUntil) {
    let asset: VideoStreamState | PreviewAsset
    try {
      if (progressiveVideo) {
        try {
          asset = await drive.videoSession(props.node, versionId, triggeredRetry)
          triggeredRetry = false
        } catch (err) {
          const status = (err as { httpStatus?: number; code?: number }).httpStatus ?? (err as { code?: number }).code
          if (status !== 409 && status !== 404) throw err
          if (seq !== runSeq) return null
          progressiveVideo = false
          continue
        }
      } else {
        const size = props.version ? props.version.size : props.node.size
        if (!canUseCompleteVideoFallback(size)) {
          playbackError.value = COMPLETE_VIDEO_FALLBACK_MESSAGE
          return null
        }
        if (triggeredRetry) {
          await drive.retryPreviewAsset(props.node, 'VIDEO_MP4', versionId)
          triggeredRetry = false
        }
        asset = await drive.previewAsset(props.node, 'VIDEO_MP4', versionId)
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
      pollTimer = window.setTimeout(() => {
        pollTimer = null
        resolve()
      }, 600)
    })
  }
  return null
}

async function tryAssetStream(assetType: VideoAssetType, seq: number, startPos: number, forceProxy = false, retry = true): Promise<PlaybackOutcome> {
  const versionId = props.version?.id ?? props.node.currentVersionId ?? undefined
  let ticket
  try {
    ticket = await drive.streamTicket(props.node, { versionId, assetType, forceProxy, quality: qualityMode.value })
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

async function loadVideo(startPos = 0, forceTranscodeRetry = false) {
  const seq = ++runSeq
  const currentPosterSeq = ++posterSeq
  teardownVideo()
  progressiveVideo = preferProgressiveVideo
  playbackError.value = ''
  midPlaybackRecovered = false
  recoveringMidPlayback = false
  lastPlayingTime = 0
  activeAsset = 'ORIGINAL'
  activeStreamMode = undefined
  activeProxyFallbackAllowed = false
  phase.value = 'loading'
  controlsVisible.value = true

  void loadPoster(currentPosterSeq)
  void drive.getProgress(props.node).then((saved) => {
    if (seq !== runSeq || !saved || saved.progressType !== 'VIDEO') return
    savedResumePosition = saved.positionValue
    evaluateResumePrompt()
  }).catch(() => undefined)

  let outcome: PlaybackOutcome = 'failed'

  if (!forceTranscodeRetry) {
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
    if (outcome === 'playing') scheduleHideControls()
    else controlsVisible.value = true
  } else {
    teardownVideo()
    phase.value = 'error'
  }
}

async function handleRetryPlayback(compatible = false) {
  if (retrying.value) return
  retrying.value = true
  try {
    await loadVideo(currentTime.value, compatible)
  } finally {
    retrying.value = false
  }
}

function playVideoNow() {
  const el = videoRef.value
  if (!el) return
  el.muted = userMuted.value
  el.volume = volume.value
  el.playbackRate = playbackRate.value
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
    if (controlsHideTimer !== null) window.clearTimeout(controlsHideTimer)
  }
}

function toggleMute() {
  userMuted.value = !userMuted.value
  if (videoRef.value) videoRef.value.muted = userMuted.value
  revealControls()
}

function onVolumeInput(next: number) {
  const clamped = Math.min(1, Math.max(0, next))
  volume.value = clamped
  userMuted.value = clamped === 0
  if (videoRef.value) {
    videoRef.value.volume = clamped
    videoRef.value.muted = userMuted.value
  }
  revealControls()
}

function toggleQualityMode() {
  const next = qualityMode.value === 'ORIGINAL' ? 'AUTO' : 'ORIGINAL'
  qualityMode.value = next
  const pos = videoRef.value ? Number(videoRef.value.currentTime || 0) : currentTime.value
  void loadVideo(pos, false)
}

function applyPlaybackRate(rate: number) {
  playbackRate.value = rate
  rateMenuOpen.value = false
  if (videoRef.value) {
    videoRef.value.defaultPlaybackRate = rate
    videoRef.value.playbackRate = rate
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

async function togglePip() {
  const el = videoRef.value
  if (!el || !supportsPip) return
  try {
    if (document.pictureInPictureElement) {
      await document.exitPictureInPicture()
    } else if (typeof el.requestPictureInPicture === 'function') {
      await el.requestPictureInPicture()
    }
  } catch {
    // Ignore browser PiP rejection.
  }
}

async function toggleFullscreen() {
  const target = rootRef.value
  if (typeof document !== 'undefined' && document.fullscreenElement) {
    try { await document.exitFullscreen() } catch { /* ignore */ }
    return
  }
  if (target && typeof target.requestFullscreen === 'function') {
    try { await target.requestFullscreen(); return } catch { /* fallback below */ }
  }
  const el = videoRef.value as VideoWithFrameCallback | null
  if (el && typeof el.webkitEnterFullscreen === 'function') {
    el.webkitEnterFullscreen()
  }
}

function onFullscreenChange() {
  isFullscreen.value = Boolean(document.fullscreenElement)
}

// Mid-playback video event handlers
function clearWaitingTimer() {
  if (waitingTimer !== null) {
    window.clearTimeout(waitingTimer)
    waitingTimer = null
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
  waitingTimer = window.setTimeout(() => {
    waitingTimer = null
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
    if (controlsHideTimer !== null) window.clearTimeout(controlsHideTimer)
  }
}

function onVideoEnded() {
  clearWaitingTimer()
  progressReporter.flush()
  phase.value = 'paused'
  controlsVisible.value = true
  if (controlsHideTimer !== null) window.clearTimeout(controlsHideTimer)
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
  if (Number.isFinite(el.duration) && el.duration > 0) duration.value = el.duration
  updateBuffered(el)
}

function onVideoProgress() {
  if (videoRef.value) updateBuffered(videoRef.value)
}

async function recoverMidPlaybackError(reason = classifyMediaFailure(videoRef.value?.error?.code)) {
  if (phase.value === 'loading' || phase.value === 'error' || recoveringMidPlayback) return
  const el = videoRef.value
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

// Progress bar pointer scrubbing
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
  scrubbing.value = true
  if (controlsHideTimer !== null) window.clearTimeout(controlsHideTimer)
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
  currentTime.value = target
  if (videoRef.value && Number.isFinite(target)) {
    try { videoRef.value.currentTime = target } catch { /* ignore */ }
  }
  scheduleHideControls()
}

function onKeydown(event: KeyboardEvent) {
  const tag = (event.target as HTMLElement | null)?.tagName
  if (tag === 'INPUT' || tag === 'TEXTAREA' || tag === 'SELECT') return
  if (event.code === 'Space') {
    event.preventDefault()
    togglePlayPause()
  } else if (event.key === 'm' || event.key === 'M') {
    toggleMute()
  } else if (event.key === 'f' || event.key === 'F') {
    void toggleFullscreen()
  } else if (event.key === 'ArrowUp') {
    event.preventDefault()
    onVolumeInput(volume.value + 0.1)
  } else if (event.key === 'ArrowDown') {
    event.preventDefault()
    onVolumeInput(volume.value - 0.1)
  }
}

watch(() => [props.node.id, props.version?.id], () => {
  qualityMode.value = 'AUTO'
  hasPreviewVariant.value = false
  void loadVideo()
})

onMounted(() => {
  document.addEventListener('keydown', onKeydown)
  document.addEventListener('fullscreenchange', onFullscreenChange)
  void loadVideo()
})

onBeforeUnmount(() => {
  runSeq += 1
  posterSeq += 1
  document.removeEventListener('keydown', onKeydown)
  document.removeEventListener('fullscreenchange', onFullscreenChange)
  teardownVideo()
  clearPoster()
})
</script>

<template>
  <div
    ref="rootRef"
    class="relative flex h-full min-h-0 flex-1 flex-col bg-black text-white select-none overflow-hidden"
    @mousemove="revealControls"
    @mouseleave="scheduleHideControls"
  >
    <div
      class="relative flex min-h-0 flex-1 items-center justify-center overflow-hidden"
      @click="togglePlayPause"
      @dblclick.prevent="toggleFullscreen"
    >
      <!-- 封面图：首帧解码呈现前承接画面 -->
      <img
        v-if="posterUrl"
        :src="posterUrl"
        alt=""
        aria-hidden="true"
        draggable="false"
        class="pointer-events-none absolute inset-0 h-full w-full object-contain transition-opacity duration-150"
        :class="firstFrame ? 'z-[1] opacity-0' : 'z-[3] opacity-100'"
      />

      <!-- 原生 HTML5 视频 -->
      <video
        v-if="videoMounted"
        ref="videoRef"
        playsinline
        preload="auto"
        controlslist="nodownload"
        class="relative z-[2] h-full w-full object-contain transition-opacity duration-150"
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

      <!-- 唯一统一的加载/缓冲动效 -->
      <div
        v-if="showSingleSpinner"
        class="pointer-events-none absolute inset-0 z-20 flex items-center justify-center"
      >
        <span class="inline-flex h-12 w-12 items-center justify-center rounded-full bg-black/55 backdrop-blur-sm">
          <Loader2 :size="26" class="animate-spin text-white/90" role="status" aria-label="正在加载视频" />
        </span>
      </div>

      <!-- 极简不可播重试卡片 -->
      <div
        v-else-if="phase === 'error'"
        class="relative z-20 flex max-w-sm flex-col items-center gap-3 rounded-2xl border border-white/15 bg-black/75 p-6 text-center text-white backdrop-blur"
        @click.stop
      >
        <p class="text-sm font-medium text-white/95">暂时无法播放</p>
        <p v-if="playbackError" class="text-xs text-white/80">{{ playbackError }}</p>
        <div class="flex items-center gap-2">
          <Button variant="outline" size="sm" class="border-white/20 bg-white/10 text-white hover:bg-white/20" :disabled="retrying" @click="handleRetryPlayback()">
            <RefreshCw :size="14" :class="{ 'animate-spin': retrying }" /> 重试
          </Button>
          <Button variant="outline" size="sm" :disabled="retrying" @click="handleRetryPlayback(true)">兼容播放</Button>
          <Button size="sm" @click="emit('download')">
            <Download :size="14" /> 下载原件
          </Button>
        </div>
      </div>

      <!-- 中央播放按钮（仅视频已就绪/暂停时显示，加载中绝不显示） -->
      <button
        v-if="showCenterAction"
        type="button"
        class="absolute z-20 inline-flex h-16 w-16 items-center justify-center rounded-full border border-white/20 bg-black/55 text-white backdrop-blur-md transition-transform hover:scale-105 active:scale-95"
        aria-label="播放"
        @click.stop="togglePlayPause"
      >
        <Play :size="28" class="translate-x-0.5 fill-white" />
      </button>

      <!-- 跨端播放进度接力提示 -->
      <div
        v-if="resumePromptSec !== null && videoMounted && phase !== 'loading' && phase !== 'error'"
        class="absolute bottom-16 right-4 z-30 flex max-w-[calc(100%-2rem)] flex-wrap items-center justify-end gap-2 rounded-xl border border-white/15 bg-black/80 px-3.5 py-2 text-xs text-white shadow-lg backdrop-blur"
        role="status"
        @click.stop
      >
        <span>{{ formatResumePrompt('VIDEO', resumePromptSec) }}</span>
        <Button size="sm" class="h-6 px-2.5 text-xs" @click="resumeVideoFromSaved">跳转播放</Button>
        <button type="button" class="inline-flex items-center text-white/70 hover:text-white" aria-label="忽略" @click="resumePromptSec = null">
          <X :size="14" />
        </button>
      </div>

      <!-- 底部播放控制栏 -->
      <div
        v-if="showBottomControls"
        class="absolute inset-x-0 bottom-0 z-20 flex flex-col gap-1.5 bg-gradient-to-t from-black/85 via-black/50 to-transparent px-4 pt-6 pb-3 transition-opacity duration-150"
        @click.stop
        @dblclick.stop
      >
        <!-- 进度条 -->
        <div
          ref="scrubTrackRef"
          class="group relative flex h-4 w-full cursor-pointer items-center touch-none"
          @pointerdown="onScrubPointerDown"
          @pointermove="onScrubPointerMove"
          @pointerup="onScrubPointerUp"
          @pointercancel="onScrubPointerUp"
        >
          <div class="relative h-1 w-full overflow-hidden rounded-full bg-white/25 transition-all group-hover:h-1.5">
            <div class="absolute inset-y-0 left-0 bg-white/40" :style="{ width: `${bufferedPercent}%` }" />
            <div class="absolute inset-y-0 left-0 bg-white" :style="{ width: `${progressPercent}%` }" />
          </div>
          <span
            class="pointer-events-none absolute top-1/2 h-3.5 w-3.5 -translate-x-1/2 -translate-y-1/2 rounded-full bg-white shadow transition-transform group-hover:scale-110"
            :style="{ left: `${progressPercent}%` }"
          />
        </div>

        <div class="flex items-center justify-between gap-3">
          <div class="flex items-center gap-2">
            <button
              type="button"
              class="inline-flex h-8 w-8 items-center justify-center rounded-full text-white hover:bg-white/15"
              :aria-label="phase === 'playing' ? '暂停' : '播放'"
              @click="togglePlayPause"
            >
              <Pause v-if="phase === 'playing'" :size="18" class="fill-white" />
              <Play v-else :size="18" class="translate-x-0.5 fill-white" />
            </button>

            <span class="text-xs font-medium text-white/85 tabular-nums">
              {{ formatDuration(displayedTime) }} / {{ formatDuration(duration) }}
            </span>
          </div>

          <div class="flex items-center gap-2">
            <!-- 音量 -->
            <div class="flex items-center gap-1.5">
              <button
                type="button"
                class="inline-flex h-8 w-8 items-center justify-center rounded-full text-white hover:bg-white/15"
                :aria-label="userMuted || volume === 0 ? '取消静音' : '静音'"
                @click="toggleMute"
              >
                <VolumeX v-if="userMuted || volume === 0" :size="18" />
                <Volume2 v-else :size="18" />
              </button>
              <input
                type="range"
                min="0"
                max="1"
                step="0.05"
                :value="userMuted ? 0 : volume"
                aria-label="音量"
                class="hidden h-1 w-20 cursor-pointer accent-white sm:block"
                @input="onVolumeInput(Number(($event.target as HTMLInputElement).value))"
              />
            </div>

            <!-- 清晰度切换（有 R2 轻量预览副本时可一键切换 流畅 / 原画） -->
            <button
              v-if="hasPreviewVariant || qualityMode === 'ORIGINAL'"
              type="button"
              class="inline-flex h-7 items-center justify-center rounded-full bg-white/10 px-2.5 text-xs font-medium text-white hover:bg-white/20"
              :title="qualityMode === 'ORIGINAL' ? '当前为原画，点击切回流畅预览' : '当前为流畅预览，点击切换原画'"
              @click="toggleQualityMode"
            >
              {{ qualityMode === 'ORIGINAL' ? '原画' : '流畅' }}
            </button>

            <!-- 倍速 -->
            <div class="relative">
              <button
                type="button"
                class="inline-flex h-7 min-w-11 items-center justify-center rounded-full bg-white/10 px-2.5 text-xs font-medium text-white tabular-nums hover:bg-white/20"
                aria-label="切换播放倍速"
                :aria-expanded="rateMenuOpen"
                @click="rateMenuOpen = !rateMenuOpen"
              >
                {{ playbackRate }}x
              </button>
              <div
                v-if="rateMenuOpen"
                class="absolute right-0 bottom-full mb-2 flex flex-col rounded-xl border border-white/15 bg-black/90 p-1 text-xs text-white shadow-xl backdrop-blur"
              >
                <button
                  v-for="r in PLAYBACK_RATES"
                  :key="r"
                  type="button"
                  class="min-w-14 rounded-lg px-3 py-1.5 text-center tabular-nums hover:bg-white/15"
                  :class="playbackRate === r ? 'bg-primary text-primary-foreground font-semibold' : ''"
                  @click="applyPlaybackRate(r)"
                >
                  {{ r }}x
                </button>
              </div>
            </div>

            <!-- 画中画 -->
            <button
              v-if="supportsPip"
              type="button"
              class="inline-flex h-8 w-8 items-center justify-center rounded-full text-white hover:bg-white/15"
              title="画中画"
              aria-label="画中画"
              @click="togglePip"
            >
              <PictureInPicture2 :size="17" />
            </button>

            <!-- 全屏 -->
            <button
              type="button"
              class="inline-flex h-8 w-8 items-center justify-center rounded-full text-white hover:bg-white/15"
              :title="isFullscreen ? '退出全屏' : '全屏'"
              :aria-label="isFullscreen ? '退出全屏' : '全屏'"
              @click="toggleFullscreen"
            >
              <Minimize v-if="isFullscreen" :size="17" />
              <Maximize v-else :size="17" />
            </button>
          </div>
        </div>
      </div>
    </div>
  </div>
</template>
