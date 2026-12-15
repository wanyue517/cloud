const test = require('node:test')
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')
const { pathToFileURL } = require('node:url')

const mobileRoot = path.resolve(__dirname, '..')

test('M012: space filtering excludes PRIVATE spaces, sorts by sortOrder, and checks permissions', async () => {
  const sp = await import(pathToFileURL(path.join(mobileRoot, 'src/lib/spaces.ts')).href)

  const sample = [
    { id: '1', name: '私密保险箱', kind: 'PRIVATE', role: 'OWNER', sortOrder: 0 },
    { id: '2', name: '项目共享', kind: 'SHARED', role: 'EDITOR', sortOrder: 20 },
    { id: '3', name: '个人空间', kind: 'PERSONAL', role: 'OWNER', sortOrder: 10 },
    { id: '4', name: '团队库', kind: 'SHARED', role: 'MANAGER', sortOrder: 15 },
  ]

  const visible = sp.filterVisibleSpaces(sample)
  assert.deepEqual(
    visible.map(s => s.id),
    ['3', '4', '2'],
  )

  assert.equal(sp.resolveActiveSpace(visible, '2')?.id, '2')
  assert.equal(sp.resolveActiveSpace(visible, '999', '4')?.id, '4')
  assert.equal(sp.resolveActiveSpace(visible)?.id, '3')

  assert.equal(sp.canEditSpace(sample[2]), true)
  assert.equal(sp.canEditSpace(sample[3]), true)
  assert.equal(sp.canEditSpace(sample[1]), false)
  assert.equal(sp.canDeleteSpace(sample[2]), true)
  assert.equal(sp.canDeleteSpace(sample[3]), false)
})

test('M011/M012: router wires /home and /files routes to real views', () => {
  const routerSource = fs.readFileSync(path.join(mobileRoot, 'src/router/index.ts'), 'utf8')
  assert.match(routerSource, /@\/views\/home\/index\.vue/)
  assert.match(routerSource, /@\/views\/files\/index\.vue/)
})

test('home favorites use the actual favorites filter, all visible spaces and the real total', async () => {
  const { loadFavoriteSummary } = await import(pathToFileURL(path.join(mobileRoot, 'src/lib/favorites.ts')).href)
  const calls = []
  const spaces = Array.from({ length: 9 }, (_, i) => ({ id: String(i + 1), kind: i === 7 ? 'PRIVATE' : 'PERSONAL' }))
  const result = await loadFavoriteSummary(spaces, async (id, page, size, sort) => {
    calls.push([id, page, size, sort])
    return { items: [{ id, updatedAt: `2026-11-0${id}T10:00:00Z` }], total: 3 }
  }, 4)
  assert.equal(calls.length, 8)
  assert.equal(calls.some(call => call[0] === '8'), false)
  assert.equal(calls.some(call => call[0] === '9'), true)
  assert.ok(calls.every(call => call[1] === 1 && call[2] === 4 && call[3] === 'updated'))
  assert.deepEqual(result.items.map(item => item.id), ['9','7','6','5'])
  assert.equal(result.total, 24)
  await assert.rejects(loadFavoriteSummary(spaces, async () => { throw new Error('request failed') }), /request failed/)
  const api = fs.readFileSync(path.join(mobileRoot,'src/api/drive.ts'),'utf8')
  assert.match(api, /favoriteNodes:[\s\S]*?\{ favorites: true, page, pageSize, sort \}/)
  const home = fs.readFileSync(path.join(mobileRoot,'src/views/home/index.vue'),'utf8')
  const favorites = fs.readFileSync(path.join(mobileRoot,'src/views/favorites/index.vue'),'utf8')
  assert.doesNotMatch(home, /mobileDriveApi\.allFavorites/)
  assert.match(favorites, /mobileDriveApi\.allFavorites\(/)
  assert.match(favorites, /await mobileDriveApi.setFavorite\(node.spaceId, node.id, false\)/)
})
