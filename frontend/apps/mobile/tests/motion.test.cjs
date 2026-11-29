const test = require('node:test')
const assert = require('node:assert/strict')
const { pathToFileURL } = require('node:url')
const path = require('node:path')
const url = pathToFileURL(path.resolve(__dirname, '../src/lib/motion.ts')).href

test('scroll easing starts and ends exactly, progresses monotonically and slows at both ends', async () => {
  const { easeInOutCubic: ease } = await import(url)
  assert.equal(ease(-1), 0)
  assert.equal(ease(2), 1)
  assert.equal(ease(.5), .5)
  for (let i = 0; i < 100; i++) assert.ok(ease((i + 1) / 100) >= ease(i / 100))
  assert.ok(ease(.1) - ease(0) < ease(.5) - ease(.4))
  assert.ok(ease(1) - ease(.9) < ease(.6) - ease(.5))
})

test('animated scroll clamps bounds, cancels on interruption and respects reduced motion', async () => {
  const originals = { window: globalThis.window, requestAnimationFrame: globalThis.requestAnimationFrame, cancelAnimationFrame: globalThis.cancelAnimationFrame }
  const frames = new Map(), listeners = new Map()
  let serial = 0, reduced = false
  globalThis.window = {
    matchMedia: () => ({ matches: reduced }),
    addEventListener: (name, fn) => listeners.set(name, fn),
    removeEventListener: (name, fn) => { if (listeners.get(name) === fn) listeners.delete(name) },
  }
  globalThis.requestAnimationFrame = fn => { frames.set(++serial, fn); return serial }
  globalThis.cancelAnimationFrame = id => frames.delete(id)
  const step = time => { const current = [...frames.values()]; frames.clear(); for (const fn of current) fn(time) }
  try {
    const { smoothScrollTo } = await import(url)
    const el = { scrollTop: 0, scrollLeft: 0, scrollHeight: 1000, clientHeight: 400, scrollWidth: 400, clientWidth: 400, isConnected: true, scrollTo({top,left}) { this.scrollTop = top; this.scrollLeft = left } }
    smoothScrollTo(el, 9000)
    step(0); step(100)
    assert.ok(el.scrollTop > 0 && el.scrollTop < 600)
    step(1000)
    assert.equal(el.scrollTop, 600)
    assert.equal(frames.size, 0)
    smoothScrollTo(el, 0)
    step(1000); step(1100)
    listeners.get('touchstart')()
    const stopped = el.scrollTop
    step(2000)
    assert.equal(el.scrollTop, stopped)
    assert.equal(listeners.size, 0)
    reduced = true
    smoothScrollTo(el, 50)
    assert.equal(el.scrollTop, 50)
    assert.equal(frames.size, 0)
  } finally {
    Object.assign(globalThis, originals)
  }
})
