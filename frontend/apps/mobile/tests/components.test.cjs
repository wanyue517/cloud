const test = require('node:test')
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')
const { pathToFileURL } = require('node:url')

const mobileRoot = path.resolve(__dirname, '..')

test('mobile uses the pinned Konsta iOS foundation and safe area bridge', () => {
  const pkg = JSON.parse(fs.readFileSync(path.join(mobileRoot, 'package.json'), 'utf8'))
  assert.equal(pkg.dependencies.konsta, '5.6.0')
  assert.equal(pkg.dependencies.vant, undefined)
  const css = fs.readFileSync(path.join(mobileRoot, 'src/styles/index.css'), 'utf8')
  assert.match(css, /konsta\/vue\/theme\.css/)
  assert.match(css, /max\(var\(--safe-area-inset-top, 0px\), env\(safe-area-inset-top/)
  const app = fs.readFileSync(path.join(mobileRoot, 'src/App.vue'), 'utf8')
  assert.match(app, /<k-app\s+theme="ios"/)
  assert.match(app, /FeedbackHost/)
})

test('M004: all required mobile foundation components exist and are exported', () => {
  const componentsDir = path.join(mobileRoot, 'src/components/common')
  const required = [
    'MobileShell.vue',
    'BottomSheet.vue',
    'ActionSheet.vue',
    'PullRefresh.vue',
    'InfiniteList.vue',
    'FloatingActionButton.vue',
    'UndoToast.vue',
    'EmptyState.vue',
    'ErrorState.vue',
    'SkeletonList.vue',
    'index.ts',
  ]
  for (const file of required) {
    assert.ok(fs.existsSync(path.join(componentsDir, file)), `Missing component: ${file}`)
  }
  const barrel = fs.readFileSync(path.join(componentsDir, 'index.ts'), 'utf8')
  assert.match(barrel, /MobileShell/)
  assert.match(barrel, /BottomSheet/)
  assert.match(barrel, /ActionSheet/)
  assert.match(barrel, /UndoToast/)
})

test('M004: mobile-ui store manages badges and 10-second undo toast lifecycle', async () => {
  const store = await import(pathToFileURL(path.join(mobileRoot, 'src/stores/mobile-ui.ts')).href)

  store.setUnreadMessageCount(5)
  store.setActiveUploadCount(2)
  assert.equal(store.mobileUi.unreadMessageCount, 5)
  assert.equal(store.mobileUi.activeUploadCount, 2)

  store.setUnreadMessageCount(-3)
  assert.equal(store.mobileUi.unreadMessageCount, 0)

  let undoneToken = ''
  store.showUndoToast({
    tokenId: 'undo-42',
    summary: '已删除 1 项',
    durationMs: 5000,
    onUndo: async tokenId => {
      undoneToken = tokenId
    },
  })
  assert.equal(store.mobileUi.undo.visible, true)
  assert.equal(store.mobileUi.undo.tokenId, 'undo-42')

  const ok = await store.triggerUndoToast()
  assert.equal(ok, true)
  assert.equal(undoneToken, 'undo-42')
  assert.equal(store.mobileUi.undo.visible, false)
})

test('sheet stack follows opening order and removes only the intended layer', async () => {
  const { sheetStack, registerSheet, unregisterSheet } = await import(pathToFileURL(path.join(mobileRoot, 'src/lib/overlay.ts')).href)
  const a = Symbol('a'), b = Symbol('b')
  try {
    registerSheet(a); registerSheet(b)
    assert.deepEqual([...sheetStack], [a,b])
    registerSheet(a)
    assert.deepEqual([...sheetStack], [b,a])
    unregisterSheet(b)
    assert.deepEqual([...sheetStack], [a])
  } finally { unregisterSheet(a); unregisterSheet(b) }
})
test('bottom sheets have one transform transition and stable async list heights', () => {
  const sheet = fs.readFileSync(path.join(mobileRoot, 'src/components/common/BottomSheet.vue'), 'utf8')
  const css = fs.readFileSync(path.join(mobileRoot, 'src/styles/index.css'), 'utf8')
  assert.doesNotMatch(sheet, /<k-sheet|animatedOpen/)
  assert.match(sheet, /@after-enter="afterEnter"/)
  assert.match(sheet, /@after-leave="afterLeave"/)
  assert.match(css, /transform: translate3d\(0, 100%, 0\)/)
  for (const p of ['drive/FolderPickerSheet.vue', 'drive/VersionsSheet.vue', 'share/SpaceMembersSheet.vue', 'drive/NodeDetailSheet.vue']) {
    const source = fs.readFileSync(path.join(mobileRoot, 'src/components', p), 'utf8')
    assert.match(source, /\bheight="\d+dvh"/)
  }
})
