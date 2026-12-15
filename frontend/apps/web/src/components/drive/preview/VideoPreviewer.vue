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
import {
  attachHlsPlayback,
  supportsNativeHls,
  type VideoAssetType,
} from '@repo/drive-core/video-streaming'
import { drive, type DriveNode, type Version } from '@/api/drive'

type PlaybackPhase = 'loading' | 'ready' | 'playing' | 'buffering' | 'paused' | 'error'
type VideoElementWithWebkit = HTMLVideoElement & {
  webkitEnterFullscreen?: () => void
}

export interface VideoPreviewSource {
  posterUrl?: string
  fetchPoster?: () => Promise<Blob>
  resolveStream: (quality: 'AUTO' | 'ORIGINAL') => Promise<{ streamUrl: string; assetType?: VideoAssetType }>
  allowDownload?: boolean
  disableProgress?: boolean
}

const props = defineProps<{ node: DriveNode; version?: Version; source?: VideoPreviewSource }>()
const emit = defineEmits<{ download: [] }>()

const PLAYBACK_RATES = [0.5, 0.75, 1, 1.25, 1.5, 2] as const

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
let waitingTimer: number | null = null
let controlsHideTimer: number | null = null
let seekUnlockTimer: number | null = null
let disposeHls: (() => void) | undefined
let pendingStartPos = 0
let savedResumePosition: number | null = null
let resumePromptEvaluated = false
let seekLocked = false
let wasPlayingBeforeScrub = false

const progressReporter = createProgressReporter(
  (sec) => (props.source?.disableProgress ? Promise.resolve() : drive.saveProgress(props.node, 'VIDEO', sec)),
  { intervalMs: 10_000 },
)

const displayedTime = computed(() => (scrubbing.value ? scrubPreviewTime.value : currentTime.value))
const progressPercent = computed(() => (duration.value > 0 ? Math.min(100, Math.max(0, (displayedTime.value / duration.value) * 100)) : 0))
const bufferedPercent = computed(() => (duration.value > 0 ? Math.min(100, Math.max(0, (bufferedEnd.value / duration.value) * 100)) : 0))
const showSingleSpinner = computed(() => phase.value === 'loading' || phase.value === 'buffering')
const showCenterAction = computed(() => {
  if (showSingleSpinner.value || phase.value === 'error') return false
  return phase.value === 'ready' || phase.value === 'paused'
})
const showBottomControls = computed(
  () => videoMounted.value && phase.value !== 'error' && (controlsVisible.value || phase.value === 'paused' || phase.value === 'ready' || scrubbing.value || rateMenuOpen.value),
)

function clearTimers() {
  if (waitingTimer !== null) {
    window.clearTimeout(waitingTimer)
    waitingTimer = null
  }
  if (controlsHideTimer !== null) {
    window.clearTimeout(controlsHideTimer)
    controlsHideTimer = null
  }
  if (seekUnlockTimer !== null) {
    window.clearTimeout(seekUnlockTimer)
    seekUnlockTimer = null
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
    if (posterUrl.value.startsWith('blob:')) URL.revokeObjectURL(posterUrl.value)
    posterUrl.value = ''
  }
}

async function loadPoster(currentPosterSeq: number) {
  clearPoster()
  if (props.source?.posterUrl) {
    posterUrl.value = props.source.posterUrl
    return
  }
  try {
    const fetchFn = props.source?.fetchPoster ?? (() => drive.thumbnail(props.node, 640, props.version?.id ?? props.node.currentVersionId ?? undefined))
    const blob = await fetchFn()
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

function describeMediaError(code?: number): string {
  switch (code) {
    case 1:
      return '视频加载被中断，请重试'
    case 2:
      return '网络连接不稳定，无法从存储读取该视频，请检查网络后重试'
    case 3:
    case 4:
      return '当前浏览器暂不支持该视频格式或编码，建议下载原件观看'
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
 * 存储即源站：视频存在哪里（R2 / OSS / S3 / 本地）就直接从哪里拉取，
 * 不做超时降级代理、不做静音预热回绕、不做看门狗强杀重连；
 * 真正失败时明确区分网络问题与格式问题并提示用户。
 */
async function loadVideo(startPos = 0) {
  const seq = ++runSeq
  const currentPosterSeq = ++posterSeq
  teardownVideo()
  pendingStartPos = startPos
  playbackError.value = ''
  phase.value = 'loading'
  controlsVisible.value = true

  void loadPoster(currentPosterSeq)
  if (startPos <= 0 && !props.source?.disableProgress) {
    void drive.getProgress(props.node).then((saved) => {
      if (seq !== runSeq || !saved || saved.progressType !== 'VIDEO') return
      savedResumePosition = saved.positionValue
      evaluateResumePrompt()
    }).catch(() => undefined)
  }

  const versionId = props.version?.id ?? props.node.currentVersionId ?? undefined
  let ticket: { streamUrl: string; assetType?: VideoAssetType }
  try {
    ticket = props.source
      ? await props.source.resolveStream(qualityMode.value)
      : await drive.streamTicket(props.node, {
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
  if (resolvedAsset === 'VIDEO_MP4') hasPreviewVariant.value = true

  videoMounted.value = true
  await nextTick()
  const el = videoRef.value
  if (!el || seq !== runSeq) return

  el.muted = userMuted.value
  el.volume = volume.value
  el.defaultPlaybackRate = playbackRate.value
  el.playbackRate = playbackRate.value

  const isHls = resolvedAsset === 'VIDEO_HLS'
  if (isHls && !supportsNativeHls(el)) {
    try {
      el.removeAttribute('src')
      const dispose = await attachHlsPlayback(el, ticket.streamUrl, (reason) => {
        if (seq !== runSeq) return
        failPlayback(
          reason === 'media'
            ? '当前浏览器暂不支持该视频格式或编码，建议下载原件观看'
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
    await loadVideo(currentTime.value)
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
    firstFrame.value = true
    phase.value = 'playing'
    scheduleHideControls()
  }
}

function togglePlayPause() {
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
  void loadVideo(pos)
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
  const target = resumePromptSec.value
  resumePromptSec.value = null
  seekToTarget(target, true)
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
  const el = videoRef.value as VideoElementWithWebkit | null
  if (el && typeof el.webkitEnterFullscreen === 'function') {
    el.webkitEnterFullscreen()
  }
}

function onFullscreenChange() {
  isFullscreen.value = Boolean(document.fullscreenElement)
}

function clearWaitingTimer() {
  if (waitingTimer !== null) {
    window.clearTimeout(waitingTimer)
    waitingTimer = null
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
  waitingTimer = window.setTimeout(() => {
    waitingTimer = null
    const el = videoRef.value
    if (el && !el.paused && el.readyState < 3 && phase.value !== 'error') {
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

function onVideoSeeking() {
  if (phase.value !== 'error' && !scrubbing.value) {
    phase.value = 'buffering'
  }
}

function onVideoSeeked() {
  if (seekUnlockTimer !== null) {
    window.clearTimeout(seekUnlockTimer)
    seekUnlockTimer = null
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
  if (!el || scrubbing.value || seekLocked || el.seeking) return
  const sec = Number(el.currentTime)
  if (Number.isFinite(sec)) {
    currentTime.value = sec
    if (sec >= 1) progressReporter.report(sec)
  }
  if (Number.isFinite(el.duration) && el.duration > 0) duration.value = el.duration
  updateBuffered(el)
}

function onVideoProgress() {
  if (videoRef.value) updateBuffered(videoRef.value)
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
  if (seekUnlockTimer !== null) window.clearTimeout(seekUnlockTimer)
  seekUnlockTimer = window.setTimeout(() => {
    seekUnlockTimer = null
    seekLocked = false
  }, 4000)
  try {
    el.currentTime = clamped
  } catch {
    seekLocked = false
  }
}

// Progress bar pointer scrubbing: pause immediately on drag so audio stops cleanly,
// and hold seek lock until `seeked` completes so `timeupdate` never snaps the thumb back.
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
  seekToTarget(target, wasPlayingBeforeScrub)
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
    class="relative flex h-full min-h-0 flex-1 flex-col bg-transparent text-white select-none overflow-hidden"
    @mousemove="revealControls"
    @mouseleave="scheduleHideControls"
  >
    <div
      class="relative flex min-h-0 flex-1 items-center justify-center overflow-hidden"
      @click="togglePlayPause"
      @dblclick.prevent="toggleFullscreen"
    >
      <!-- 封面图：与视频保持 100% 相同的全画幅容器尺寸，首帧出现前无缝承接 -->
      <img
        v-if="posterUrl"
        :src="posterUrl"
        alt=""
        aria-hidden="true"
        draggable="false"
        class="video-poster-img pointer-events-none absolute inset-0 h-full w-full !max-h-none !p-0 object-contain transition-opacity duration-150"
        :class="firstFrame ? 'z-[1] opacity-0' : 'z-[3] opacity-100'"
      />

      <!-- 原生 HTML5 视频：preload="metadata" 按需 Range 拉取，零冗余预下载 -->
      <video
        v-if="videoMounted"
        ref="videoRef"
        playsinline
        preload="metadata"
        controlslist="nodownload"
        class="absolute inset-0 z-[2] h-full w-full object-contain transition-opacity duration-150"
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
        class="pointer-events-none absolute inset-0 z-20 flex items-center justify-center p-6"
      >
        <div
          class="pointer-events-auto flex w-full max-w-sm max-h-full overflow-y-auto flex-col items-center gap-3 rounded-2xl border border-white/15 bg-black/75 p-6 text-center text-white backdrop-blur"
          @click.stop
        >
          <p class="text-sm font-medium text-white/95">暂时无法播放</p>
          <p v-if="playbackError" class="text-xs text-white/80 break-words">{{ playbackError }}</p>
          <div class="flex items-center gap-2">
            <Button variant="outline" size="sm" class="border-white/20 bg-white/10 text-white hover:bg-white/20" :disabled="retrying" @click="handleRetryPlayback">
              <RefreshCw :size="14" :class="{ 'animate-spin': retrying }" /> 重试
            </Button>
            <Button v-if="source?.allowDownload !== false" size="sm" @click="emit('download')">
              <Download :size="14" /> 下载原件
            </Button>
          </div>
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
