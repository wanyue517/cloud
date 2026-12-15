const { test } = require('node:test')
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')
const vm = require('node:vm')
const { createRequire } = require('node:module')

const root = path.resolve(__dirname, '../../..')
const dependency = createRequire(path.join(root, 'apps/web/package.json'))
const ts = dependency('typescript')

function loadTs(relative, dependencies = {}, globals = {}) {
  const source = fs.readFileSync(path.join(root, relative), 'utf8')
  const mod = { exports: {} }
  vm.runInNewContext(
    ts.transpileModule(source, {
      compilerOptions: {
        target: ts.ScriptTarget.ES2022,
        module: ts.ModuleKind.CommonJS,
        esModuleInterop: true,
      },
    }).outputText,
    {
      module: mod,
      exports: mod.exports,
      Error,
      console,
      Blob,
      Promise,
      Map,
      Set,
      require: name => dependencies[name] ?? dependency(name),
      ...globals,
    },
  )
  return mod.exports
}

function readWeb(relative) {
  return fs.readFileSync(path.join(root, 'apps/web/src', relative), 'utf8')
}

test('PC thumb-cache: LRU hit/miss, inflight dedup, and private-session lock auto-clear', async () => {
  const listeners = []
  const cache = loadTs('apps/web/src/lib/thumb-cache.ts', {
    '@repo/session/private-session': {
      onPrivateSessionChange: fn => {
        listeners.push(fn)
        return () => {}
      },
    },
  })

  let thumbFetches = 0
  const thumbBlob = new Blob(['thumb-bytes'], { type: 'image/webp' })
  const [a, b] = await Promise.all([
    cache.getOrFetchThumbnail('node1:v1:320', async () => {
      thumbFetches++
      await Promise.resolve()
      return thumbBlob
    }),
    cache.getOrFetchThumbnail('node1:v1:320', async () => {
      thumbFetches++
      return thumbBlob
    }),
  ])
  assert.equal(thumbFetches, 1, 'concurrent thumbnail requests should deduplicate inflight')
  assert.equal(a, thumbBlob)
  assert.equal(b, thumbBlob)
  assert.equal(await cache.matchThumbnailBlob('node1:v1:320'), thumbBlob)

  let previewFetches = 0
  const previewBlob = new Blob(['full-image-bytes'], { type: 'image/jpeg' })
  const p1 = await cache.getOrFetchPreviewBlob('node1:v1', async () => {
    previewFetches++
    return previewBlob
  })
  const p2 = await cache.getOrFetchPreviewBlob('node1:v1', async () => {
    previewFetches++
    return previewBlob
  })
  assert.equal(previewFetches, 1, 'second preview fetch should hit LRU cache')
  assert.equal(p1, previewBlob)
  assert.equal(p2, previewBlob)

  // Private space lock must clear both thumbnail and preview caches
  assert.equal(listeners.length, 1)
  listeners[0]({ reason: 'lock' })
  assert.equal(await cache.matchThumbnailBlob('node1:v1:320'), null)
  assert.equal(await cache.matchPreviewBlob('node1:v1'), null)
})

test('PC safeReturnPath allows /app/photos and router wires /app/photos', () => {
  const nav = loadTs('packages/session/navigation.ts')
  assert.equal(nav.safeReturnPath('/app/photos'), '/app/photos')
  assert.equal(nav.safeReturnPath('/app/photos?filter=VIDEO'), '/app/photos?filter=VIDEO')
  assert.equal(nav.safeReturnPath('/app/photos/evil'), '/app')

  const routerSrc = readWeb('router/index.ts')
  assert.match(routerSrc, /path:\s*'photos'/)
  assert.match(routerSrc, /name:\s*'photos'/)
})

test('PC ImagePreviewer uses instant thumbnail placeholder + full-res upgrade and gates Live Photo probing', () => {
  const src = readWeb('components/drive/preview/ImagePreviewer.vue')
  assert.match(src, /thumbUrl/, 'should hold thumbnail placeholder URL')
  assert.match(src, /matchThumbnailBlob|getOrFetchThumbnail/, 'should fetch/reuse thumbnail before full-res image')
  assert.match(src, /getOrFetchPreviewBlob/, 'should cache full-res image in preview LRU')
  assert.match(src, /正在加载高清原图/, 'should display subtle loading indicator while upgrading')
  assert.match(src, /canBeLivePhoto/, 'should gate LivePhotoOverlay to HEIC/HEIF/JPG/JPEG only')
  assert.match(src, /decoding="async"/, 'should decode preview images asynchronously')

  const dialogSrc = readWeb('components/drive/PreviewDialog.vue')
  assert.match(dialogSrc, /scheduleAdjacentPreload/, 'PreviewDialog should preload adjacent images')
  assert.match(dialogSrc, /getOrFetchPreviewBlob/, 'PreviewDialog preloader should populate preview LRU')
})

test('PC upload conflict compare dialog, apply-to-all, retry-all, and server status labels are wired', () => {
  const conflictSrc = readWeb('components/drive/UploadConflictDialog.vue')
  assert.match(conflictSrc, /保留两者/)
  assert.match(conflictSrc, /覆盖云端/)
  assert.match(conflictSrc, /跳过本次上传/)
  assert.match(conflictSrc, /为所有.*同名冲突项目执行此决定/)

  const taskCenterSrc = readWeb('components/drive/TaskCenterPanel.vue')
  assert.match(taskCenterSrc, /QUEUED:\s*'等待处理'/)
  assert.match(taskCenterSrc, /PROCESSING:\s*'正在完成处理'/)
  assert.match(taskCenterSrc, /FAILED:\s*'处理失败'/)
  assert.match(taskCenterSrc, /一键全部重试/)
  assert.match(taskCenterSrc, /UploadConflictDialog/)
  assert.match(taskCenterSrc, /resolve-conflict/)

  const driveSrc = readWeb('views/drive/index.vue')
  assert.match(driveSrc, /manualConflictOverrides/)
  assert.match(driveSrc, /resolveUploadConflict/)
  assert.match(driveSrc, /retryAllUploads/)
  assert.match(driveSrc, /@retry-all="retryAllUploads"/)
  assert.match(driveSrc, /@resolve-conflict="resolveUploadConflict"/)
})

test('PC drive directory thumbnails use IntersectionObserver viewport lazy-loading and Cloud Photos timeline is wired', () => {
  const driveSrc = readWeb('views/drive/index.vue')
  assert.match(driveSrc, /new IntersectionObserver/)
  assert.match(driveSrc, /registerThumbEl/)
  assert.match(driveSrc, /decoding="async"/)
  assert.match(driveSrc, /PhotosTimelinePanel/)
  assert.match(driveSrc, /云端相册/)

  const photosSrc = readWeb('components/drive/PhotosTimelinePanel.vue')
  assert.match(photosSrc, /drive\.mediaTimeline/)
  assert.match(photosSrc, /new IntersectionObserver/)
  assert.match(photosSrc, /decoding="async"/)
})
