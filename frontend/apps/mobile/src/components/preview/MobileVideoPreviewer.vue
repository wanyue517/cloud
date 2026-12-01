<script setup lang="ts">
import { nextTick, onBeforeUnmount, ref, watch } from 'vue'
import { cachedNodeThumbnail } from '@/lib/thumb-cache'
import IosButton from '@/components/ios/IosButton.vue'
import { showToast } from '@/lib/feedback'
import { smoothScrollTo } from '@/lib/motion'
import { Loader2, Lock, Maximize2, Play, RefreshCw, Unlock, WifiOff, X } from '@lucide/vue'
import Player from 'xgplayer'
import 'xgplayer/dist/index.min.css'
import { isConflictError, normalizeErrorMessage } from '@repo/drive-core/errors'
import { formatBytes } from '@repo/drive-core/format'
import { createProgressReporter, formatResumePrompt, shouldPromptResume } from '@repo/drive-core/progress'
import {
  createMediaPlaybackSession,
  hasDecodedVideoFrame,
  needsVideoCompatibility,
  isQuickTimeVideo,
  monitorPlaybackClock,
} from '@repo/drive-core/media-playback'
import {
  attachHlsPlayback,
  supportsNativeHls,
  type VideoAssetType,
  type VideoStreamState,
} from '@repo/drive-core/video-streaming'
import { mobileDriveApi, type DriveNode, type PreviewAsset } from '@/api/drive'
import { formatMediaTime } from '@/lib/archive-tree'
import { networkPrefs, networkStatus, shouldWarnVideoOnNetwork } from '@/lib/network'
import { getNativePlatform } from '@/native/platform'
import { openNativeVideoPlayer, supportsNativeVideoPlayer } from '@/native/video-player'

const props = defineProps<{
  node: DriveNode
  versionId?: string
  privateMode?: boolean
  initialPreview?: Blob
}>()

defineEmits<{
  'toggle-chrome': []
  download: []
}>()

const containerRef = ref<HTMLElement | null>(null)
// All clients negotiate progressive playback; older servers retain MP4 fallback.
const preferProgressiveVideo = import.meta.env.VITE_PROGRESSIVE_VIDEO !== 'false'
const progressiveVideo = ref(preferProgressiveVideo)
const needsCellularConfirm = ref(false)
const loading = ref(true)
const transcodeAsset = ref<VideoStreamState | PreviewAsset | null>(null)
const errorText = ref('')
const retrying = ref(false)
const streamReady = ref(false)
const posterUrl = ref('')
const firstFrame = ref(false)
const nativePlayerAvailable = supportsNativeVideoPlayer()
const isIosWebKit =
  getNativePlatform() === 'ios' ||
  (typeof navigator !== 'undefined' && /iP(hone|ad|od)/i.test(navigator.userAgent))
const nativeDirectReady = ref(false)
const launchingNative = ref(false)
let activeStreamUrl = ''
let activeStreamMode: 'DIRECT' | 'PROXY' | undefined
let activeProxyFallbackAllowed = false
let nativeSavedPosition = 0
async function loadPoster(seq: number) {
  for (let attempt = 0; attempt < 8 && seq === runSeq && !firstFrame.value && !posterUrl.value; attempt++) {
    try {
      const blob = await mobileDriveApi.thumbnail(props.node.spaceId, props.node.id, 480, props.versionId ?? props.node.currentVersionId ?? undefined)
      if (seq !== runSeq || firstFrame.value || posterUrl.value) return
      if (blob.size && blob.type.startsWith('image/')) {
        posterUrl.value = URL.createObjectURL(blob)
        const media = containerRef.value?.querySelector('video')
        if (media) media.poster = posterUrl.value
        return
      }
    } catch { /* thumbnail is independent of video startup */ }
    await new Promise(resolve => setTimeout(resolve, 700))
  }
}
function clearPoster() {
  if (posterUrl.value) URL.revokeObjectURL(posterUrl.value)
  posterUrl.value = ''
}

// Gesture, speed & lock states
const VIDEO_RATES = [0.5, 0.75, 1, 1.25, 1.5, 2] as const
const currentRate = ref(1)
const rateMenuOpen = ref(false)
const rateMenuRef = ref<HTMLElement | null>(null)
watch(rateMenuOpen, async opened => {
  if (!opened) return
  await nextTick()
  const menu = rateMenuRef.value
  const selected = menu?.querySelector<HTMLElement>('[aria-pressed="true"]')
  if (menu && selected) smoothScrollTo(menu, selected.offsetTop - menu.clientHeight / 2 + selected.offsetHeight / 2)
})
const locked = ref(false)
const dimOpacity = ref(0) // 0..0.65 brightness mask
const gestureBadge = ref('')
const resumePromptSec = ref<number | null>(null)
let progressNode = { spaceId: props.node.spaceId, id: props.node.id }
const progressReporter = createProgressReporter(
  (sec) => mobileDriveApi.saveProgress(progressNode.spaceId, progressNode.id, 'VIDEO', sec),
  { intervalMs: 10_000 },
)

let player: Player | null = null
let pollTimer: ReturnType<typeof setTimeout> | null = null
let runSeq = 0
let playbackSession: ReturnType<typeof createMediaPlaybackSession> | undefined
let probeTimer: ReturnType<typeof setTimeout> | undefined
let compatibilityStarted = false
let compatibilityPosition = 0
let compatibilityPlaying = false
let originalNetworkFailed = false
let activeAsset: VideoAssetType = 'ORIGINAL'
let disposeHls: (() => void) | undefined
let disposeClock: (() => void) | undefined
let longPressTimer: ReturnType<typeof setTimeout> | null = null
let prevRate = 1
let speedBoosting = false
let touchStartX = 0
let touchStartY = 0
let gestureMode: '' | 'seek' | 'brightness' | 'volume' = ''
let gestureTracking = false
let gestureStartValue = 0
let seekTargetSec = 0

function clearPoll() {
  if (pollTimer) {
    clearTimeout(pollTimer)
    pollTimer = null
  }
}

function clearLongPress() {
  if (longPressTimer) {
    clearTimeout(longPressTimer)
    longPressTimer = null
  }
  window.removeEventListener('touchend', onGestureTouchEnd, true)
  window.removeEventListener('touchcancel', onGestureTouchEnd, true)
}

function destroyPlayer() {
  disposeClock?.()
  disposeClock = undefined
  disposeHls?.()
  disposeHls = undefined
  progressReporter.flush()
  progressReporter.reset()
  resumePromptSec.value = null
  clearPoll()
  clearLongPress()
  gestureTracking = false
  gestureMode = ''
  speedBoosting = false
  if (player) {
    try {
      player.destroy()
    } catch {
      // ignore destroy errors
    }
    player = null
  }
  streamReady.value = false
  gestureBadge.value = ''
}

function applyPlaybackRate(rate: number) {
  currentRate.value = rate
  rateMenuOpen.value = false
  if (!player) return
  player.playbackRate = rate
  const media = (player as unknown as { media?: HTMLMediaElement }).media
  if (media) {
    media.defaultPlaybackRate = rate
    media.playbackRate = rate
  }
}

async function mountPlayer(streamUrl: string, seq: number, position = 0, playing = false, hls = false) {
  if (seq !== runSeq) return
  destroyPlayer()
  activeStreamUrl = streamUrl
  firstFrame.value = false
  streamReady.value = true
  errorText.value = ''
  currentRate.value = 1
  rateMenuOpen.value = false
  await nextTick()
  if (seq !== runSeq || !containerRef.value) return
  const useNativeHls = hls && supportsNativeHls()
  const shouldAutoplay = playing && position <= 0 && !isIosWebKit
  player = new Player({
    el: containerRef.value,
    url: hls && !useNativeHls ? '' : streamUrl,
    playsinline: true,
    preload: isIosWebKit ? 'metadata' : 'auto',
    // The preview shell supplies the viewport; fluid mode forces a 16:9 box.
    fluid: false,
    width: '100%',
    height: '100%',
    videoFillMode: 'contain',
    ...(posterUrl.value ? { poster: posterUrl.value } : {}),
    autoplay: shouldAutoplay,
    defaultPlaybackRate: 1,
    // 关闭 xgplayer 内置倍速与内置长按倍速，统一由移动端触控倍速胶囊和手势层控制，彻底避免默认 2x 与冲突
    playbackRate: false,
    mobile: {
      disablePress: true,
      gestureX: false,
      gestureY: false,
    },
    download: false,
    lang: 'zh-cn',
  })
  const instance = player
  const clockMedia = instance.media as HTMLVideoElement
  if (clockMedia) disposeClock = monitorPlaybackClock(clockMedia, reason => {
    if (player !== instance || seq !== runSeq || (compatibilityStarted && activeAsset === 'ORIGINAL')) return
    if (reason === 'media' && activeAsset === 'ORIGINAL') {
      compatibilityPlaying = true
      console.debug('[video] buffered playback clock stalled; preparing compatibility stream')
      void beginTranscode(seq)
    } else {
      console.debug('[video] playback clock stalled:', reason)
      void playbackSession?.recover(reason)
    }
  })
  let savedResumePosition: number | null = null
  let resumePromptEvaluated = false
  const updateResumePrompt = () => {
    if (player !== instance || seq !== runSeq || savedResumePosition === null || resumePromptEvaluated) return
    const duration = Number(instance.duration)
    if (!Number.isFinite(duration) || duration <= 0) return
    resumePromptEvaluated = true
    if (shouldPromptResume('VIDEO', savedResumePosition, duration))
      resumePromptSec.value = savedResumePosition
  }
  player.on('loadedmetadata', updateResumePrompt)
  player.on('durationchange', updateResumePrompt)
  if (hls && !useNativeHls) instance.handleSource = false
  const startedAt = performance.now()
  const markReady = () => {
    if (player !== instance || seq !== runSeq) return
    loading.value = false
    playbackSession?.ready()
  }
  player.on('loadedmetadata', () => {
    if (player !== instance || seq !== runSeq) return
    console.debug('[video] metadata ms', Math.round(performance.now() - startedAt))
    // On iOS WKWebView, preload="auto" is throttled while paused, so canplay may not fire
    // until user interaction. Valid metadata proves the stream is reachable and decodable.
    if (isIosWebKit && !shouldAutoplay) {
      markReady()
    }
  })
  player.on('play', () => { if (player === instance) compatibilityPlaying = true })
  player.on('playing', () => {
    if (player === instance) {
      firstFrame.value = true
      markReady()
      console.debug('[video] playing ms', Math.round(performance.now() - startedAt))
    }
  })
  const markPlayable = () => {
    if (player !== instance || seq !== runSeq) return
    if (!firstFrame.value) console.debug('[video] first frame ms', Math.round(performance.now() - startedAt))
    firstFrame.value = true
    markReady()
  }
  // loadeddata signals the first decoded sample. Waiting for canplaythrough would
  // cause short/slow videos to buffer much more than is needed for the first frame.
  player.on('loadeddata', markPlayable)
  player.on('canplay', markPlayable)
  player.on('progress', () => {
    if (player === instance) playbackSession?.progress()
  })
  player.on('error', () => {
    if (player !== instance) return
    const media = (instance as unknown as { media?: HTMLMediaElement }).media
    // HTMLMediaElement error 2 is a transport failure, not an unsupported codec.
    originalNetworkFailed = media?.error?.code === 2
    void playbackSession?.recover(originalNetworkFailed ? 'network' : 'media')
  })
  player.once('loadedmetadata', () => {
    if (player !== instance) return
    if (position > 0) instance.currentTime = position
    if (playing && !isIosWebKit) void instance.play()?.catch(() => undefined)
  })
  const enforceInitialRate = () => {
    if (!player || speedBoosting) return
    const media = (player as unknown as { media?: HTMLMediaElement }).media
    if (media) {
      media.defaultPlaybackRate = currentRate.value
      if (media.playbackRate !== currentRate.value) {
        media.playbackRate = currentRate.value
      }
    }
    if (player.playbackRate !== currentRate.value) {
      player.playbackRate = currentRate.value
    }
  }
  player.on('ready', enforceInitialRate)
  player.on('loadedmetadata', enforceInitialRate)
  player.on('canplay', enforceInitialRate)
  player.on('play', enforceInitialRate)
  player.on('ratechange', () => {
    if (!player || speedBoosting) return
    const media = (player as unknown as { media?: HTMLMediaElement }).media
    const actual = Number(media?.playbackRate ?? player.playbackRate)
    if (Number.isFinite(actual) && actual > 0) {
      currentRate.value = actual
    }
  })
  player.on('timeupdate', () => {
    if (!player) return
    const sec = Number(player.currentTime)
    const media = containerRef.value?.querySelector('video')
    if (
      activeAsset === 'ORIGINAL' &&
      sec >= 2 &&
      media &&
      media.readyState >= 2 &&
      !hasDecodedVideoFrame(media)
    ) {
      void beginTranscode(seq)
      return
    }
    if (Number.isFinite(sec) && sec >= 1) {
      progressReporter.report(sec)
    }
  })
  player.on('pause', () => {
    if (player === instance) compatibilityPlaying = false
    progressReporter.flush()
  })
  void mobileDriveApi
    .getProgress(props.node.spaceId, props.node.id)
    .then((saved) => {
      if (seq !== runSeq || player !== instance || !saved || saved.progressType !== 'VIDEO') return
      savedResumePosition = saved.positionValue
      updateResumePrompt()
    })
    .catch(() => undefined)
  if (hls && !useNativeHls) {
    const media = instance.media as HTMLVideoElement
    const dispose = await attachHlsPlayback(media, streamUrl, (reason) => {
      if (player === instance) void playbackSession?.recover(reason)
    })
    if (seq !== runSeq || player !== instance) dispose()
    else disposeHls = dispose
  }
}

async function launchNativePlayback(seq = runSeq, forceProxy = false) {
  if (!nativePlayerAvailable || launchingNative.value || seq !== runSeq) return
  launchingNative.value = true
  const startPos = player ? Number(player.currentTime || 0) : nativeSavedPosition
  const rate = currentRate.value || 1
  if (player && !player.paused) {
    try { player.pause() } catch { /* ignore */ }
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
      nativeSavedPosition = result.ended ? 0 : result.currentTime
      if (player && !result.ended) player.currentTime = result.currentTime
      void mobileDriveApi.saveProgress(props.node.spaceId, props.node.id, 'VIDEO', nativeSavedPosition).catch(() => undefined)
    }
    if (result.failed) {
      if (mode === 'DIRECT' && fallbackAllowed && !forceProxy) {
        launchingNative.value = false
        activeStreamUrl = ''
        await launchNativePlayback(seq, true)
        return
      }
      if (activeAsset === 'ORIGINAL') {
        nativeDirectReady.value = false
        showToast('原生播放器不支持此编码，正在准备兼容流…')
        await beginTranscode(seq)
        return
      }
      showToast(result.error || '原生播放器播放失败')
    }
  } catch (err) {
    if (seq === runSeq) showToast(normalizeErrorMessage(err, '无法打开原生播放器'))
  } finally {
    launchingNative.value = false
  }
}

async function startPlayback(assetType: VideoAssetType, seq: number) {
  playbackSession?.dispose()
  activeAsset = assetType
  const versionId = props.versionId ?? props.node.currentVersionId ?? undefined
  playbackSession = createMediaPlaybackSession({
    requestAddress: (forceProxy) =>
      mobileDriveApi.streamTicket(props.node.spaceId, props.node.id, {
        versionId,
        assetType,
        forceProxy,
      }),
    applyAddress: async (address, position, playing) => {
      if (seq === runSeq) {
        activeStreamUrl = address.streamUrl
        activeStreamMode = address.mode
        activeProxyFallbackAllowed = Boolean(address.proxyFallbackAllowed)
      }
      if (seq === runSeq && address.assetType && address.assetType !== 'ORIGINAL') {
        activeAsset = address.assetType
        compatibilityStarted = true
        if (probeTimer) clearTimeout(probeTimer)
      }
      if (seq === runSeq)
        await mountPlayer(address.streamUrl, seq, position, playing, address.assetType === 'VIDEO_HLS')
    },
    getPosition: () => Number(player?.currentTime ?? compatibilityPosition),
    isPlaying: () => (player ? !player.paused || (compatibilityStarted && compatibilityPlaying) : compatibilityPlaying),
    proxyBeforeStartupFallback: true,
    directStartupMs: 8000,
    onStartupTimeout: () => {
      if (seq !== runSeq) return
      if (activeAsset === 'ORIGINAL' && !originalNetworkFailed) void beginTranscode(seq)
      else void playbackSession?.recover('timeout')
    },
    onFailure: (message, reason) => {
      if (seq !== runSeq) return
      if (assetType === 'ORIGINAL' && activeAsset === 'ORIGINAL' && reason === 'media') {
        void beginTranscode(seq)
      } else {
        destroyPlayer()
        errorText.value = message
        loading.value = false
      }
    },
  })
  await playbackSession.start()
}

async function beginTranscode(seq: number) {
  if (seq !== runSeq || compatibilityStarted) return
  compatibilityStarted = true
  compatibilityPosition = Number(player?.currentTime || 0)
  compatibilityPlaying = player ? (!player.paused || compatibilityPlaying) : compatibilityPlaying
  if (probeTimer) clearTimeout(probeTimer)
  playbackSession?.dispose()
  errorText.value = ''
  loading.value = true
  await pollTranscode(seq)
}

async function pollProbe(seq: number) {
  if (compatibilityStarted || seq !== runSeq) return
  try {
    const result = await mobileDriveApi.videoProbe(
      props.node.spaceId,
      props.node.id,
      props.versionId ?? props.node.currentVersionId ?? undefined,
    )
    if (seq !== runSeq) return
    if (result.status === 'PENDING' || result.status === 'PROCESSING') {
      probeTimer = setTimeout(() => {
        void pollProbe(seq)
      }, 2500)
    } else if (!nativePlayerAvailable && isQuickTimeVideo(props.node.name, props.node.mimeType) &&
      (result.status === 'READY' || result.strategy !== 'UNKNOWN')) {
      // Non-iOS WebViews often cannot decode QuickTime/HEVC MOV directly; normalize the container.
      if (!player || Number(player.currentTime) < 0.5 || player.paused) await beginTranscode(seq)
    } else if (needsVideoCompatibility(result, containerRef.value?.querySelector('video'))) {
      await beginTranscode(seq)
    }
  } catch {
    /* The original video can play even when probing is unavailable. */
  }
}

function resumeVideoFromSaved() {
  if (!player || resumePromptSec.value === null) return
  player.currentTime = resumePromptSec.value
  resumePromptSec.value = null
  void player.play()
}

async function pollTranscode(seq: number) {
  clearPoll()
  try {
    const versionId = props.versionId ?? props.node.currentVersionId ?? undefined
    let asset: VideoStreamState | PreviewAsset
    if (progressiveVideo.value) {
      try {
        asset = await mobileDriveApi.videoSession(props.node.spaceId, props.node.id, versionId)
      } catch (err) {
        const status = (err as { httpStatus?: number; code?: number })?.httpStatus
        if (!isConflictError(err) && status !== 404) throw err
        if (seq !== runSeq) return
        progressiveVideo.value = false
        asset = await mobileDriveApi.previewAsset(props.node.spaceId, props.node.id, 'VIDEO_MP4', versionId)
      }
    } else {
      asset = await mobileDriveApi.previewAsset(props.node.spaceId, props.node.id, 'VIDEO_MP4', versionId)
    }
    if (seq !== runSeq) return
    transcodeAsset.value = asset
    if (asset.status === 'READY' || asset.status === 'PLAYABLE') {
      const target = progressiveVideo.value ? 'VIDEO_HLS' : 'VIDEO_MP4'
      if (activeAsset !== target) {
        compatibilityPosition = Number(player?.currentTime ?? compatibilityPosition)
        compatibilityPlaying = player ? !player.paused || compatibilityPlaying : compatibilityPlaying
        await startPlayback(target, seq)
      }
      loading.value = false
      if (asset.status === 'PLAYABLE') pollTimer = setTimeout(() => void pollTranscode(seq), 3000)
    } else if (asset.status === 'PENDING' || asset.status === 'PROCESSING') {
      pollTimer = setTimeout(() => void pollTranscode(seq), 500)
    } else {
      if (progressiveVideo.value) {
        progressiveVideo.value = false
        await pollTranscode(seq)
        return
      }
      playbackSession?.dispose()
      destroyPlayer()
      errorText.value = asset.errorMessage || '视频处理失败，请重试'
      loading.value = false
    }
  } catch (err) {
    if (seq !== runSeq) return
    loading.value = false
    errorText.value = normalizeErrorMessage(err, '获取视频转码状态失败')
  }
}

async function startVideoFlow(bypassCellular = false) {
  const seq = ++runSeq
  playbackSession?.dispose()
  if (probeTimer) clearTimeout(probeTimer)
  compatibilityStarted = false
  compatibilityPosition = 0
  compatibilityPlaying = !isIosWebKit
  firstFrame.value = false
  originalNetworkFailed = false
  nativeDirectReady.value = false
  activeStreamUrl = ''
  activeStreamMode = undefined
  activeProxyFallbackAllowed = false
  nativeSavedPosition = 0
  progressiveVideo.value = preferProgressiveVideo
  destroyPlayer()
  progressNode = { spaceId: props.node.spaceId, id: props.node.id }
  errorText.value = ''
  transcodeAsset.value = null

  if (!bypassCellular && shouldWarnVideoOnNetwork(networkPrefs, networkStatus)) {
    needsCellularConfirm.value = true
    loading.value = false
    return
  }

  needsCellularConfirm.value = false
  loading.value = true
  if (!posterUrl.value) void loadPoster(seq)

  // On native iOS, QuickTime MOV (HEVC / HDR / Dolby Vision / VFR) plays instantaneously
  // via AVPlayerViewController with 0% server transcode cost and zero WKWebView timeline stalls.
  if (nativePlayerAvailable && isQuickTimeVideo(props.node.name, props.node.mimeType)) {
    activeAsset = 'ORIGINAL'
    nativeDirectReady.value = true
    loading.value = false
    const versionId = props.versionId ?? props.node.currentVersionId ?? undefined
    void mobileDriveApi.streamTicket(props.node.spaceId, props.node.id, { versionId, assetType: 'ORIGINAL' })
      .then((ticket) => {
        if (seq !== runSeq) return
        activeStreamUrl = ticket.streamUrl
        activeStreamMode = ticket.mode
        activeProxyFallbackAllowed = Boolean(ticket.proxyFallbackAllowed)
        if (ticket.assetType && ticket.assetType !== 'ORIGINAL') activeAsset = ticket.assetType
      })
      .catch(() => undefined)
    void mobileDriveApi.getProgress(props.node.spaceId, props.node.id)
      .then((saved) => {
        if (seq === runSeq && saved && saved.progressType === 'VIDEO' && saved.positionValue >= 5) {
          nativeSavedPosition = saved.positionValue
        }
      })
      .catch(() => undefined)
    return
  }

  try {
    await startPlayback('ORIGINAL', seq)
    if (seq === runSeq && activeAsset === 'ORIGINAL' && !compatibilityStarted) {
      if (!nativePlayerAvailable && progressiveVideo.value && isQuickTimeVideo(props.node.name, props.node.mimeType)) {
        // Start generating compatibility segments while the original buffers on non-iOS clients.
        void mobileDriveApi.videoSession(props.node.spaceId, props.node.id, props.versionId ?? props.node.currentVersionId ?? undefined)
          .then(asset => {
            if (seq === runSeq && !compatibilityStarted && (asset.status === 'PLAYABLE' || asset.status === 'READY') && (!player || Number(player.currentTime) < 0.5)) void beginTranscode(seq)
          }).catch(() => undefined)
      }
      void pollProbe(seq)
    }
  } catch (err) {
    if (seq !== runSeq) return
    loading.value = false
    errorText.value = normalizeErrorMessage(err, '视频加载失败')
  }
}

async function handleRetryTranscode() {
  if (retrying.value) return
  retrying.value = true
  const seq = ++runSeq
  playbackSession?.dispose()
  if (probeTimer) clearTimeout(probeTimer)
  destroyPlayer()
  errorText.value = ''
  try {
    activeAsset = 'ORIGINAL'
    const versionId = props.versionId ?? props.node.currentVersionId ?? undefined
    if (progressiveVideo.value) {
      try { await mobileDriveApi.videoSession(props.node.spaceId, props.node.id, versionId, true) }
      catch (err) {
        if (!isConflictError(err) && (err as { httpStatus?: number })?.httpStatus !== 404) throw err
        progressiveVideo.value = false
        await mobileDriveApi.retryPreviewAsset(props.node.spaceId, props.node.id, 'VIDEO_MP4', versionId)
      }
    } else await mobileDriveApi.retryPreviewAsset(props.node.spaceId, props.node.id, 'VIDEO_MP4', versionId)
    await pollTranscode(seq)
  } catch (err) {
    showToast(normalizeErrorMessage(err, '重试播放失败'))
  } finally {
    retrying.value = false
  }
}

watch(
  () => [props.node.spaceId, props.node.id, props.versionId ?? props.node.currentVersionId, props.node.hidden, props.privateMode] as const,
  () => {
    clearPoster()
    if (!props.privateMode && !props.node.hidden && (!props.versionId || props.versionId === props.node.currentVersionId)) {
      const poster = props.initialPreview ?? cachedNodeThumbnail(props.node)
      if (poster) posterUrl.value = URL.createObjectURL(poster)
    }
    locked.value = false
    dimOpacity.value = 0
    void startVideoFlow(false)
  },
  { immediate: true },
)

onBeforeUnmount(() => {
  clearPoster()
  playbackSession?.dispose()
  if (probeTimer) clearTimeout(probeTimer)
  runSeq += 1
  destroyPlayer()
})

// Touch gesture overlay handlers
function onGestureTouchStart(e: TouchEvent) {
  gestureTracking = false
  if (locked.value || !player || e.touches.length !== 1) return
  // 忽略点击在 xgplayer 任意控件（含中央播放键 xg-start、底部控制栏、图标、按钮）上的触控
  const target = e.target as HTMLElement | null
  if (
    target?.closest(
      '.xgplayer-controls, .xgplayer-start, xg-controls, xg-start, xg-icon, .xg-options-list, .viewer-rate-menu, button',
    )
  ) {
    return
  }

  const t = e.touches[0]!
  gestureTracking = true
  touchStartX = t.clientX
  touchStartY = t.clientY
  gestureMode = ''
  speedBoosting = false

  clearLongPress()
  // 在 window 捕获阶段监听抬起/取消，防止子元素隐藏或 stopPropagation 导致长按定时器泄漏
  window.addEventListener('touchend', onGestureTouchEnd, true)
  window.addEventListener('touchcancel', onGestureTouchEnd, true)

  longPressTimer = setTimeout(() => {
    if (!player || player.paused || gestureMode) return
    speedBoosting = true
    prevRate = currentRate.value || 1
    player.playbackRate = 2
    const media = (player as unknown as { media?: HTMLMediaElement }).media
    if (media) media.playbackRate = 2
    gestureBadge.value = '2.0x 倍速播放中'
  }, 450)
}

function onGestureTouchMove(e: TouchEvent) {
  if (!gestureTracking || locked.value || !player || e.touches.length !== 1 || speedBoosting) return
  const t = e.touches[0]!
  const dx = t.clientX - touchStartX
  const dy = t.clientY - touchStartY
  if (!gestureMode) {
    if (Math.hypot(dx, dy) < 12) return
    clearLongPress()
    if (Math.abs(dx) > Math.abs(dy)) {
      gestureMode = 'seek'
      gestureStartValue = Number(player.currentTime || 0)
      seekTargetSec = gestureStartValue
    } else if (touchStartX < window.innerWidth / 2) {
      gestureMode = 'brightness'
      gestureStartValue = dimOpacity.value
    } else {
      gestureMode = 'volume'
      gestureStartValue = Number(player.volume ?? 1)
    }
  }

  if (gestureMode === 'seek') {
    const dur = Number(player.duration || 0)
    const delta = Math.round((dx / window.innerWidth) * 90)
    seekTargetSec = Math.min(dur || gestureStartValue + delta, Math.max(0, gestureStartValue + delta))
    gestureBadge.value = `${formatMediaTime(seekTargetSec)} / ${formatMediaTime(dur)}`
  } else if (gestureMode === 'brightness') {
    // Drag up -> brighter (lower dimOpacity), drag down -> darker
    const nextDim = Math.min(0.65, Math.max(0, gestureStartValue + dy / 280))
    dimOpacity.value = nextDim
    const pct = Math.round((1 - nextDim / 0.65) * 100)
    gestureBadge.value = `亮度 ${pct}%`
  } else if (gestureMode === 'volume') {
    const nextVol = Math.min(1, Math.max(0, gestureStartValue - dy / 220))
    player.volume = nextVol
    gestureBadge.value = `音量 ${Math.round(nextVol * 100)}%`
  }
}

// When paused, horizontal drags may page the gallery. Playing video retains
// the full original gesture surface; its dedicated strip is always available.
function canPage() {
  if (nativeDirectReady.value) return !launchingNative.value
  return !locked.value && !rateMenuOpen.value && !speedBoosting && !gestureMode && (!player || player.paused)
}
function cancelPagingGesture() {
  gestureTracking = false
  clearLongPress()
  gestureMode = ''
  gestureBadge.value = ''
}
defineExpose({ canPage, cancelPagingGesture })

function onGestureTouchEnd(e?: TouchEvent) {
  gestureTracking = false
  clearLongPress()
  if (speedBoosting && player) {
    speedBoosting = false
    const restore = prevRate || 1
    player.playbackRate = restore
    const media = (player as unknown as { media?: HTMLMediaElement }).media
    if (media) media.playbackRate = restore
    currentRate.value = restore
  }
  if (gestureMode === 'seek' && player && e?.type !== 'touchcancel') {
    player.currentTime = seekTargetSec
  }
  gestureMode = ''
  gestureBadge.value = ''
}
</script>

<template>
  <div
    class="viewer-video-stage relative flex-1 min-h-0 flex flex-col items-center justify-center bg-black text-white overflow-hidden"
  >
    <img v-if="posterUrl && !firstFrame" :src="posterUrl" alt="" aria-hidden="true"
      class="pointer-events-none absolute inset-0 z-[1] h-full w-full object-contain" />
    <!-- 蜂窝流量提醒 -->
    <div
      v-if="needsCellularConfirm"
      class="mx-6 rounded-2xl border border-white/15 bg-white/10 p-5 text-center max-w-xs space-y-3 backdrop-blur"
    >
      <div
        class="mx-auto flex h-11 w-11 items-center justify-center rounded-full bg-amber-500/20 text-amber-300"
      >
        <WifiOff :size="20" />
      </div>
      <p class="text-sm font-semibold">当前处于移动网络</p>
      <p class="text-xs text-white/75">
        该视频大小为 {{ formatBytes(props.node.size) }}，继续播放将消耗移动流量。
      </p>
      <div class="flex gap-2 pt-1">
        <IosButton block size="small" round type="primary" @click="startVideoFlow(true)">继续播放</IosButton>
      </div>
    </div>

    <!-- iOS 原生直播入口（MOV/HEVC 零转码硬件直解） -->
    <div
      v-else-if="nativeDirectReady"
      class="relative z-10 flex flex-col items-center justify-center gap-3"
    >
      <button
        type="button"
        class="flex h-18 w-18 items-center justify-center rounded-full border border-white/25 bg-black/55 text-white shadow-xl backdrop-blur active:scale-95 transition-transform"
        :disabled="launchingNative"
        aria-label="播放视频"
        @click.stop="launchNativePlayback()"
      >
        <Loader2 v-if="launchingNative" :size="30" class="animate-spin" />
        <Play v-else :size="32" class="translate-x-0.5 fill-current" />
      </button>
      <span class="rounded-full bg-black/50 px-3 py-1 text-xs text-white/80 backdrop-blur">
        {{ launchingNative ? '正在打开原生播放器…' : '轻点使用原生播放器播放' }}
      </span>
    </div>

    <!-- 加载中 / 转码轮询 -->
    <div v-else-if="loading" class="absolute inset-0 z-10 pointer-events-none flex items-center justify-center">
      <Loader2 :size="28" class="animate-spin text-white/80" role="status" aria-label="正在加载视频" />
    </div>

    <div
      v-else-if="errorText || transcodeAsset?.status === 'FAILED'"
      class="relative z-10 mx-6 rounded-2xl border border-white/15 bg-white/10 p-5 text-center max-w-xs space-y-3 backdrop-blur"
    >
      <p class="text-sm font-semibold">视频预览失败</p>
      <p class="text-xs text-white/75 break-words">
        {{ transcodeAsset?.errorMessage || errorText || '视频暂时无法播放' }}
      </p>
      <div class="flex flex-col gap-2">
        <IosButton
          v-if="nativePlayerAvailable"
          block
          size="small"
          round
          type="primary"
          :loading="launchingNative"
          @click="launchNativePlayback()"
        >
          <span class="inline-flex items-center gap-1">
            <Maximize2 :size="13" />
            <span>使用原生播放器打开</span>
          </span>
        </IosButton>
        <IosButton
          v-if="transcodeAsset?.status === 'FAILED' || errorText"
          block
          size="small"
          round
          plain
          type="primary"
          :loading="retrying"
          @click="handleRetryTranscode"
        >
          <span class="inline-flex items-center gap-1">
            <RefreshCw :size="13" />
            <span>重试转码</span>
          </span>
        </IosButton>
      </div>
    </div>

    <!-- xgplayer 挂载容器 + 手势控制层 -->
    <div
      v-show="streamReady"
      class="viewer-video-player relative w-full flex-1 min-h-0 flex items-center justify-center transition-opacity duration-150"
      :class="{ 'opacity-0 pointer-events-none': loading }"
      @touchstart.passive="onGestureTouchStart"
      @touchmove.passive="onGestureTouchMove"
      @touchend.passive="onGestureTouchEnd"
      @touchcancel.passive="onGestureTouchEnd"
    >
      <div ref="containerRef" class="absolute inset-0 h-full w-full" />

      <!-- 亮度调节遮罩 -->
      <div
        v-if="dimOpacity > 0"
        class="pointer-events-none absolute inset-0 bg-black"
        :style="{ opacity: dimOpacity }"
      />

      <!-- 手势实时提示胶囊 -->
      <div
        v-if="gestureBadge"
        class="pointer-events-none absolute top-1/4 left-1/2 -translate-x-1/2 rounded-full bg-black/75 px-3.5 py-1.5 text-xs font-medium text-white backdrop-blur"
      >
        {{ gestureBadge }}
      </div>

      <!-- 跨端播放进度接力提示 -->
      <div
        v-if="resumePromptSec !== null"
        class="viewer-resume-prompt absolute top-3 right-3 z-20 flex h-9 max-w-[calc(100%-1.5rem)] items-center gap-1 rounded-xl bg-black/60 pl-3 pr-1 text-xs text-white backdrop-blur border border-white/10"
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

      <!-- 防误触锁屏按钮 -->
      <button
        type="button"
        class="viewer-video-lock viewer-icon-button absolute left-4 bottom-20 z-10 bg-black/55 text-white backdrop-blur"
        :aria-label="locked ? '解锁手势' : '锁定手势防误触'"
        :aria-pressed="locked"
        @click.stop="locked = !locked"
      >
        <Lock v-if="locked" :size="22" />
        <Unlock v-else :size="22" />
      </button>

      <!-- 移动端触控友好倍速切换按钮与弹层 -->
      <div class="viewer-speed-control absolute right-4 bottom-20 z-10 flex flex-col items-end gap-2" @click.stop>
        <button
          v-if="nativePlayerAvailable"
          type="button"
          class="viewer-speed-button inline-flex min-h-11 items-center gap-1.5 rounded-full bg-black/60 px-3.5 text-xs font-medium text-white backdrop-blur active:bg-black/80"
          :disabled="launchingNative"
          aria-label="使用原生播放器全屏播放"
          @click="launchNativePlayback()"
        >
          <Loader2 v-if="launchingNative" :size="14" class="animate-spin" />
          <Maximize2 v-else :size="14" />
          <span>原生播放</span>
        </button>

        <button
          type="button"
          class="viewer-speed-button min-h-12 min-w-16 rounded-full bg-black/60 px-4 text-sm font-medium text-white backdrop-blur active:bg-black/80 tabular-nums"
          aria-label="切换播放倍速"
          :aria-expanded="rateMenuOpen"
          @click="rateMenuOpen = !rateMenuOpen"
        >
          {{ currentRate }}x
        </button>

        <Transition name="m-slide-up">
          <div
            v-if="rateMenuOpen"
            ref="rateMenuRef"
            class="viewer-rate-menu flex flex-col rounded-2xl bg-black/90 p-1.5 text-sm text-white shadow-lg backdrop-blur border border-white/10"
          >
            <button
              v-for="r in VIDEO_RATES"
              :key="r"
              type="button"
              class="min-h-11 min-w-20 rounded-xl px-5 py-2 text-center tabular-nums"
              :class="
                currentRate === r ? 'bg-primary text-primary-foreground font-semibold' : 'active:bg-white/15'
              "
              :aria-pressed="currentRate === r"
              @click="applyPlaybackRate(r)"
            >
              {{ r }}x
            </button>
          </div>
        </Transition>
      </div>
    </div>
  </div>
</template>
