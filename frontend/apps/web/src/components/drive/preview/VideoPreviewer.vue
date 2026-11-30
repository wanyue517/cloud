<script setup lang="ts">
import { nextTick, onBeforeUnmount, onMounted, ref, watch } from 'vue'
import Player from 'xgplayer'
import 'xgplayer/dist/index.min.css'
import { AlertCircle, Download, Loader2, RefreshCw } from '@lucide/vue'
import { Button } from '@repo/ui/button'
import { createProgressReporter, formatResumePrompt, shouldPromptResume } from '@repo/drive-core/progress'
import { createMediaPlaybackSession, hasDecodedVideoFrame, needsVideoCompatibility, isQuickTimeVideo, monitorPlaybackClock } from '@repo/drive-core/media-playback'
import { attachHlsPlayback, type VideoAssetType, type VideoStreamState } from '@repo/drive-core/video-streaming'
import { drive, type DriveNode, type PreviewAsset, type Version } from '@/api/drive'

const props = defineProps<{ node: DriveNode; version?: Version }>()
const emit = defineEmits<{ download: [] }>()
const progressiveVideo = ref(import.meta.env.VITE_PROGRESSIVE_VIDEO !== 'false')

const containerRef = ref<HTMLElement | null>(null)
const loading = ref(true)
const posterUrl = ref('')
const firstFrame = ref(false)
function clearPoster() {
  if (posterUrl.value) URL.revokeObjectURL(posterUrl.value)
  posterUrl.value = ''
}
async function loadPoster(currentSeq: number) {
  for (let attempt = 0; attempt < 8 && currentSeq === seq && !firstFrame.value; attempt++) {
    try {
      const blob = await drive.thumbnail(props.node, 480, props.version?.id ?? props.node.currentVersionId ?? undefined)
      if (currentSeq !== seq || firstFrame.value) return
      if (blob.size && blob.type.startsWith('image/')) {
        clearPoster(); posterUrl.value = URL.createObjectURL(blob)
        const media = containerRef.value?.querySelector('video')
        if (media) media.poster = posterUrl.value
        return
      }
    } catch { /* thumbnail must never delay playback */ }
    await new Promise(resolve => setTimeout(resolve, 700))
  }
}
const error = ref('')
const transcodeAsset = ref<VideoStreamState | PreviewAsset | null>(null)
const retrying = ref(false)
const streamUrl = ref('')
const playbackRate = ref(1)
const playbackRates = [0.5, 0.75, 1, 1.25, 1.5, 2]
const resumePromptSec = ref<number | null>(null)
const progressReporter = createProgressReporter(
  (sec) => drive.saveProgress(props.node, 'VIDEO', sec),
  { intervalMs: 10_000 },
)

let player: Player | null = null
let pollTimer: number | null = null
let seq = 0
let playbackSession: ReturnType<typeof createMediaPlaybackSession> | undefined
let probeTimer: number | null = null
let compatibilityStarted = false
let compatibilityPosition = 0
let compatibilityPlaying = false
let activeAsset: VideoAssetType = 'ORIGINAL'
let disposeHls: (() => void) | undefined
let disposeClock: (() => void) | undefined

function destroyPlayer() {
  disposeClock?.()
  disposeClock = undefined
  disposeHls?.()
  disposeHls = undefined
  progressReporter.flush()
  progressReporter.reset()
  resumePromptSec.value = null
  if (player) {
    try { player.destroy() } catch { /* ignore */ }
    player = null
  }
}

function clearPoll() {
  if (probeTimer !== null) window.clearTimeout(probeTimer)
  probeTimer = null
  if (pollTimer !== null) {
    window.clearTimeout(pollTimer)
    pollTimer = null
  }
}

async function mountPlayer(url: string, currentSeq: number, position = 0, playing = false, hls = false) {
  streamUrl.value = url
  firstFrame.value = false
  loading.value = false
  error.value = ''
  await nextTick()
  if (currentSeq !== seq) return
  destroyPlayer()
  if (!containerRef.value) return
  player = new Player({
    el: containerRef.value,
    url: hls ? '' : url,
    preload: 'auto',
    ...(posterUrl.value ? { poster: posterUrl.value } : {}),
    autoplay: playing && position <= 0,
    fluid: false,
    width: '100%',
    height: '100%',
    playbackRate: playbackRates,
    defaultPlaybackRate: playbackRate.value,
    pip: true,
    lang: 'zh-cn',
  })
  const instance = player
  const clockMedia = instance.media as HTMLVideoElement
  if (clockMedia) disposeClock = monitorPlaybackClock(clockMedia, reason => {
    if (player !== instance || currentSeq !== seq || (compatibilityStarted && activeAsset === 'ORIGINAL')) return
    if (reason === 'media' && activeAsset === 'ORIGINAL') {
      compatibilityPlaying = true
      console.debug('[video] buffered playback clock stalled; preparing compatibility stream')
      void beginTranscode(currentSeq)
    } else {
      console.debug('[video] playback clock stalled:', reason)
      void playbackSession?.recover(reason)
    }
  })
  let savedResumePosition: number | null = null
  let resumePromptEvaluated = false
  const updateResumePrompt = () => {
    if (player !== instance || currentSeq !== seq || savedResumePosition === null || resumePromptEvaluated) return
    const duration = Number(instance.duration)
    if (!Number.isFinite(duration) || duration <= 0) return
    resumePromptEvaluated = true
    if (shouldPromptResume('VIDEO', savedResumePosition, duration)) resumePromptSec.value = savedResumePosition
  }
  player.on('loadedmetadata', updateResumePrompt)
  player.on('durationchange', updateResumePrompt)
  if (hls) instance.handleSource = false
  const startedAt = performance.now()
  player.on('loadedmetadata', () => { if (player === instance) console.debug('[video] metadata ms', Math.round(performance.now() - startedAt)) })
  player.on('loadeddata', () => { if (player === instance) { firstFrame.value = true; console.debug('[video] first frame ms', Math.round(performance.now() - startedAt)) } })
  player.on('play', () => { if (player === instance) compatibilityPlaying = true })
  player.on('playing', () => { if (player === instance) { loading.value = false; playbackSession?.ready(); console.debug('[video] playing ms', Math.round(performance.now() - startedAt)) } })
  player.on('canplay', () => { if (player === instance) { firstFrame.value = true; playbackSession?.ready() } })
  player.on('progress', () => { if (player === instance) playbackSession?.progress() })
  player.on('error', () => {
    if (player !== instance) return
    const media = (instance as unknown as { media?: HTMLMediaElement }).media
    // HTMLMediaElement error 2 is a transport failure, not an unsupported codec.
    void playbackSession?.recover(media?.error?.code === 2 ? 'network' : 'media')
  })
  player.once('loadedmetadata', () => {
    if (player !== instance) return
    if (position > 0) instance.currentTime = position
    if (playing) void instance.play()?.catch(() => undefined)
  })
  player.on('ratechange', () => {
    if (player && Number.isFinite(player.playbackRate)) {
      playbackRate.value = player.playbackRate
    }
  })
  player.on('timeupdate', () => {
    if (!player) return
    const sec = Number(player.currentTime)
    if (Number.isFinite(sec) && sec >= 1) progressReporter.report(sec)
    const media = containerRef.value?.querySelector('video')
    // Audio can play without a decodable picture and may never raise an error.
    if (activeAsset === 'ORIGINAL' && sec >= 2 && media && media.readyState >= 2 && !hasDecodedVideoFrame(media)) {
      void beginTranscode(currentSeq)
    }
  })
  player.on('pause', () => { if (player === instance) compatibilityPlaying = false; progressReporter.flush() })
  void drive.getProgress(props.node).then((saved) => {
    if (currentSeq !== seq || player !== instance || !saved || saved.progressType !== 'VIDEO') return
    savedResumePosition = saved.positionValue
    updateResumePrompt()
  }).catch(() => undefined)
  if (hls) {
    const media = instance.media as HTMLVideoElement
    const dispose = await attachHlsPlayback(media, url, reason => {
      if (player === instance) void playbackSession?.recover(reason)
    })
    if (currentSeq !== seq || player !== instance) dispose()
    else disposeHls = dispose
  }
}

async function startPlayback(assetType: VideoAssetType, currentSeq: number) {
  playbackSession?.dispose()
  activeAsset = assetType
  const versionId = props.version?.id ?? props.node.currentVersionId ?? undefined
  playbackSession = createMediaPlaybackSession({
    requestAddress: forceProxy => drive.streamTicket(props.node, { versionId, assetType, forceProxy }),
    applyAddress: async (address, position, playing) => {
      if (currentSeq === seq && address.assetType && address.assetType !== 'ORIGINAL') {
        activeAsset = address.assetType
        compatibilityStarted = true
        clearPoll()
      }
      if (currentSeq === seq) await mountPlayer(address.streamUrl, currentSeq, position, playing, address.assetType === 'VIDEO_HLS')
    },
    getPosition: () => Number(player?.currentTime ?? compatibilityPosition),
    isPlaying: () => player ? !player.paused || (compatibilityStarted && compatibilityPlaying) : compatibilityPlaying,
    proxyBeforeStartupFallback: true,
    directStartupMs: 4000,
    onStartupTimeout: () => {
      if (currentSeq !== seq) return
      if (activeAsset === 'ORIGINAL') void beginTranscode(currentSeq)
      else void playbackSession?.recover('timeout')
    },
    onFailure: (message, reason) => {
      if (currentSeq !== seq) return
      if (assetType === 'ORIGINAL' && activeAsset === 'ORIGINAL' && reason === 'media') {
        void beginTranscode(currentSeq)
      } else { error.value = message; loading.value = false }
    },
  })
  await playbackSession.start()
}

async function beginTranscode(currentSeq: number) {
  if (currentSeq !== seq || compatibilityStarted) return
  compatibilityStarted = true
  compatibilityPosition = Number(player?.currentTime || 0)
  compatibilityPlaying = compatibilityPlaying || Boolean(player && !player.paused)
  clearPoll()
  playbackSession?.dispose()
  error.value = ''
  loading.value = true
  await pollTranscode(currentSeq)
}

async function pollProbe(currentSeq: number) {
  if (compatibilityStarted || currentSeq !== seq) return
  try {
    const result = await drive.videoProbe(props.node, props.version?.id ?? props.node.currentVersionId ?? undefined)
    if (currentSeq !== seq) return
    if (result.status === 'PENDING' || result.status === 'PROCESSING') {
      probeTimer = window.setTimeout(() => { void pollProbe(currentSeq) }, 2500)
    } else if (isQuickTimeVideo(props.node.name, props.node.mimeType) &&
      (result.status === 'READY' || result.strategy !== 'UNKNOWN')) {
      // MOV can decode single frames but stall its timeline on WebKit. Normalize
      // the container regardless of the first-frame check, unless already advancing.
      if (!player || Number(player.currentTime) < 0.5 || player.paused) await beginTranscode(currentSeq)
    } else if (needsVideoCompatibility(result, containerRef.value?.querySelector('video'))) {
      await beginTranscode(currentSeq)
    }
  } catch {
    // Playback remains independent of probe availability.
  }
}

function resumeVideoFromSaved() {
  if (!player || resumePromptSec.value === null) return
  player.currentTime = resumePromptSec.value
  resumePromptSec.value = null
  void player.play()
}

async function pollTranscode(currentSeq: number) {
  try {
    const versionId = props.version?.id ?? props.node.currentVersionId ?? undefined
    let asset: VideoStreamState | PreviewAsset
    if (progressiveVideo.value) {
      try { asset = await drive.videoSession(props.node, versionId) }
      catch (e) {
        const status = (e as { httpStatus?: number; code?: number }).httpStatus ?? (e as { code?: number }).code
        if (status !== 409 && status !== 404) throw e
        if (currentSeq !== seq) return
        progressiveVideo.value = false
        asset = await drive.previewAsset(props.node, 'VIDEO_MP4', versionId)
      }
    } else asset = await drive.previewAsset(props.node, 'VIDEO_MP4', versionId)
    if (currentSeq !== seq) return
    transcodeAsset.value = asset
    if (asset.status === 'READY' || asset.status === 'PLAYABLE') {
      const target = progressiveVideo.value ? 'VIDEO_HLS' : 'VIDEO_MP4'
      if (activeAsset !== target) {
        compatibilityPosition = Number(player?.currentTime ?? compatibilityPosition)
        compatibilityPlaying = player ? !player.paused || compatibilityPlaying : compatibilityPlaying
        await startPlayback(target, currentSeq)
      }
      loading.value = false
      if (asset.status === 'PLAYABLE') pollTimer = window.setTimeout(() => { void pollTranscode(currentSeq) }, 3000)
      return
    }
    if (asset.status === 'PENDING' || asset.status === 'PROCESSING') {
      pollTimer = window.setTimeout(() => { void pollTranscode(currentSeq) }, 500)
    } else {
      if (progressiveVideo.value) {
        progressiveVideo.value = false
        await pollTranscode(currentSeq)
        return
      }
      playbackSession?.dispose()
      destroyPlayer()
      streamUrl.value = ''
      error.value = asset.errorMessage || '视频处理失败，请重试'
      loading.value = false
    }
  } catch (e) {
    if (currentSeq !== seq) return
    error.value = e instanceof Error ? e.message : '视频转码状态查询失败'
    loading.value = false
  }
}

async function retryTranscode() {
  playbackSession?.dispose()
  destroyPlayer()
  streamUrl.value = ''
  retrying.value = true
  error.value = ''
  clearPoll()
  const currentSeq = ++seq
  try {
    compatibilityStarted = true
    activeAsset = 'ORIGINAL'
    const versionId = props.version?.id ?? props.node.currentVersionId ?? undefined
    if (progressiveVideo.value) {
      try { transcodeAsset.value = await drive.videoSession(props.node, versionId, true) }
      catch (e) {
        const status = (e as { httpStatus?: number; code?: number }).httpStatus ?? (e as { code?: number }).code
        if (status !== 409 && status !== 404) throw e
        progressiveVideo.value = false
        transcodeAsset.value = await drive.retryPreviewAsset(props.node, 'VIDEO_MP4', versionId)
      }
    } else transcodeAsset.value = await drive.retryPreviewAsset(props.node, 'VIDEO_MP4', versionId)
    pollTimer = window.setTimeout(() => { void pollTranscode(currentSeq) }, 1500)
  } catch (e) {
    error.value = e instanceof Error ? e.message : '重试播放失败'
  } finally {
    retrying.value = false
  }
}

async function loadVideo() {
  playbackSession?.dispose()
  compatibilityStarted = false
  compatibilityPosition = 0
  compatibilityPlaying = false
  clearPoll()
  destroyPlayer()
  streamUrl.value = ''
  const currentSeq = ++seq
  clearPoster()
  firstFrame.value = false
  progressiveVideo.value = import.meta.env.VITE_PROGRESSIVE_VIDEO !== 'false'
  void loadPoster(currentSeq)
  loading.value = true
  error.value = ''
  transcodeAsset.value = null
  try {
    await startPlayback('ORIGINAL', currentSeq)
    if (currentSeq === seq && activeAsset === 'ORIGINAL' && !compatibilityStarted) {
      if (progressiveVideo.value && isQuickTimeVideo(props.node.name, props.node.mimeType)) {
        void drive.videoSession(props.node, props.version?.id ?? props.node.currentVersionId ?? undefined)
          .then(asset => {
            if (currentSeq === seq && !compatibilityStarted && (asset.status === 'PLAYABLE' || asset.status === 'READY') && (!player || Number(player.currentTime) < 0.5)) void beginTranscode(currentSeq)
          }).catch(() => undefined)
      }
      void pollProbe(currentSeq)
    }
  } catch (e) {
    if (currentSeq !== seq) return
    error.value = e instanceof Error ? e.message : '视频加载失败'
    loading.value = false
  }
}

watch(() => [props.node.id, props.version?.id], () => { void loadVideo() })
onMounted(() => { void loadVideo() })
onBeforeUnmount(() => {
  playbackSession?.dispose()
  seq++
  clearPoster()
  clearPoll()
  destroyPlayer()
  streamUrl.value = ''
})
</script>

<template>
  <div class="flex h-full min-h-0 flex-1 flex-col bg-black/95">
    <div class="relative flex min-h-0 flex-1 items-center justify-center">
      <img v-if="posterUrl && !firstFrame" :src="posterUrl" alt="" class="absolute inset-0 z-[1] h-full w-full object-contain pointer-events-none" />
      <Loader2 v-if="loading" role="status" aria-label="正在加载视频" :size="28" class="absolute z-10 animate-spin text-white/80" />
      <div v-else-if="error || transcodeAsset?.status === 'FAILED'" class="flex max-w-md flex-col items-center gap-3 rounded-xl bg-zinc-900 p-6 text-center text-zinc-100">
        <AlertCircle :size="32" class="text-red-400" />
        <p class="text-sm font-medium">视频加载失败</p>
        <p class="text-xs text-zinc-400">{{ error || transcodeAsset?.errorMessage }}</p>
        <div class="flex gap-2">
          <Button variant="outline" size="sm" :disabled="retrying" @click="retryTranscode">
            <RefreshCw :size="14" /> 重试转码
          </Button>
          <Button size="sm" @click="emit('download')"><Download :size="14" /> 下载原件</Button>
        </div>
      </div>
      <div v-show="streamUrl && !error" ref="containerRef" class="h-full w-full" />
      <div
        v-if="resumePromptSec !== null && streamUrl && !loading && !error"
        class="absolute bottom-16 right-4 z-30 flex max-w-[calc(100%-2rem)] flex-wrap items-center justify-end gap-2 rounded-xl border border-white/15 bg-black/80 px-3.5 py-2 text-xs text-white shadow-lg backdrop-blur"
        role="status"
        @click.stop
      >
        <span>{{ formatResumePrompt('VIDEO', resumePromptSec) }}</span>
        <Button size="sm" class="h-6 px-2.5 text-xs" @click="resumeVideoFromSaved">跳转播放</Button>
        <button type="button" class="text-white/70 hover:text-white" @click="resumePromptSec = null">忽略</button>
      </div>
    </div>
  </div>
</template>
