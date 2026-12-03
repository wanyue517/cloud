export interface PlaybackAddress {
  streamUrl: string
  expiresInSeconds: number
  expiresAt?: number
  mode?: 'DIRECT' | 'PROXY'
  proxyFallbackAllowed?: boolean
  assetType?: 'ORIGINAL' | 'VIDEO_MP4' | 'VIDEO_HLS'
}

/** Owns URL renewal, a single direct-to-proxy fallback, and the metadata/decode watchdog. */
export function createMediaPlaybackSession(deps: {
  requestAddress: (forceProxy: boolean) => Promise<PlaybackAddress>
  applyAddress: (address: PlaybackAddress, position: number, playing: boolean) => Promise<void>
  getPosition: () => number
  isPlaying: () => boolean
  onFailure: (message: string, reason?: 'network' | 'media' | 'timeout') => void
  /** @deprecated Network startup expiration must not trigger transcoding. */
  onStartupTimeout?: () => void
  /** @deprecated AUTO recovery always tries its permitted proxy. */
  proxyBeforeStartupFallback?: boolean
  directStartupMs?: number
  now?: () => number
  schedule?: (callback: () => void, ms: number) => unknown
  cancel?: (timer: unknown) => void
}) {
  const now = deps.now ?? Date.now
  const schedule = deps.schedule ?? ((callback, ms) => setTimeout(callback, ms))
  const cancel = deps.cancel ?? (timer => clearTimeout(timer as ReturnType<typeof setTimeout>))
  let disposed = false
  let busy = false
  let recoveryPending: 'network' | 'media' | 'timeout' | undefined
  let failed = false
  let forceProxy = false
  let current: PlaybackAddress | undefined
  let renewal: unknown
  let watchdog: unknown
  let startupDeadline: unknown
  let expiresAt = 0
  let retries = 0
  let directDeadline: unknown
  let receivedProgress = false
  let stallDeadline: unknown
  const startupIdleMs = 20_000
  const startupBudgetMs = 120_000
  const maxRetries = 1

  function clearTimers() {
    if (renewal !== undefined) cancel(renewal)
    if (watchdog !== undefined) cancel(watchdog)
    if (startupDeadline !== undefined) cancel(startupDeadline)
    startupDeadline = undefined
    if (directDeadline !== undefined) cancel(directDeadline)
    directDeadline = undefined
    receivedProgress = false
    if (stallDeadline !== undefined) cancel(stallDeadline)
    stallDeadline = undefined
    renewal = watchdog = undefined
  }

  function armWatchdog() {
    if (watchdog !== undefined) cancel(watchdog)
    watchdog = schedule(() => {
      watchdog = undefined
      void recover('timeout')
    }, startupIdleMs)
  }

  async function load() {
    if (disposed || busy || failed) return
    busy = true
    clearTimers()
    try {
      const address = await deps.requestAddress(forceProxy)
      if (disposed) return
      current = address
      expiresAt = address.expiresAt ?? now() + address.expiresInSeconds * 1000
      const position = deps.getPosition()
      const playing = deps.isPlaying()
      // Register before applying: a cached media source can become ready immediately.
      armWatchdog()
      // A bounded transport budget prevents endless progress events from hiding
      // a broken source. Neither timeout is evidence of codec incompatibility.
      startupDeadline = schedule(() => {
        startupDeadline = undefined
        void recover('timeout')
      }, startupBudgetMs)
      if (deps.directStartupMs && address.mode === 'DIRECT' && address.proxyFallbackAllowed && !forceProxy) {
        directDeadline = schedule(() => {
          directDeadline = undefined
          if (!receivedProgress) void recover('timeout')
        }, deps.directStartupMs)
      }
      await deps.applyAddress(address, Number.isFinite(position) ? position : 0, playing)
      if (disposed) return
      renewal = schedule(() => { void load() }, Math.max(1000, expiresAt - now() - 60000))
    } catch (error) {
      if (!disposed) fail(error instanceof Error ? error.message : '视频地址获取失败，请重试', 'network')
    } finally {
      busy = false
      if (recoveryPending) {
        const reason = recoveryPending
        recoveryPending = undefined
        void recover(reason)
      }
    }
  }

  function fail(message: string, reason?: 'network' | 'media' | 'timeout') {
    clearTimers()
    if (failed || disposed) return
    failed = true
    deps.onFailure(message, reason)
  }

  async function recover(reason: 'network' | 'media' | 'timeout' = 'media') {
    if (disposed || failed) return
    if (busy) {
      recoveryPending = reason
      return
    }
    if (current && now() >= expiresAt) { await load(); return }
    if (current?.mode === 'DIRECT' && current.proxyFallbackAllowed && !forceProxy) {
      forceProxy = true
      retries = 0
      await load()
      return
    }
    if (reason !== 'media' && retries < maxRetries) {
      retries++
      await load()
      return
    }
    fail(reason === 'media' ? '视频加载或解码失败，请重试；也可尝试兼容转码或下载原件' : '视频数据长时间未到达，请检查网络或存储连接后重试', reason)
  }

  return {
    start: load,
    recover,
    waiting() {
      if (disposed || failed || stallDeadline !== undefined || startupDeadline !== undefined) return
      stallDeadline = schedule(() => { stallDeadline = undefined; void recover('network') }, 10_000)
    },
    progress() {
      receivedProgress = true
      if (stallDeadline !== undefined) { cancel(stallDeadline); stallDeadline = undefined }
      // Extend only the inactivity timer; keep a bounded transport budget.
      if (!disposed && !failed && watchdog !== undefined) armWatchdog()
    },
    ready() {
      receivedProgress = true
      if (stallDeadline !== undefined) cancel(stallDeadline)
      stallDeadline = undefined
      if (directDeadline !== undefined) cancel(directDeadline)
      directDeadline = undefined
      if (watchdog !== undefined) cancel(watchdog)
      if (startupDeadline !== undefined) cancel(startupDeadline)
      startupDeadline = undefined
      watchdog = undefined
      recoveryPending = undefined
      retries = 0
    },
    dispose() { disposed = true; clearTimers() },
  }
}

/** MOV may decode a still frame and seek normally but fail to advance during play. */
export function isQuickTimeVideo(name: string, mimeType?: string | null): boolean {
  return /\.mov$/i.test(name) || mimeType?.split(';')[0]?.trim().toLowerCase() === 'video/quicktime'
}

export function hasBufferedPlayback(media: Pick<HTMLMediaElement, 'currentTime' | 'readyState' | 'buffered'>): boolean {
  if (media.readyState >= 3) return true
  for (let i = 0; i < media.buffered.length; i++) {
    if (media.buffered.start(i) <= media.currentTime + 0.05 && media.buffered.end(i) - media.currentTime >= 0.25) return true
  }
  return false
}

/** A decoded frame or a seek is not evidence of continuous playback. */
export function monitorPlaybackClock(media: HTMLVideoElement, onStall: (reason: 'media' | 'network') => void): () => void {
  let lastTime = media.currentTime
  let lastAdvance = performance.now()
  let reported = false
  const reset = () => { lastTime = media.currentTime; lastAdvance = performance.now(); reported = false }
  const tick = () => {
    if ((typeof document !== 'undefined' && document.visibilityState !== 'visible') || media.paused || media.ended || media.seeking || (Number.isFinite(media.duration) && media.duration - media.currentTime < 0.1)) { reset(); return }
    if (Math.abs(media.currentTime - lastTime) >= 0.08) { reset(); return }
    const buffered = hasBufferedPlayback(media)
    if (!reported && performance.now() - lastAdvance >= (buffered ? 3500 : 10000)) {
      reported = true
      onStall(buffered ? 'media' : 'network')
    }
  }
  media.addEventListener('play', reset)
  media.addEventListener('seeked', reset)
  const timer = setInterval(tick, 500)
  return () => { clearInterval(timer); media.removeEventListener('play', reset); media.removeEventListener('seeked', reset) }
}

export function hasDecodedVideoFrame(media: HTMLVideoElement): boolean {
  if (media.videoWidth === 0 || media.videoHeight === 0) return false
  if (typeof media.getVideoPlaybackQuality !== 'function') return true
  const quality = media.getVideoPlaybackQuality()
  return quality.totalVideoFrames - (quality.droppedVideoFrames ?? 0) > 0
}

export function canBrowserDecodeHevc(media?: HTMLVideoElement | null): boolean {
  if (!media || typeof media.canPlayType !== 'function') return false
  return Boolean(
    media.canPlayType('video/mp4; codecs="hvc1.1.6.L93.B0"') ||
    media.canPlayType('video/mp4; codecs="hev1.1.6.L93.B0"'),
  )
}

export function needsVideoCompatibility(probe: { strategy: string; videoCodec: string; audioCodec: string }, media?: HTMLVideoElement | null): boolean {
  if (probe.strategy !== 'REMUX' && probe.strategy !== 'TRANSCODE') return false
  const audioOk = ['', 'aac', 'mp3', 'opus', 'vorbis', 'flac'].includes(probe.audioCodec)
  if (!audioOk || !probe.videoCodec) return true
  // Keep successful native/hardware decoding, including HEVC-capable browsers (Safari/iOS/modern Chrome),
  // even before the user taps play (when totalVideoFrames is still 0).
  if (media && hasDecodedVideoFrame(media)) return false
  if ((probe.videoCodec === 'hevc' || probe.videoCodec === 'hvc1') && canBrowserDecodeHevc(media)) return false
  return true
}

/** A complete MP4 preview downloads/materializes the source before playback. */
export const COMPLETE_VIDEO_FALLBACK_MAX_BYTES = 200 * 1024 * 1024
export function canUseCompleteVideoFallback(size: number | null | undefined): boolean {
  return typeof size === 'number' && Number.isFinite(size) && size > 0 && size <= COMPLETE_VIDEO_FALLBACK_MAX_BYTES
}
export const COMPLETE_VIDEO_FALLBACK_MESSAGE = '流式兼容播放暂不可用。为避免长时间下载和转码，大文件或未知大小的历史版本不会生成完整 MP4，请重试原件、流式兼容播放或下载原件。'

/** An unspecified player error is not enough to conclude that decoding failed. */
export function classifyMediaFailure(code?: number): 'media' | 'network' {
  return code === 3 || code === 4 ? 'media' : 'network'
}
