const { test } = require('node:test')
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')
const vm = require('node:vm')
const ts = require('typescript')

function fixture({ failureAt = 0, approve = true, native = true, readFailure = false, truncated = false, resourceSize, mixed = false, skipBackup = false } = {}) {
  const calls = []
  const staged = new Map()
  const originalVideo = Buffer.alloc(900_000, 37)
  const originals = new Map([
    ['file:///photo', Buffer.from('photo-original')],
    ['file:///video', originalVideo],
    ['file:///poster', Buffer.from('poster-original')],
  ])
  const bridge = {
    backupExport: async () => ({ kind: 'file', sessionId: 'backup-video', metadata: { platform: 'IOS', deviceId: 'device', assetId: 'asset', takenAtMs: 1700000000000, latitude: 12.5, longitude: 30.5 }, file: { path: 'file:///video', name: 'ordinary.mov', mimeType: 'video/quicktime' } }),
    backupDigest: async () => ({ sha256: 'a'.repeat(64) }),
    pickMedia: async () => ({ items: [
      { kind: 'file', sessionId: 'ordinary', file: { path: 'file:///photo', name: 'ordinary.heic', mimeType: 'image/heic' } },
      { kind: 'live', sessionId: 'live-session',
        photo: { path: 'file:///photo', name: 'photo.heic', mimeType: 'image/heic' },
        video: { path: 'file:///video', name: 'paired.mov', mimeType: 'video/quicktime' },
        poster: { path: 'file:///poster', name: 'poster.jpg', mimeType: 'image/jpeg' } },
      { kind: 'file', sessionId: 'video-session', file: { path: 'file:///video', name: 'ordinary.mov', mimeType: 'video/quicktime' } },
    ], errors: [] }),
    pick: async () => ({ sessionId: '7dc68cf5-70f5-49c0-9eb8-5afcc2e572fe',
      photo: { path: 'file:///photo', name: 'photo.heic', mimeType: 'image/heic' },
      video: { path: 'file:///video', name: 'paired.mov', mimeType: 'video/quicktime' },
      poster: { path: 'file:///poster', name: 'poster.jpg', mimeType: 'image/jpeg' } }),
    cleanup: async input => { calls.push(['cleanup', input]) },
    save: async input => { calls.push(['save', input]) },
  }
  const Filesystem = {
    stat: async input => ({ size: resourceSize ?? originals.get(input.path).length }),
    readFile: async input => {
      calls.push(['read', input.path, input.offset, input.length])
      if (readFailure) throw new Error('Native file unavailable')
      const bytes = originals.get(input.path).subarray(input.offset, input.offset + input.length)
      return { data: (truncated ? bytes.subarray(1) : bytes).toString('base64') }
    },
    writeFile: async input => { staged.set(input.path, Buffer.from(input.data, 'base64')) },
    appendFile: async input => { staged.set(input.path, Buffer.concat([staged.get(input.path), Buffer.from(input.data, 'base64')])) },
  }
  let uploads = 0
  let failBackupChunk = false
  const nativeUploads = new Map()
  const api = {
    uploadFileDirect: async (space, parent, file) => {
      uploads++
      calls.push(['upload', space, parent, file.type, file.name])
      const expected = mixed ? originals.get(file.type === 'image/heic' ? 'file:///photo' : file.type === 'image/jpeg' ? 'file:///poster' : 'file:///video') : [...originals.values()][uploads - 1]
      assert.deepEqual(Buffer.from(await file.arrayBuffer()), expected)
      if (uploads === failureAt) throw new Error('network failure')
      return String(10 + uploads)
    },
    mobileDriveApi: {
      createUploadSession: async (input, _signal, requestId, conflict) => {
        uploads++
        calls.push(['upload', input.spaceId, input.parentId, input.mimeType, input.name])
        if (uploads === failureAt) throw new Error('network failure')
        const id = String(10 + uploads)
        if (conflict) calls.push(['backup-create', input.expectedSha256, conflict, requestId])
        if (skipBackup && conflict === 'SKIP') return { id, status: 'SKIPPED', chunkCount: 0, chunkSize: 1 }
        const session = { id, status: 'UPLOADING', uploadMode: 'PROXY', chunkSize: 262144, chunkCount: Math.ceil(input.size / 262144), received: [] }
        nativeUploads.set(id, { type: input.mimeType, chunks: [], session, requestId })
        return session
      },
      uploadDirect: async session => session,
      getUploadSession: async id => {
        const entry = nativeUploads.get(id)
        calls.push(['resume', id])
        return { ...entry.session, received: Object.keys(entry.chunks).map(Number) }
      },
      uploadChunk: async (id, index, blob) => {
        calls.push(['chunk', id, index])
        if (index === 1 && failBackupChunk) { failBackupChunk = false; throw new Error('backup connection lost') }
        nativeUploads.get(id).chunks[index] = Buffer.from(await blob.arrayBuffer())
      },
      completeUploadSession: async id => {
        const input = nativeUploads.get(id)
        assert.deepEqual(Buffer.concat(input.chunks), originals.get(input.type === 'image/heic' ? 'file:///photo' : 'file:///video'))
        return id
      },
      versions: async () => [{ id: '9007199254741009' }],
      saveMediaSource: async (input) => { calls.push(['metadata', input]) },
      pairLivePhoto: async (...args) => { calls.push(['pair', ...args]) },
      livePhotoPart: async (node, kind, version) => {
        calls.push(['download', node.id, kind, version])
        return kind === 'photo' ? new Blob(['photo-original'], { type: 'image/heic' }) : new Blob([originalVideo], { type: 'video/quicktime' })
      },
    },
  }
  const source = fs.readFileSync(path.resolve(__dirname, '../src/native/live-photo.ts'), 'utf8')
  const backup = { exports: {} }
  const backupSource = fs.readFileSync(path.resolve(__dirname, '../src/native/photo-backup.ts'), 'utf8')
  vm.runInNewContext(ts.transpileModule(backupSource, { compilerOptions: { target: ts.ScriptTarget.ES2022, module: ts.ModuleKind.CommonJS } }).outputText, {
    module: backup, exports: backup.exports,
  })
  const journal = { exports: {} }
  const store = new Map()
  const localStorage = {
    getItem: key => store.get(key) ?? null,
    setItem: (key, value) => store.set(key, value),
    removeItem: key => store.delete(key),
  }
  const journalSource = fs.readFileSync(path.resolve(__dirname, '../src/native/backup-journal.ts'), 'utf8')
  vm.runInNewContext(ts.transpileModule(journalSource, { compilerOptions: { target: ts.ScriptTarget.ES2022, module: ts.ModuleKind.CommonJS } }).outputText, {
    module: journal, exports: journal.exports, localStorage, crypto, TextEncoder,
  })
  const module = { exports: {} }
  vm.runInNewContext(ts.transpileModule(source, { compilerOptions: { target: ts.ScriptTarget.ES2022, module: ts.ModuleKind.CommonJS } }).outputText, {
    module, exports: module.exports,
    require: name => {
      if (name === '@capacitor/core') return { Capacitor: { isNativePlatform: () => native, getPlatform: () => 'ios', isPluginAvailable: () => native, convertFileSrc: value => value }, registerPlugin: () => bridge }
      if (name === '@capacitor/filesystem') return { Directory: { Cache: 'CACHE' }, Filesystem }
      if (name === '@/api/drive') return api
      if (name === './photo-backup') return backup.exports
      if (name === './backup-journal') return journal.exports
      throw new Error(`Unexpected dependency ${name}`)
    },
    fetch: async () => { throw new Error('WebView file serving unavailable') },
    File, Blob, Uint8Array, Error, Date, crypto, btoa, atob,
  })
  return { api: module.exports, calls, staged, originalVideo, journal: journal.exports,
    interruptBackup: () => { failBackupChunk = true },
    upload: () => module.exports.uploadNativeLivePhoto('10', '20', () => {}, async () => approve),
    uploadMixed: () => module.exports.uploadNativeMedia('10', '20', () => {}, async () => approve) }
}

test('native selection uploads untouched original tracks and a poster before pairing immutable versions', async () => {
  const f = fixture()
  assert.equal(await f.upload(), true)
  assert.deepEqual(f.calls.filter(call => call[0] === 'upload').map(call => call[3]), ['image/heic', 'video/quicktime', 'image/jpeg'])
  assert.deepEqual(f.calls.find(call => call[0] === 'pair'), ['pair', '10', '11', '9007199254741009', '12', '13'])
  assert.equal(f.calls.at(-1)[0], 'cleanup')
})

test('declining the network prompt releases native resources without uploading anything', async () => {
  const f = fixture({ approve: false })
  assert.equal(await f.upload(), false)
  assert.equal(f.calls.some(call => call[0] === 'upload'), false)
  assert.equal(f.calls.at(-1)[0], 'cleanup')
})

test('partial upload failure preserves recoverable originals and never publishes an incomplete pair', async () => {
  const f = fixture({ failureAt: 2 })
  await assert.rejects(f.upload(), /1 个原件保留/)
  assert.equal(f.calls.some(call => call[0] === 'pair'), false)
  assert.equal(f.calls.at(-1)[0], 'cleanup')
})

test('iOS save downloads the pinned original pair and stages large videos without base64 chunk corruption', async () => {
  const f = fixture()
  await f.api.saveNativeLivePhoto({ id: '11', currentVersionId: '9007199254741009' })
  assert.deepEqual(f.calls.filter(call => call[0] === 'download'), [
    ['download', '11', 'photo', '9007199254741009'], ['download', '11', 'video', '9007199254741009'],
  ])
  const saved = f.calls.find(call => call[0] === 'save')[1]
  assert.equal(saved.photoName, 'photo.heic')
  assert.deepEqual(f.staged.get(`cloudlane-live/${saved.sessionId}/paired.mov`), f.originalVideo)
  assert.equal(f.calls.at(-1)[0], 'cleanup')
})

test('web callers cannot invoke native Photos operations', async () => {
  const f = fixture({ native: false })
  await assert.rejects(f.upload(), /iOS App/)
  await assert.rejects(f.api.saveNativeLivePhoto({ id: '11' }), /iOS App/)
  assert.equal(f.calls.length, 0)
})

test('native file reads preserve a multi-chunk video even when WebView file serving is unavailable', async () => {
  const f = fixture()
  assert.equal(await f.upload(), true)
  assert.deepEqual(f.calls.filter(call => call[0] === 'read' && call[1] === 'file:///video'), [
    ['read', 'file:///video', 0, 786432], ['read', 'file:///video', 786432, 113568],
  ])
})

test('unreadable or truncated native originals release the session without uploading or pairing', async () => {
  for (const options of [{ readFailure: true }, { truncated: true }]) {
    const f = fixture(options)
    await assert.rejects(f.upload(), /Native file unavailable|临时文件不完整/)
    assert.equal(f.calls.some(call => ['upload', 'pair'].includes(call[0])), false)
    assert.equal(f.calls.at(-1)[0], 'cleanup')
  }
})

test('empty and oversized originals are rejected before loading their bytes into JS', async () => {
  for (const resourceSize of [0, 64 * 1024 * 1024 + 1]) {
    const f = fixture({ resourceSize })
    await assert.rejects(f.upload(), /64 MB/)
    assert.deepEqual(f.calls.map(call => call[0]), ['cleanup'])
  }
})

test('one native selection classifies ordinary photos, complete live pairs and videos', async () => {
  const f = fixture({ mixed: true })
  const result = await f.uploadMixed()
  assert.equal(result.uploaded, 3)
  assert.equal(result.errors.length, 0)
  assert.equal(f.calls.filter(call => call[0] === 'upload').length, 5)
  assert.equal(f.calls.filter(call => call[0] === 'pair').length, 1)
  for (const sessionId of ['ordinary', 'live-session', 'video-session'])
    assert.ok(f.calls.some(call => call[0] === 'cleanup' && call[1].sessionId === sessionId))
})

test('mixed selection continues after a failed item without publishing an incomplete live pair', async () => {
  const f = fixture({ mixed: true, failureAt: 3 })
  const result = await f.uploadMixed()
  assert.equal(result.uploaded, 2)
  assert.equal(result.errors.length, 1)
  assert.equal(f.calls.some(call => call[0] === 'pair'), false)
})

test('declining a mixed selection releases every session without any upload', async () => {
  const f = fixture({ mixed: true, approve: false })
  const result = await f.uploadMixed()
  assert.equal(result.cancelled, true)
  assert.equal(f.calls.some(call => call[0] === 'upload'), false)
  assert.equal(f.calls.filter(call => call[0] === 'cleanup').length, 3)
})

test('automatic backup resumes a persisted session without resending accepted chunks', async () => {
  const f = fixture()
  const asset = { id: 'native-video', key: 'video-fingerprint' }
  const scope = 'server/account/space/directory'
  const upload = () => f.api.uploadBackupAsset(asset, '10', '20', new AbortController().signal, scope, true)
  f.interruptBackup()
  await assert.rejects(upload(), /backup connection lost/)
  const first = f.journal.openBackupJournal(scope, asset.key).tracks.file
  assert.equal(first.uploadId, '11')
  assert.ok(first.requestId)
  assert.equal(first.fileId, undefined)
  await upload()
  const done = f.journal.openBackupJournal(scope, asset.key).tracks.file
  assert.equal(done.requestId, first.requestId)
  assert.equal(done.fileId, '11')
  assert.equal(f.calls.filter(call => call[0] === 'upload').length, 1)
  assert.deepEqual(f.calls.filter(call => call[0] === 'resume'), [['resume', '11']])
  assert.deepEqual(f.calls.filter(call => call[0] === 'chunk').map(call => call[2]), [0, 1, 1, 2, 3])
})

test('same-name backup skip is not reported as a successful upload or paired resource', async () => {
  const f = fixture({ skipBackup: true })
  const result = await f.api.uploadBackupAsset({ id: 'native-video', key: 'fp' }, '10', '20', new AbortController().signal, 'account', true, 'SKIP')
  assert.equal(result, 'skipped')
  assert.equal(f.calls.some(call => call[0] === 'chunk'), false)
  const created = f.calls.find(call => call[0] === 'backup-create')
  assert.equal(created[1], 'a'.repeat(64))
  assert.equal(created[2], 'SKIP')
  assert.equal(f.journal.openBackupJournal('account', 'fp').tracks.file.fileId, undefined)
})

test('automatic backup saves native source metadata against verified content, without optional location by default', async () => {
  const f = fixture({})
  await f.api.uploadBackupAsset({ id: 'native-video', key: 'fp-meta' }, '10', '20', new AbortController().signal, 'meta-account', true)
  const payload = f.calls.find(call => call[0] === 'metadata')[1]
  assert.equal(payload.sha256, 'a'.repeat(64))
  assert.equal(payload.takenAtMs, 1700000000000)
  assert.equal(payload.latitude, undefined)
  assert.equal(payload.nodeId, '11')
  const g = fixture({})
  await g.api.uploadBackupAsset({ id: 'native-video', key: 'fp-location' }, '10', '20', new AbortController().signal, 'meta-account', true, 'KEEP_BOTH', true)
  assert.equal(g.calls.find(call => call[0] === 'metadata')[1].latitude, 12.5)
})
