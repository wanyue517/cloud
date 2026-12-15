// Mobile preview, swipe carousel, and local media cache regression tests
const test = require('node:test')
const assert = require('node:assert/strict')
const path = require('node:path')
const { pathToFileURL } = require('node:url')

const markdownLibUrl = pathToFileURL(path.resolve(__dirname, '../src/lib/markdown.ts')).href
const pdfWindowUrl = pathToFileURL(path.resolve(__dirname, '../src/lib/pdf-window.ts')).href
const archiveTreeUrl = pathToFileURL(path.resolve(__dirname, '../src/lib/archive-tree.ts')).href
const thumbCacheUrl = pathToFileURL(path.resolve(__dirname, '../src/lib/thumb-cache.ts')).href

test('a pending thumbnail is retried rather than cached as permanently missing', async () => {
  const { createThumbLruCache } = await import(thumbCacheUrl)
  const cache = createThumbLruCache(3)
  let attempts = 0
  const fetcher = async () => { attempts++; return attempts === 1 ? new Blob([]) : new Blob(['image']) }
  assert.equal(await cache.getOrFetch('pending-video', fetcher), null)
  assert.ok(await cache.getOrFetch('pending-video', fetcher))
  assert.equal(attempts, 2)
  cache.clear()
})

test('M022: escapeHtml and highlightCodeSnippet safely encode and highlight code', async () => {
  const { escapeHtml, highlightCodeSnippet } = await import(markdownLibUrl)

  assert.equal(escapeHtml('<script>alert("x")</script>'), '&lt;script&gt;alert(&quot;x&quot;)&lt;/script&gt;')
  const highlighted = highlightCodeSnippet('const x: number = 42', 'typescript')
  assert.match(highlighted, /hljs-keyword/)
  assert.match(highlighted, /42/)

  // Unknown language safely escapes HTML
  const fallback = highlightCodeSnippet('<img src=x onerror=alert(1)>', 'unknown-lang')
  assert.equal(fallback.includes('<img'), false)
  assert.match(fallback, /&lt;img/)
})

test('M023/M024: PDF visible page window, zoom clamping, and Excel column labels', async () => {
  const { computeVisiblePageWindow, clampZoomScale, excelColumnLabel } = await import(pdfWindowUrl)

  assert.deepEqual(computeVisiblePageWindow(1, 10, 2), [1, 2, 3])
  assert.deepEqual(computeVisiblePageWindow(5, 10, 2), [3, 4, 5, 6, 7])
  assert.deepEqual(computeVisiblePageWindow(10, 10, 2), [8, 9, 10])
  assert.deepEqual(computeVisiblePageWindow(1, 0, 2), [])

  assert.equal(clampZoomScale(0.2), 0.5)
  assert.equal(clampZoomScale(3.5), 2.5)
  assert.equal(clampZoomScale(1.25), 1.25)

  assert.equal(excelColumnLabel(0), 'A')
  assert.equal(excelColumnLabel(25), 'Z')
  assert.equal(excelColumnLabel(26), 'AA')
  assert.equal(excelColumnLabel(27), 'AB')
})

test('M025/M026: archive directory listing, breadcrumbs, and media time formatting', async () => {
  const { listArchiveDirectory, archiveBreadcrumbs, formatMediaTime } = await import(archiveTreeUrl)

  const entries = [
    { path: 'docs/readme.md', name: 'readme.md', directory: false, size: 120, compressedSize: 80, modifiedAt: '' },
    { path: 'docs/sub/spec.pdf', name: 'spec.pdf', directory: false, size: 500, compressedSize: 400, modifiedAt: '' },
    { path: 'index.html', name: 'index.html', directory: false, size: 64, compressedSize: 40, modifiedAt: '' },
  ]

  const root = listArchiveDirectory(entries, '')
  assert.deepEqual(
    root.map(i => ({ name: i.name, directory: i.directory })),
    [
      { name: 'docs', directory: true },
      { name: 'index.html', directory: false },
    ],
  )

  const docs = listArchiveDirectory(entries, 'docs')
  assert.deepEqual(
    docs.map(i => ({ name: i.name, directory: i.directory })),
    [
      { name: 'sub', directory: true },
      { name: 'readme.md', directory: false },
    ],
  )

  assert.deepEqual(archiveBreadcrumbs('docs/sub'), [
    { label: 'docs', path: 'docs' },
    { label: 'sub', path: 'docs/sub' },
  ])

  assert.equal(formatMediaTime(0), '00:00')
  assert.equal(formatMediaTime(125), '02:05')
  assert.equal(formatMediaTime(3661), '1:01:01')
})

test('Thumb parity: supportsFileThumbnail matches PC coverage for images, videos, PDF, Office, audio, and code', async () => {
  const { supportsFileThumbnail } = await import(thumbCacheUrl)

  assert.equal(supportsFileThumbnail({ nodeType: 'FOLDER', name: 'photos' }), false)
  assert.equal(supportsFileThumbnail({ nodeType: 'FILE', name: 'a.jpg', mimeType: 'image/jpeg' }), true)
  assert.equal(supportsFileThumbnail({ nodeType: 'FILE', name: 'clip.mp4', mimeType: 'video/mp4' }), true)
  assert.equal(supportsFileThumbnail({ nodeType: 'FILE', name: 'spec.pdf', mimeType: 'application/pdf' }), true)
  assert.equal(supportsFileThumbnail({ nodeType: 'FILE', name: 'deck.pptx' }), true)
  assert.equal(supportsFileThumbnail({ nodeType: 'FILE', name: 'sheet.xlsx' }), true)
  assert.equal(supportsFileThumbnail({ nodeType: 'FILE', name: 'song.mp3' }), true)
  assert.equal(supportsFileThumbnail({ nodeType: 'FILE', name: 'app.ts' }), true)
  assert.equal(supportsFileThumbnail({ nodeType: 'FILE', name: 'README.md' }), true)
  assert.equal(supportsFileThumbnail({ nodeType: 'FILE', name: 'binary.exe' }), false)
})

test('transient thumbnail failures do not poison cache and list blobs can be reused', async () => {
  const { createThumbLruCache } = await import(thumbCacheUrl)
  const cache = createThumbLruCache(3)
  assert.equal(await cache.getOrFetch('photo', async () => { throw Error('temporary') }), null)
  const blob = new Blob(['photo'])
  assert.ok(await cache.getOrFetch('photo', async () => blob))
  assert.equal(cache.getBlob('photo'), blob)
  cache.clear()
  assert.equal(cache.getBlob('photo'), undefined)
})
test('image preview cache bounds bytes, evicts LRU and rejects stale session writes', async () => {
  const { createImagePreviewCache } = await import(pathToFileURL(path.resolve(__dirname, '../src/lib/image-preview-cache.ts')).href)
  const cache = createImagePreviewCache(6, 2)
  const gen = cache.generation()
  cache.set('a', new Blob(['123']), gen)
  cache.set('b', new Blob(['123']), gen)
  assert.ok(cache.get('a'))
  cache.set('c', new Blob(['123']), gen)
  assert.equal(cache.get('b'), undefined)
  cache.clear()
  cache.set('stale', new Blob(['123']), gen)
  assert.equal(cache.get('stale'), undefined)
  cache.set('large', new Blob(['1234567']), cache.generation())
  assert.equal(cache.get('large'), undefined)
})

test('media swipe locks an axis, resists edges, and snaps by distance or recent velocity', async () => {
  const { mediaDragAxis, pageDragOffset, mediaPageTarget, shouldDismissMedia } = await import(pathToFileURL(path.resolve(__dirname, '../src/lib/media-swipe.ts')).href)
  assert.equal(mediaDragAxis(4, 3, true), '')
  assert.equal(mediaDragAxis(60, 10, true), 'horizontal')
  assert.equal(mediaDragAxis(10, 60, true), 'dismiss')
  assert.equal(mediaDragAxis(10, 60, false), 'ignore')
  assert.equal(mediaDragAxis(3, -60, true), 'ignore')
  assert.ok(pageDragOffset(100, 400, false, true) > 22)
  assert.ok(pageDragOffset(100, 400, false, true) < 55)
  assert.equal(pageDragOffset(-150, 400, true, true), -150)
  assert.equal(mediaPageTarget(-130, 400, 0, true, true), 1)
  assert.equal(mediaPageTarget(45, 400, 0.7, true, true), -1)
  assert.equal(mediaPageTarget(150, 400, 0, false, true), 0)
  assert.equal(mediaPageTarget(30, 400, -1, true, true), 0)
  assert.equal(shouldDismissMedia(165, 800, 0), true)
  assert.equal(shouldDismissMedia(30, 800, 0), false)
})

test('media swipe uses smooth progressive resistance and velocity-dependent settling', async () => {
  const { rubberBand, pageDragOffset, dismissDragOffset, mediaSettleDuration, smoothMediaVelocity } = await import(pathToFileURL(path.resolve(__dirname, '../src/lib/media-swipe.ts')).href)
  assert.ok(rubberBand(100, 180) > rubberBand(50, 180))
  assert.ok(rubberBand(200, 180) - rubberBand(100, 180) < rubberBand(100, 180))
  assert.equal(rubberBand(-100, 180), -rubberBand(100, 180))
  assert.equal(pageDragOffset(412, 400, true, true), 412)
  assert.ok(pageDragOffset(450, 400, true, true) > 412)
  assert.ok(pageDragOffset(450, 400, true, true) < 450)
  assert.equal(dismissDragOffset(100, 800), 100)
  assert.ok(dismissDragOffset(600, 800) < 600)
  assert.ok(mediaSettleDuration(400, 1.5, 400) < mediaSettleDuration(400, 0, 400))
  assert.ok(smoothMediaVelocity(0, 100, 16) < 3.5)
})

test('thumbnail URLs remain valid while a mounted consumer holds a lease', async () => {
  const { createThumbLruCache } = await import(thumbCacheUrl)
  const revoked = []
  const cache = createThumbLruCache(2, url => revoked.push(url), 10)
  cache.set('a', 'blob:a', 5)
  const first = cache.acquire('a')
  const second = cache.acquire('a')
  cache.set('b', 'blob:b', 5)
  cache.set('c', 'blob:c', 5)
  assert.equal(cache.get('a'), null)
  assert.deepEqual(revoked, [])
  first.release()
  assert.deepEqual(revoked, [])
  second.release()
  assert.deepEqual(revoked, ['blob:a'])
  assert.equal(cache.stats().bytes, 10)
  const active = cache.acquire('b')
  let reset = 0
  const off = cache.onClear(() => reset++)
  cache.clear()
  assert.equal(reset, 1)
  assert.ok(revoked.includes('blob:b'))
  active.release()
  assert.equal(revoked.filter(url => url === 'blob:b').length, 1)
  off()
})

test('thumbnail keys share server size buckets and ignore metadata-only revisions', async () => {
  const { thumbnailCacheKey, thumbnailCandidateKeys } = await import(thumbCacheUrl)
  const node = { spaceId: 's', id: 'n', currentVersionId: 'v1', revision: 1 }
  assert.equal(thumbnailCacheKey(node, 360), thumbnailCacheKey(node, 480))
  assert.equal(thumbnailCacheKey(node, 480), thumbnailCacheKey({ ...node, revision: 2 }, 480))
  assert.notEqual(thumbnailCacheKey(node, 480), thumbnailCacheKey({ ...node, currentVersionId: 'v2' }, 480))
  assert.notEqual(thumbnailCacheKey(node, 480), thumbnailCacheKey({ ...node, spaceId: 'other' }, 480))
  assert.equal(thumbnailCandidateKeys(node, 360).length, 3)
})

test('preview cache separates original and screen, excludes private/hidden and scopes versions', async () => {
  const { createImagePreviewCache, previewImageKey } = await import(pathToFileURL(path.resolve(__dirname, '../src/lib/image-preview-cache.ts')).href)
  const node = { spaceId: 's', id: 'n', currentVersionId: 'v1' }
  const screen = previewImageKey('https://a', 'u', node, undefined, 'screen')
  const original = previewImageKey('https://a', 'u', node, undefined, 'original')
  assert.notEqual(screen, original)
  assert.notEqual(original, previewImageKey('https://b', 'u', node, undefined, 'original'))
  assert.notEqual(original, previewImageKey('https://a', 'other', node, undefined, 'original'))
  assert.notEqual(original, previewImageKey('https://a', 'u', node, 'v2', 'original'))
  assert.equal(previewImageKey('https://a', 'u', node, undefined, 'original', true), undefined)
  assert.equal(previewImageKey('https://a', 'u', { ...node, hidden: true }, undefined, 'original'), undefined)
  const cache = createImagePreviewCache(20, 3, 10000, 15)
  const bytes = new Blob(['0123456789'])
  cache.set(original, bytes, cache.generation())
  assert.equal(cache.get(original), bytes)
  assert.equal(cache.get(screen), undefined)
  cache.clear()
  assert.equal(cache.get(original), undefined)
})

test('viewer UX polish: no nav arrows, unified photo/video swipe, clean video errors, iOS privacy guard, live badge', () => {
  const fs = require('node:fs')
  const read = (rel) => fs.readFileSync(path.resolve(__dirname, rel), 'utf8')

  const shell = read('../src/components/preview/MobilePreviewShell.vue')
  assert.equal(shell.includes('media-image-navigation'), false)
  assert.equal(shell.includes('media-video-swipe-bar'), false)
  assert.equal(shell.includes('上一张'), false)
  assert.equal(shell.includes('下一个视频'), false)
  assert.match(shell, /mediaSiblings[\s\S]*mediaKindOf\(n\)\s*!==\s*''/)

  const video = read('../src/components/preview/MobileVideoPreviewer.vue')
  for (const forbidden of ['轻点使用原生播放器播放', '解码失败', '兼容转码', '重试转码', '使用原生播放器', 'xgplayer', 'monitorPlaybackClock', 'waitForPlayable']) {
    assert.equal(video.includes(forbidden), false, `MobileVideoPreviewer should not include "${forbidden}"`)
  }
  assert.match(video, /handleFullscreen/)
  assert.match(video, /launchNativePlayback/)
  assert.match(video, /<video[^>]*preload="auto"/)
  assert.match(video, /seekToTarget/)
  assert.match(video, /onVideoSeeked/)

  assert.match(shell, /mediaSlides/)
  assert.match(shell, /trackOffsetForIndex/)

  const lifecycle = read('../src/native/lifecycle.ts')
  assert.match(lifecycle, /if\s*\(!isNativeApp\(\)/)

  const security = read('../src/components/common/AppSecurityOverlay.vue')
  assert.match(security, /privacyBlurActive\.value\s*=\s*false/)

  const liveOverlay = read('../../../packages/ui/src/components/LivePhotoOverlay.vue')
  assert.match(liveOverlay, /<span>实况<\/span>/)
  assert.equal(liveOverlay.includes('实况处理失败'), false)

  const photos = read('../src/views/photos/index.vue')
  assert.match(photos, /item\.livePhoto/)
  assert.match(photos, /<span>实况<\/span>/)

  const privateView = read('../src/views/private/index.vue')
  assert.equal(privateView.includes('私密空间与隐藏文件独立隔离，未解锁前绝不加载或缓存任何内容。'), false)
  assert.equal(privateView.includes('SkeletonList'), false)
  assert.equal(privateView.includes('vault-idle-lock-select'), false)
  assert.match(privateView, /<DirectoryLoading/)
  assert.match(privateView, /<BottomSheet[^>]*createSpaceOpen/)
  assert.match(privateView, /loadFileViewMode/)
  assert.match(privateView, /preloadPrivateThumbnails/)
  assert.match(privateView, /m-icon-action-plain/)
  assert.match(privateView, /<FileBrowserContent/)

  const securityView = read('../src/views/settings/security.vue')
  assert.match(securityView, /settings-vault-idle-select/)

  const filesView = read('../src/views/files/index.vue')
  assert.match(filesView, /m-icon-action-plain/)
  assert.match(filesView, /aria-label="目录路径"/)
  assert.match(filesView, /@click="goBreadcrumb\(anc.id\)"/)
  assert.match(filesView, /<FileBrowserContent/)

  const sharedBrowser = read('../src/components/drive/FileBrowserContent.vue')
  assert.match(sharedBrowser, /<ParentFolderIcon/)
  assert.match(sharedBrowser, /返回上一级/)
})

test('persistent thumbnail store avoids redundant network fetches after memory eviction and clears on reset', async () => {
  const { createThumbLruCache } = await import(thumbCacheUrl)
  const disk = new Map()
  const store = {
    async get(key) { return disk.get(key) ?? null },
    async set(key, blob) { disk.set(key, blob) },
    async clear() { disk.clear() },
  }
  const cache = createThumbLruCache(1, () => {}, Number.POSITIVE_INFINITY, store)
  let fetches = 0
  const blobA = new Blob(['thumb-a'])
  const blobB = new Blob(['thumb-b'])

  assert.ok(await cache.getOrFetch('a', async () => { fetches++; return blobA }))
  assert.equal(fetches, 1)
  assert.ok(await cache.getOrFetch('b', async () => { fetches++; return blobB }))
  assert.equal(fetches, 2)
  // 'a' was evicted from 1-slot memory LRU, but hits local persistent store without calling fetcher again
  assert.ok(await cache.getOrFetch('a', async () => { fetches++; return blobA }))
  assert.equal(fetches, 2)

  cache.clear()
  assert.equal(disk.size, 0)
})

test('live photo blocks long-press until complete video loads, cache settings route exists, and file lists avoid SkeletonList', () => {
  const fs = require('node:fs')
  const read = (rel) => fs.readFileSync(path.resolve(__dirname, rel), 'utf8')

  const liveOverlay = read('../../../packages/ui/src/components/LivePhotoOverlay.vue')
  assert.match(liveOverlay, /if\s*\(!state\.value\?\.livePhoto\s*\|\|\s*!videoReady\.value/)
  assert.match(liveOverlay, /v-if="isPreparingLive"/)

  const router = read('../src/router/index.ts')
  assert.match(router, /path:\s*'cache'/)
  assert.match(router, /views\/settings\/cache\.vue/)

  const meView = read('../src/views/me/index.vue')
  assert.match(meView, /to="\/settings"/)
  assert.match(read('../src/views/settings/index.vue'), /to: '\/settings\/cache'/)

  for (const rel of [
    '../src/views/search/index.vue',
    '../src/views/photos/index.vue',
    '../src/views/trash/index.vue',
    '../src/views/shared/index.vue',
    '../src/views/shared/received.vue',
    '../src/views/home/index.vue',
    '../src/views/private/index.vue',
  ]) {
    assert.equal(read(rel).includes('SkeletonList'), false, `${rel} should use DirectoryLoading instead of SkeletonList`)
  }
})
