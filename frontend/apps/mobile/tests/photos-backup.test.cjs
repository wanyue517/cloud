const test = require('node:test')
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')
const { pathToFileURL } = require('node:url')

const mobileRoot = path.resolve(__dirname, '..')

test('M040: photo backup incremental ledger skips backed-up items and enforces Wi-Fi / charging guards', async () => {
  const {
    buildMediaFingerprint,
    filterUnbackedMedia,
    shouldRunAutoBackup,
  } = await import(pathToFileURL(path.join(mobileRoot, 'src/native/photo-backup.ts')).href)

  const media = [
    { name: 'IMG_001.jpg', size: 1024, lastModified: 100 },
    { name: 'IMG_002.jpg', size: 2048, lastModified: 200 },
  ]
  const ledger = new Set([buildMediaFingerprint(media[0])])
  const unbacked = filterUnbackedMedia(media, ledger)
  assert.equal(unbacked.length, 1)
  assert.equal(unbacked[0].name, 'IMG_002.jpg')

  const baseCfg = {
    enabled: true,
    targetSpaceId: '10',
    targetParentId: '0',
    targetLabel: '个人空间 / 根目录',
    wifiOnly: true,
    chargingOnly: true,
    selectedAlbums: ['Camera'],
    lastRunAt: null,
  }
  assert.equal(shouldRunAutoBackup(baseCfg, { online: true, isWifi: false, isCharging: true }).allowed, false)
  assert.equal(shouldRunAutoBackup(baseCfg, { online: true, isWifi: true, isCharging: false }).allowed, false)
  assert.equal(shouldRunAutoBackup(baseCfg, { online: true, isWifi: true, isCharging: true }).allowed, true)
})

test('M040/M041: upload engine supports instantHit COMPLETED short-circuit without chunk uploads', async () => {
  const { executeChunkedUpload } = await import(
    pathToFileURL(path.join(mobileRoot, 'src/lib/upload-engine.ts')).href
  )

  let chunkCalls = 0
  let lastProgress = 0
  const fileId = await executeChunkedUpload(
    {
      getSession: async () => { throw new Error('not called') },
      createSession: async (payload) => {
        assert.equal(payload.expectedSha256, 'a'.repeat(64))
        return {
          id: 'u1',
          chunkSize: 1024,
          chunkCount: 1,
          received: [0],
          status: 'COMPLETED',
          fileId: 'node-instant-99',
          instantHit: true,
        }
      },
      uploadChunk: async () => { chunkCalls += 1 },
      completeSession: async () => { throw new Error('not called') },
    },
    {
      spaceId: '1',
      parentId: '0',
      file: { name: 'dup.jpg', size: 100, type: 'image/jpeg', lastModified: 1, slice: () => new Blob() },
      expectedSha256: 'a'.repeat(64),
      onProgress: (p) => { lastProgress = p },
    },
  )

  assert.equal(fileId, 'node-instant-99')
  assert.equal(chunkCalls, 0)
  assert.equal(lastProgress, 100)
})

test('M041: groupTimelineByDate groups items by YYYY-MM-DD and formats Today/Yesterday labels', async () => {
  const { groupTimelineByDate } = await import(
    pathToFileURL(path.join(mobileRoot, 'src/lib/timeline.ts')).href
  )

  const refNow = new Date('2026-11-28T10:00:00Z')
  const groups = groupTimelineByDate(
    [
      { id: '1', spaceId: '1', spaceName: 'S', parentId: '0', name: 'a.jpg', size: 1, mimeType: 'image/jpeg', mediaType: 'IMAGE', takenAt: '2026-11-28T09:00:00Z', dateGroup: '2026-11-28', revision: 1 },
      { id: '2', spaceId: '1', spaceName: 'S', parentId: '0', name: 'b.jpg', size: 1, mimeType: 'image/jpeg', mediaType: 'IMAGE', takenAt: '2026-11-28T08:00:00Z', dateGroup: '2026-11-28', revision: 1 },
      { id: '3', spaceId: '1', spaceName: 'S', parentId: '0', name: 'c.mp4', size: 2, mimeType: 'video/mp4', mediaType: 'VIDEO', takenAt: '2026-11-27T12:00:00Z', dateGroup: '2026-11-27', revision: 1 },
      { id: '4', spaceId: '1', spaceName: 'S', parentId: '0', name: 'd.jpg', size: 1, mimeType: 'image/jpeg', mediaType: 'IMAGE', takenAt: '2025-05-01T12:00:00Z', dateGroup: '2025-05-01', revision: 1 },
    ],
    refNow,
  )

  assert.equal(groups.length, 3)
  assert.equal(groups[0].label, '今天')
  assert.equal(groups[0].items.length, 2)
  assert.equal(groups[1].label, '昨天')
  assert.equal(groups[2].label, '2025年5月1日')

  const routerSource = fs.readFileSync(path.join(mobileRoot, 'src/router/index.ts'), 'utf8')
  assert.match(routerSource, /path:\s*'\/photos'/)
  assert.match(routerSource, /path:\s*'photo-backup'/)
})

test('backup ledger and config isolate accounts and destinations; only explicit completion records an asset', async () => {
  const api = await import(pathToFileURL(path.join(mobileRoot, 'src/native/photo-backup.ts')).href)
  const previous = globalThis.localStorage
  const store = new Map()
  globalThis.localStorage = { getItem: k => store.get(k) ?? null, setItem: (k,v) => store.set(k,v), removeItem: k => store.delete(k) }
  try {
    const one = api.backupLedgerScope('account-a', 'space-a', '0')
    const other = api.backupLedgerScope('account-a', 'space-a', '5')
    const differentUser = api.backupLedgerScope('account-b', 'space-a', '0')
    api.savePhotoBackupConfig({ enabled: true }, 'account-a')
    assert.equal(api.loadPhotoBackupConfig('account-b').enabled, false)
    assert.equal(api.loadBackedUpLedger(one).has('asset'), false)
    api.markBackedUpFingerprints(['asset'], one)
    assert.equal(api.loadBackedUpLedger(one).has('asset'), true)
    assert.equal(api.loadBackedUpLedger(other).has('asset'), false)
    assert.equal(api.loadBackedUpLedger(differentUser).has('asset'), false)
    api.clearBackedUpLedger(other)
    assert.equal(api.loadBackedUpLedger(one).has('asset'), true)
  } finally { if (previous === undefined) delete globalThis.localStorage; else globalThis.localStorage = previous }
})

test('backup journal persists one upload request identity per asset and resource', async () => {
  const api = await import(pathToFileURL(path.join(mobileRoot, 'src/native/backup-journal.ts')).href)
  const previous = globalThis.localStorage
  const store = new Map()
  globalThis.localStorage = { getItem: k => store.get(k) ?? null, setItem: (k,v) => store.set(k,v), removeItem: k => store.delete(k) }
  try {
    const journal = api.openBackupJournal('account-a', 'asset')
    const track = api.backupTrack(journal, 'photo')
    track.uploadId = '123'
    api.writeBackupJournal('account-a', 'asset', journal)
    const restored = api.openBackupJournal('account-a', 'asset')
    assert.equal(api.backupTrack(restored, 'photo').requestId, track.requestId)
    assert.equal(api.backupTrack(restored, 'photo').uploadId, '123')
    assert.notEqual(api.backupTrack(restored, 'video').requestId, track.requestId)
    assert.notEqual(api.openBackupJournal('account-b', 'asset').stem, journal.stem)
    api.removeBackupJournal('account-a', 'asset')
    assert.notEqual(api.openBackupJournal('account-a', 'asset').stem, journal.stem)
  } finally { if (previous === undefined) delete globalThis.localStorage; else globalThis.localStorage = previous }
})

test('backup options migrate safely, skip counts are separate and live identities are stable', async () => {
  const api = await import(pathToFileURL(path.join(mobileRoot, 'src/native/photo-backup.ts')).href)
  const journal = await import(pathToFileURL(path.join(mobileRoot, 'src/native/backup-journal.ts')).href)
  const scope = 'conflict-test'
  const previous = globalThis.localStorage
  const store = new Map()
  globalThis.localStorage = { getItem: k => store.get(k) ?? null, setItem: (k,v) => store.set(k,v), removeItem: k => store.delete(k) }
  try {
    assert.equal(api.loadPhotoBackupConfig(scope).notificationsEnabled, false)
    assert.equal(api.loadPhotoBackupConfig(scope).conflictPolicy, 'KEEP_BOTH')
    api.savePhotoBackupConfig({ notificationsEnabled: true, conflictPolicy: 'SKIP' }, scope)
    assert.equal(api.loadPhotoBackupConfig(scope).notificationsEnabled, true)
    assert.equal(api.loadPhotoBackupConfig(scope).conflictPolicy, 'SKIP')
    api.markBackedUpFingerprints([api.skippedBackupKey('asset')], scope)
    assert.equal(api.completedBackupCount(api.loadBackedUpLedger(scope)), 0)
    assert.equal(api.skippedBackupCount(api.loadBackedUpLedger(scope)), 1)
    api.markBackedUpFingerprints(['asset'], scope)
    assert.equal(api.completedBackupCount(api.loadBackedUpLedger(scope)), 1)
    assert.equal(api.skippedBackupCount(api.loadBackedUpLedger(scope)), 0)
    const identity = await journal.stableBackupIdentity(scope, 'asset', 'photo')
    assert.deepEqual(identity, await journal.stableBackupIdentity(scope, 'asset', 'photo'))
    assert.notEqual(identity.requestId, (await journal.stableBackupIdentity(scope, 'asset', 'video')).requestId)
    assert.notEqual(identity.requestId, (await journal.stableBackupIdentity('other', 'asset', 'photo')).requestId)
  } finally { if (previous === undefined) delete globalThis.localStorage; else globalThis.localStorage = previous }
})

test('backup ordering defaults to newest and retry scheduling distinguishes systemic failures', async () => {
  const api = await import(pathToFileURL(path.join(mobileRoot, 'src/native/photo-backup.ts')).href)
  const scheduler = await import(pathToFileURL(path.join(mobileRoot, 'src/native/backup-schedule.ts')).href)
  const old = globalThis.localStorage
  const store = new Map()
  globalThis.localStorage = { getItem: k => store.get(k) ?? null, setItem: (k,v) => store.set(k,v), removeItem: k => store.delete(k) }
  try {
    assert.equal(api.loadPhotoBackupConfig('order').order, 'NEWEST')
    api.savePhotoBackupConfig({ order: 'OLDEST' }, 'order')
    assert.equal(api.loadPhotoBackupConfig('order').order, 'OLDEST')
    assert.equal(api.loadPhotoBackupConfig('other').order, 'NEWEST')
    const failure = scheduler.failureRecord(undefined, 'bad asset', 1000)
    assert.equal(failure.due, 31000)
    assert.equal(scheduler.failureRecord(failure, 'bad asset', 31000).due, 91000)
    assert.deepEqual(scheduler.priorityBackupKeys(['pending', 'failed'], { failed: failure }, 2000), ['pending'])
    assert.deepEqual(scheduler.priorityBackupKeys(['pending'], { failed: failure }, 32000), ['pending','failed'])
    assert.equal(scheduler.globalBackupDelay({ httpStatus: 429 }), 120000)
    assert.equal(scheduler.globalBackupDelay({ httpStatus: 503 }), 30000)
    assert.equal(scheduler.globalBackupDelay(new Error('找不到照片或视频原件')), 0)
    scheduler.saveBackupFailures('order', { failed: failure })
    assert.deepEqual(scheduler.loadBackupFailures('order'), { failed: failure })
    assert.deepEqual(scheduler.loadBackupFailures('other'), {})
  } finally { if (old === undefined) delete globalThis.localStorage; else globalThis.localStorage = old }
})


test('cloud ledger bootstrap distinguishes missing, partial, corrupt and confirmed empty records', async () => {
  const api = await import(pathToFileURL(path.join(mobileRoot, 'src/native/photo-backup.ts')).href)
  const previous = globalThis.localStorage
  const map = new Map()
  globalThis.localStorage = {getItem: k => map.get(k) ?? null,setItem: (k,v) => map.set(k,v),removeItem: k => map.delete(k)}
  try {
    const scope = 'restore-test'
    assert.equal(api.backupLedgerReady(scope), false)
    api.markBackedUpFingerprints(['native-completion'],scope)
    assert.equal(api.backupLedgerReady(scope), false)
    api.commitBackupSnapshot(['cloud-record'],scope)
    assert.equal(api.backupLedgerReady(scope), true)
    assert.deepEqual([...api.loadBackedUpLedger(scope)],['native-completion','cloud-record'])
    api.clearBackedUpLedger(scope)
    assert.equal(api.backupLedgerReady(scope), false)
    map.set('cloudlane.mobile.photoBackupLedger.v2:' + scope,'{broken')
    assert.equal(api.backupLedgerReady(scope), false)
    map.set('cloudlane.mobile.photoBackupLedger.v2:' + scope,'["valid",42]')
    assert.equal(api.backupLedgerReady(scope), false)
    api.clearBackedUpLedger(scope)
    api.commitBackupSnapshot([],scope)
    assert.equal(api.backupLedgerReady(scope), true)
  } finally { if (previous === undefined) delete globalThis.localStorage; else globalThis.localStorage = previous }
})
test('snapshot match tolerates device changes but not content/asset type or incomplete live pairs', async () => {
  const api = await import(pathToFileURL(path.join(mobileRoot, 'src/native/photo-backup.ts')).href)
  const asset = {id:'local',key:'local::1',assetHash:'hash',modifiedAtMs:1000,mediaType:'IMAGE',livePhoto:false}
  const row = {assetId:'hash',platform:'IOS',modifiedAtMs:1001,mediaType:'IMAGE',livePhoto:false,sha256:'abc',size:20}
  assert.equal(api.matchesBackupIdentity(asset,row),true)
  assert.equal(api.matchesBackupIdentity(asset,{...row,modifiedAtMs:2000}),false)
  assert.equal(api.matchesBackupContent(asset,row,'abc',20),true)
  assert.equal(api.matchesBackupContent(asset,row,'different',20),false)
  const live = {...asset,livePhoto:true}
  const pair = {...row,livePhoto:true,livePhotoComplete:true,videoSha256:'def',videoSize:30}
  assert.equal(api.matchesBackupIdentity(live,{...pair,livePhotoComplete:false}),false)
  assert.equal(api.matchesBackupContent(live,pair,'abc',20,'def',30),true)
  assert.equal(api.matchesBackupContent(live,pair,'abc',20,'other',30),false)
})
