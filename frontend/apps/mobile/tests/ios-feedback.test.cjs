const test = require('node:test')
const assert = require('node:assert/strict')
const path = require('node:path')
const { pathToFileURL } = require('node:url')
const moduleUrl = name => pathToFileURL(path.resolve(__dirname, `../src/${name}.ts`)).href

test('iOS confirmation preserves cancel rejection, serial dialogs and async validation', async () => {
  const ui = await import(moduleUrl('lib/feedback'))
  let allowed = false
  const first = ui.showConfirmDialog({ message: 'Delete?', beforeClose: async () => allowed })
  const cancelled = ui.showConfirmDialog({ message: 'Second?' }).then(() => false, () => true)
  await ui.settleDialog(true)
  assert.equal(ui.feedback.dialogs.length, 2)
  allowed = true
  await ui.settleDialog(true)
  await first
  assert.equal(ui.feedback.dialogs[0].options.message, 'Second?')
  await ui.settleDialog(false)
  assert.equal(await cancelled, true)
  assert.equal(ui.feedback.dialogs.length, 0)
  assert.equal(ui.feedback.settling, false)
})

test('iOS feedback cleanup dismisses toasts and pending dialogs', async () => {
  const ui = await import(moduleUrl('lib/feedback'))
  ui.showToast({ message: 'Working', duration: 0 })
  const dismissed = ui.showDialog({ message: 'Result' }).then(() => false, () => true)
  ui.clearFeedback()
  assert.equal(ui.feedback.toastVisible, false)
  assert.equal(await dismissed, true)
})

test('navigation indicator is delayed and clears on fast, failed and superseded routes', async () => {
  const nav = await import(moduleUrl('router/navigation'))
  nav.beginNavigation('/files', '')
  nav.finishNavigation()
  await new Promise(resolve => setTimeout(resolve, 180))
  assert.equal(nav.navigation.visible, false)
  nav.beginNavigation('/photos', 'ios-forward')
  await new Promise(resolve => setTimeout(resolve, 180))
  assert.equal(nav.navigation.visible, true)
  nav.failNavigation()
  assert.equal(nav.navigation.visible, false)
  assert.equal(nav.navigation.error, true)
  nav.beginNavigation('/me', '')
  assert.equal(nav.navigation.error, false)
  assert.equal(nav.navigation.target, '/me')
  nav.finishNavigation()
})
