// Session-only UI state. No DOM or API response is cached.
export function createPageScrollMemory(limit = 80) {
  const positions = new Map<string, number>()
  const depths = new Map<string, number>()
  const views = new Map<string, Record<string, string | boolean>>()
  function put<T>(map: Map<string, T>, key: string, value: T) {
    map.delete(key); map.set(key, value)
    while (map.size > limit) {
      const first = map.keys().next().value
      if (first === undefined) break
      map.delete(first)
    }
  }
  return {
    get: (key: string) => positions.get(key) ?? 0,
    save: (key: string, value: number) => put(positions, key, Math.max(0, value)),
    depth: (key: string) => depths.get(key) ?? 1,
    saveDepth: (key: string, value: number) => put(depths, key, Math.max(1, Math.min(10, Math.floor(value)))),
    view: (key: string) => views.get(key),
    saveView: (key: string, value: Record<string, string | boolean>) => put(views, key, { ...value }),
    clear() { positions.clear(); depths.clear(); views.clear() },
  }
}
export const pageScrollMemory = createPageScrollMemory()
let pending: { key: string; top: number; cancel: () => void } | undefined

// Query-only preview navigation must not reset the underlying list.
export function pageScrollKey(path: string): string | undefined {
  if (!path || path.startsWith('/auth') || path === '/private' || path.startsWith('/s/') || path === '/qr-confirm' || path === '/tools/doc-scan') return undefined
  return path
}
function activeScroller() {
  const pages = Array.from(document.querySelectorAll<HTMLElement>('.mobile-app .ios-page'))
  const page = pages.find(el => el.isConnected && el.getClientRects().length > 0)
  if (!page) return
  return page.querySelector<HTMLElement>('[data-page-scroll]') ?? page
}
export function capturePageScroll(path: string) {
  const key = pageScrollKey(path), el = activeScroller()
  if (key && el && pending?.key !== key) pageScrollMemory.save(key, el.scrollTop)
  pending?.cancel()
}
export function restorePageScroll(path: string) {
  pending?.cancel()
  const key = pageScrollKey(path)
  const top = key ? pageScrollMemory.get(key) : 0
  if (top <= 0) {
    const el = activeScroller()
    if (el && el.scrollTop !== 0) el.scrollTop = 0
    return
  }
  let frame = 0, timer: ReturnType<typeof setTimeout> | undefined, cancelled = false
  let lastEl: HTMLElement | undefined
  let lastMax = -1
  let stableSince = 0
  const deadline = performance.now() + 2500
  function cancel() {
    cancelled = true
    cancelAnimationFrame(frame)
    clearTimeout(timer)
    window.removeEventListener('touchstart', cancel, true)
    window.removeEventListener('wheel', cancel, true)
    window.removeEventListener('pointerdown', cancel, true)
    window.removeEventListener('keydown', cancel, true)
    if (pending?.cancel === cancel) pending = undefined
  }
  pending = { key: key ?? '', top, cancel }
  for (const event of ['touchstart', 'wheel', 'pointerdown', 'keydown']) window.addEventListener(event, cancel, { capture: true, passive: true })
  function restore() {
    if (cancelled) return
    const el = activeScroller()
    const now = performance.now()
    if (el) {
      if (lastEl !== el) { lastEl = el; lastMax = -1; stableSince = 0 }
      const maxTop = Math.max(0, el.scrollHeight - el.clientHeight)
      const target = Math.min(top, maxTop)
      if (Math.abs(el.scrollTop - target) > 1) { el.scrollTop = target; stableSince = 0 }
      // Stop once we reached `top` OR the scrollable height stopped growing (e.g. list shrank).
      if (Math.abs(el.scrollTop - target) <= 1 && maxTop === lastMax) {
        if (!stableSince) stableSince = now
        if (now - stableSince > 450) { cancel(); return }
      } else {
        lastMax = maxTop
        stableSince = 0
      }
    }
    if (now >= deadline) { cancel(); return }
    timer = setTimeout(() => { frame = requestAnimationFrame(restore) }, 90)
  }
  restore()
}
export function resetCurrentPageScroll(path: string) {
  pending?.cancel()
  const key = pageScrollKey(path)
  if (key) pageScrollMemory.save(key, 0)
  const el = activeScroller()
  if (el) el.scrollTop = 0
}
export function clearPageScroll() { pending?.cancel(); pageScrollMemory.clear() }
