const test = require('node:test')
const assert = require('node:assert/strict')
const path = require('node:path')
const { pathToFileURL } = require('node:url')
const sessionUrl = pathToFileURL(path.resolve(__dirname, '../../../packages/session/private-session.ts')).href

test('private sessions expire proactively and announce locking', async () => {
  const session = await import(sessionUrl)
  const events = []
  const stop = session.onPrivateSessionChange(event => events.push(event.reason))
  try {
    session.setPrivateSpaceToken('99', 'expires', { expiresAt: new Date(Date.now() + 15).toISOString(), idleMinutes: 15 })
    await new Promise(resolve => setTimeout(resolve, 40))
    assert.equal(session.hasPrivateSpaceToken('99'), false)
    assert.ok(events.includes('expired'))
  } finally { stop(); session.clearPrivateSpaceToken() }
})

test('only protected access renews idle time; stale failures preserve a newer unlock', async () => {
  const session = await import(sessionUrl)
  const events = []
  const stop = session.onPrivateSessionChange(event => events.push(event.reason))
  try {
    const now = Date.now()
    session.setVaultToken('vault', { expiresAt: new Date(now + 60_000).toISOString(), idleMinutes: 1 })
    session.touchPrivateToken('vault', undefined, false, now + 1000)
    assert.equal(events.filter(reason => reason === 'touch').length, 0)
    session.trackPrivateSpace('99')
    session.touchPrivateToken('vault', '99', false, now + 1000)
    assert.equal(events.filter(reason => reason === 'touch').length, 1)
    session.setPrivateSpaceToken('99', 'old')
    session.setPrivateSpaceToken('99', 'new')
    session.invalidatePrivateToken('old')
    session.invalidatePrivateToken('vault')
    assert.equal(session.getPrivateSpaceToken('99'), 'new')
  } finally { stop(); session.clearPrivateSpaceToken() }
})

test('upload session endpoints use the current space credential without leaking it to storage hosts', async () => {
  const session = await import(sessionUrl)
  const { request, setApiBaseUrl } = await import(pathToFileURL(path.resolve(__dirname, '../../../packages/session/request.ts')).href)
  const previous = globalThis.window
  globalThis.window = { location: { origin: 'https://app.example.test' } }
  setApiBaseUrl('/api')
  const received = []
  const adapter = async config => {
    received.push(config.headers.get('X-Private-Token'))
    return { config, status: 200, statusText: 'OK', headers: {}, data: { code: 0, msg: 'ok', data: null } }
  }
  try {
    session.setPrivateSpaceToken('99', 'before-unlock')
    await request.get('/v1/uploads/u', undefined, { privateSpaceId: '99', adapter })
    session.setPrivateSpaceToken('99', 'after-unlock')
    for (const url of ['/v1/uploads', '/v1/uploads/u/chunks/0', '/v1/uploads/u/direct', '/v1/uploads/u/direct/parts/0', '/v1/uploads/u/finalize']) {
      await request.post(url, undefined, { privateSpaceId: '99', adapter })
    }
    await request.get('https://storage.example.test/presigned', undefined, { privateSpaceId: '99', adapter })
    assert.deepEqual(received, ['before-unlock', ...Array(5).fill('after-unlock'), undefined])
  } finally {
    session.clearPrivateSpaceToken()
    if (previous === undefined) delete globalThis.window
    else globalThis.window = previous
  }
})
