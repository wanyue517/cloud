const test = require('node:test')
const assert = require('node:assert/strict')
const { pathToFileURL } = require('node:url')
const path = require('node:path')
const load = () => import(pathToFileURL(path.resolve(__dirname, '../src/media-playback.ts')).href)

async function fixture(mode = 'PROXY', onStartupTimeout, proxyBeforeStartupFallback = false, directStartupMs) {
  const { createMediaPlaybackSession } = await load()
  const timers = new Map()
  let next = 0
  const requests = []
  const failures = []
  const session = createMediaPlaybackSession({
    requestAddress: async forceProxy => {
      requests.push(forceProxy)
      return { streamUrl: '/video', expiresInSeconds: 1800,
        mode: forceProxy ? 'PROXY' : mode, proxyFallbackAllowed: mode === 'DIRECT' }
    },
    applyAddress: async () => {},
    getPosition: () => 0,
    isPlaying: () => false,
    onFailure: msg => failures.push(msg),
    onStartupTimeout,
    proxyBeforeStartupFallback,
    directStartupMs,
    now: () => 0,
    schedule: (callback, ms) => { timers.set(++next, { callback, ms }); return next },
    cancel: id => timers.delete(id),
  })
  const watchdog = () => [...timers.entries()].find(([, t]) => t.ms === 20_000)
  await session.start()
  return { session, requests, failures, watchdog, timers }
}

test('AUTO route with no media progress falls back early', async () => {
  const f = await fixture('DIRECT', undefined, true, 4000)
  const deadline = [...f.timers.values()].find(t => t.ms === 4000)
  deadline.callback()
  await new Promise(resolve => setImmediate(resolve))
  assert.deepEqual(f.requests, [false, true])
  f.session.dispose()
})

test('AUTO route retains direct playback when media is arriving', async () => {
  const f = await fixture('DIRECT', undefined, true, 4000)
  f.session.progress()
  const deadline = [...f.timers.values()].find(t => t.ms === 4000)
  deadline.callback()
  await new Promise(resolve => setImmediate(resolve))
  assert.deepEqual(f.requests, [false])
  f.session.dispose()
})

test('QuickTime detection and buffered playback distinguish a stalled clock from missing bytes', async () => {
  const { isQuickTimeVideo, hasBufferedPlayback } = await load()
  assert.equal(isQuickTimeVideo('clip.MOV', 'application/octet-stream'), true)
  assert.equal(isQuickTimeVideo('clip', 'video/quicktime'), true)
  assert.equal(isQuickTimeVideo('clip.mp4', 'video/mp4'), false)
  const media = { currentTime: 0, readyState: 2, buffered: { length: 1, start: () => 0, end: () => 2 } }
  assert.equal(hasBufferedPlayback(media), true)
  assert.equal(hasBufferedPlayback({ ...media, currentTime: 3 }), false)
  assert.equal(hasBufferedPlayback({ ...media, readyState: 3 }), true)
})

test('startup progress extends idle timeout and metadata clears it', async () => {
  const f = await fixture()
  const before = f.watchdog()[0]
  f.session.progress()
  assert.notEqual(f.watchdog()[0], before)
  f.session.ready()
  assert.equal(f.watchdog(), undefined)
  f.session.progress()
  assert.equal(f.watchdog(), undefined)
  f.session.dispose()
})

test('proxy transport error retries once without forcing transcoding', async () => {
  const f = await fixture()
  await f.session.recover('network')
  assert.deepEqual(f.requests, [false, false])
  assert.equal(f.failures.length, 0)
  await f.session.recover('network')
  assert.equal(f.failures.length, 1)
  f.session.dispose()
})

test('direct playback retains automatic proxy fallback', async () => {
  const f = await fixture('DIRECT')
  await f.session.recover('network')
  assert.deepEqual(f.requests, [false, true])
  assert.equal(f.failures.length, 0)
  f.session.dispose()
})

test('progress renews inactivity but not the absolute transport budget', async () => {
  const f = await fixture('DIRECT')
  const deadline = [...f.timers.entries()].find(([, t]) => t.ms === 120_000)
  const previous = f.watchdog()[0]
  f.session.progress()
  assert.notEqual(f.watchdog()[0], previous)
  assert.equal(f.timers.get(deadline[0]), deadline[1])
  f.timers.delete(deadline[0])
  deadline[1].callback()
  await new Promise(resolve => setImmediate(resolve))
  assert.deepEqual(f.requests, [false, true])
  f.session.ready()
  assert.equal([...f.timers.values()].some(t => t.ms === 120_000 || t.ms === 20_000), false)
  f.session.dispose()
})

test('startup inactivity tries proxy and bounded retry, not transcoding', async () => {
  let preparations = 0
  const f = await fixture('DIRECT', () => { preparations++ }, true)
  for (let i = 0; i < 3; i++) {
    const [id, timer] = f.watchdog()
    f.timers.delete(id)
    timer.callback()
    await new Promise(resolve => setImmediate(resolve))
  }
  assert.deepEqual(f.requests, [false, true, true])
  assert.equal(preparations, 0)
  assert.equal(f.failures.length, 1)
  f.session.dispose()
})

test('video dimensions alone do not prove that a picture was decoded', async () => {
  const { hasDecodedVideoFrame } = await load()
  const media = { videoWidth: 1920, videoHeight: 1080,
    getVideoPlaybackQuality: () => ({ totalVideoFrames: 0 }) }
  assert.equal(hasDecodedVideoFrame(media), false)
  media.getVideoPlaybackQuality = () => ({ totalVideoFrames: 5 })
  assert.equal(hasDecodedVideoFrame(media), true)
})

test('successful native HEVC decoding stays on the original while fragmented MP4 is optimized', async () => {
  const { needsVideoCompatibility } = await load()
  const media = { videoWidth: 1920, videoHeight: 1080,
    getVideoPlaybackQuality: () => ({ totalVideoFrames: 5, droppedVideoFrames: 0 }) }
  assert.equal(needsVideoCompatibility({ strategy: 'TRANSCODE', videoCodec: 'hevc', audioCodec: 'aac' }, media), false)
  assert.equal(needsVideoCompatibility({ strategy: 'REMUX', videoCodec: '', audioCodec: '' }, media), true)
  assert.equal(needsVideoCompatibility({ strategy: 'TRANSCODE', videoCodec: 'h264', audioCodec: 'ac3' }, media), true)
  // Paused HEVC-capable browser (totalVideoFrames === 0) must not be falsely forced to transcode
  const pausedHevcBrowser = {
    videoWidth: 1920,
    videoHeight: 1080,
    getVideoPlaybackQuality: () => ({ totalVideoFrames: 0, droppedVideoFrames: 0 }),
    canPlayType: (type) => type.includes('hvc1') ? 'probably' : '',
  }
  assert.equal(needsVideoCompatibility({ strategy: 'TRANSCODE', videoCodec: 'hevc', audioCodec: 'aac' }, pausedHevcBrowser), false)
  assert.equal(needsVideoCompatibility({ strategy: 'TRANSCODE', videoCodec: 'hevc', audioCodec: 'ac3' }, pausedHevcBrowser), true)
})

test('complete MP4 fallback rejects large and unknown versions', async () => {
  const { canUseCompleteVideoFallback, COMPLETE_VIDEO_FALLBACK_MAX_BYTES } = await load()
  assert.equal(canUseCompleteVideoFallback(2 * 1024 * 1024), true)
  assert.equal(canUseCompleteVideoFallback(COMPLETE_VIDEO_FALLBACK_MAX_BYTES), true)
  assert.equal(canUseCompleteVideoFallback(COMPLETE_VIDEO_FALLBACK_MAX_BYTES + 1), false)
  assert.equal(canUseCompleteVideoFallback(1024 ** 3), false)
  assert.equal(canUseCompleteVideoFallback(undefined), false)
  assert.equal(canUseCompleteVideoFallback(NaN), false)
  assert.equal(canUseCompleteVideoFallback(0), false)
})

test('actual decoder failures remain distinct from transport failures', async () => {
  const { classifyMediaFailure } = await load()
  assert.equal(classifyMediaFailure(3), 'media')
  assert.equal(classifyMediaFailure(4), 'media')
  assert.equal(classifyMediaFailure(2), 'network')
  assert.equal(classifyMediaFailure(1), 'network')
  assert.equal(classifyMediaFailure(undefined), 'network')
  const f = await fixture()
  await f.session.recover('media')
  assert.equal(f.failures.length, 1)
  assert.deepEqual(f.requests, [false])
  f.session.dispose()
})
