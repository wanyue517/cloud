const test = require('node:test')
const assert = require('node:assert/strict')
const { pathToFileURL } = require('node:url')
const path = require('node:path')
const load = () => import(pathToFileURL(path.resolve(__dirname, '../src/direct-upload.ts')).href)
const session = { id: '1', uploadMode: 'DIRECT', status: 'UPLOADING', chunkSize: 5, chunkCount: 4 }
const file = new Blob(['abcdefghijklmnopqrst'])

test('native sources read only missing byte ranges without materializing the whole file', async () => {
  const { executeDirectUpload } = await load()
  const ranges = [], sent = []
  await executeDirectUpload({
    info: async () => ({ received: [0, 1], concurrency: 1, fallbackAllowed: false }),
    presign: async (_, index) => ({ uploadUrl: String(index) }),
    fallback: async () => assert.fail(),
  }, session, { size: 20, slice: () => assert.fail('must use native range reader') }, undefined, undefined,
  async (url, blob) => { sent.push([url, await blob.text()]) },
  async (start, end) => { ranges.push([start, end]); return file.slice(start, end) })
  assert.deepEqual(ranges, [[10, 15], [15, 20]])
  assert.deepEqual(sent, [['2', 'klmno'], ['3', 'pqrst']])
})

test('direct multipart upload resumes remote parts and respects concurrency', async () => {
  const { executeDirectUpload } = await load()
  let running = 0, peak = 0
  const sent = []
  const api = {
    info: async () => ({ received: [0], concurrency: 2, fallbackAllowed: false }),
    presign: async (_, index) => ({ uploadUrl: String(index) }),
    fallback: async () => assert.fail('must not fallback'),
  }
  const result = await executeDirectUpload(api, session, file, undefined, undefined, async (url, blob, progress) => {
    peak = Math.max(peak, ++running)
    sent.push([url, await blob.text()])
    await new Promise(resolve => setTimeout(resolve, 5))
    progress(blob.size)
    running--
  })
  assert.equal(peak, 2)
  assert.deepEqual(sent.sort(), [['1', 'fghij'], ['2', 'klmno'], ['3', 'pqrst']])
  assert.deepEqual(result.received.sort(), [0, 1, 2, 3])
})

test('failed part retries refresh the signed URL', async () => {
  const { executeDirectUpload } = await load()
  let signed = 0
  let attempts = 0
  await executeDirectUpload({
    info: async () => ({ received: [0, 1, 2], concurrency: 1, fallbackAllowed: false }),
    presign: async () => ({ uploadUrl: String(++signed) }),
    fallback: async () => assert.fail(),
  }, session, file, undefined, undefined, async url => {
    if (++attempts === 1) throw new Error('expired')
    assert.equal(url, '2')
  })
  assert.equal(signed, 2)
})

test('fallback waits for workers to stop and requires administrator opt-in', async () => {
  const { executeDirectUpload } = await load()
  let fallback = 0
  const messages = []
  const api = {
    info: async () => ({ received: [], concurrency: 2, fallbackAllowed: true }),
    presign: async () => { throw new Error('storage inaccessible') },
    fallback: async () => { fallback++; return { ...session, uploadMode: 'PROXY', received: [] } },
  }
  const result = await executeDirectUpload(api, session, file, (progress, message) => messages.push({ progress, message }))
  assert.equal(result.uploadMode, 'PROXY')
  assert.equal(fallback, 1)
  assert.deepEqual(messages.at(-1), { progress: 0, message: '上传通道异常，正在自动切换线路重试…' })
  api.info = async () => ({ received: [], concurrency: 1, fallbackAllowed: false })
  await assert.rejects(executeDirectUpload(api, session, file))
  assert.equal(fallback, 1)
})

test('paused or cancelled uploads do not fallback, queued uploads do not send again', async () => {
  const { executeDirectUpload } = await load()
  const controller = new AbortController()
  const api = {
    info: async () => { controller.abort(); throw new Error('aborted') },
    presign: async () => assert.fail(), fallback: async () => assert.fail(),
  }
  await assert.rejects(executeDirectUpload(api, session, file, undefined, controller.signal))
  assert.equal((await executeDirectUpload(api, { ...session, status: 'QUEUED' }, file)).status, 'QUEUED')
})

test('initialization failure asks the server whether fallback is permitted', async () => {
  const { executeDirectUpload } = await load()
  let calls = 0
  const api = {
    info: async () => { throw new Error('init timeout') },
    presign: async () => assert.fail(),
    fallback: async () => { calls++; return { ...session, uploadMode: 'PROXY' } },
  }
  assert.equal((await executeDirectUpload(api, session, file)).uploadMode, 'PROXY')
  assert.equal(calls, 1)
  api.fallback = async () => { throw new Error('disabled') }
  await assert.rejects(executeDirectUpload(api, session, file), /init timeout/)
})
test('native range sender bypasses WebView blob reads', async () => {
  const { executeDirectUpload } = await load()
  const ranges = []
  await executeDirectUpload({
    info: async () => ({ received: [0, 1, 2], concurrency: 4, fallbackAllowed: false }),
    presign: async () => ({ uploadUrl: 'signed' }),
    fallback: async () => assert.fail(),
  }, session, { size: 20, slice: () => assert.fail() }, undefined, undefined, undefined, undefined,
  async (url, index, start, end) => ranges.push([url, index, start, end]))
  assert.deepEqual(ranges, [['signed', 3, 15, 20]])
})
