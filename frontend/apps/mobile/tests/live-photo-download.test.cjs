const { test } = require('node:test')
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')
const vm = require('node:vm')
const ts = require('typescript')

function fixture({ app = 'mobile', native = false, android = false, live = true, status = 'READY' } = {}) {
  const calls = []
  const api = {
    livePhoto: async (node, version) => { calls.push(['inspect', version]); return { livePhoto: live, status } },
    motionPhoto: async (node, version) => { calls.push(['motion', version]); return new Blob(['motion']) },
    livePhotoOriginals: async (node, version) => { calls.push(['archive', version]); return new Blob(['zip']) },
    downloadContent: async (space, node, version) => { calls.push(['original', version]); return new Blob(['original']) },
    content: async (node, version) => { calls.push(['original', version]); return new Blob(['original']) },
  }
  const module = { exports: {} }
  const source = fs.readFileSync(path.resolve(__dirname, `../../${app}/src/lib/download-node.ts`), 'utf8')
  vm.runInNewContext(ts.transpileModule(source, { compilerOptions: { target: ts.ScriptTarget.ES2022, module: ts.ModuleKind.CommonJS } }).outputText, {
    module, exports: module.exports, Blob, Error, Promise,
    navigator: { userAgent: android ? 'Android' : 'Desktop' },
    setTimeout: callback => callback(),
    require: name => {
      if (name === '@/api/drive') return { drive: api, mobileDriveApi: api }
      if (name === '@repo/drive-core/preview-registry') return { resolvePreviewKind: () => 'image' }
      if (name === '@/native/live-photo') return { supportsNativeLivePhoto: () => native, saveNativeLivePhoto: async (node, version) => { calls.push(['native-save', version]) } }
      if (name === '@/stores/downloads') return { isNativeDownloadQueueEnabled: () => false, enqueueNativeDownload: async () => {} }
      if (name === './file-actions' || name === '@/utils/request') return {
        triggerBlobDownload: (blob, name) => calls.push(['download', name]), saveBlob: (blob, name) => calls.push(['download', name]),
      }
      throw new Error(`Unexpected dependency ${name}`)
    },
  })
  return { calls, download: () => module.exports.downloadNode({ id: '1', spaceId: '2', name: 'photo.heic', currentVersionId: '9007199254741009' }) }
}

test('the ordinary download action saves complete iOS live originals through Photos', async () => {
  const f = fixture({ native: true })
  await f.download()
  assert.deepEqual(f.calls, [['inspect', '9007199254741009'], ['native-save', '9007199254741009']])
})

for (const app of ['mobile', 'web']) {
  test(`${app}: Android downloads a compatible Motion Photo with the correct filename`, async () => {
    const f = fixture({ app, android: true })
    await f.download()
    assert.deepEqual(f.calls.slice(1), [['motion', '9007199254741009'], ['download', 'photoMP.jpg']])
  })
  test(`${app}: desktop/browser downloads preserve both tracks in a single archive`, async () => {
    const f = fixture({ app })
    await f.download()
    assert.deepEqual(f.calls.slice(1), [['archive', '9007199254741009'], ['download', 'photo.zip']])
  })
  test(`${app}: ordinary images keep the original download behavior`, async () => {
    const f = fixture({ app, live: false })
    await f.download()
    assert.deepEqual(f.calls.slice(1), [['original', '9007199254741009'], ['download', 'photo.heic']])
  })
  test(`${app}: failed processing never silently downloads a static photo as a live photo`, async () => {
    const f = fixture({ app, android: true, status: 'FAILED' })
    await assert.rejects(f.download())
    assert.equal(f.calls.some(call => call[0] === 'download'), false)
  })
}
