/** Shared ease-in-out curve for deliberate navigation; direct touch scrolling stays native. */
export function easeInOutCubic(progress: number): number {
  const t = Math.max(0, Math.min(1, progress))
  return t < 0.5 ? 4 * t * t * t : 1 - Math.pow(-2 * t + 2, 3) / 2
}

const activeScrolls = new WeakMap<HTMLElement, () => void>()
export function smoothScrollTo(element: HTMLElement, top: number, left = element.scrollLeft) {
  activeScrolls.get(element)?.()
  const startTop = element.scrollTop
  const startLeft = element.scrollLeft
  const endTop = Math.max(0, Math.min(top, element.scrollHeight - element.clientHeight))
  const endLeft = Math.max(0, Math.min(left, element.scrollWidth - element.clientWidth))
  const distance = Math.hypot(endTop - startTop, endLeft - startLeft)
  const apply = (y: number, x: number) => element.scrollTo({ top: y, left: x, behavior: 'instant' })
  if (distance < 1 || window.matchMedia('(prefers-reduced-motion: reduce)').matches) {
    apply(endTop, endLeft)
    return () => {}
  }
  const duration = Math.min(520, Math.max(280, 240 + Math.sqrt(distance) * 7))
  let frame = 0
  let start: number | undefined
  const cancel = () => {
    cancelAnimationFrame(frame)
    for (const event of ['wheel', 'touchstart', 'pointerdown', 'keydown'])
      window.removeEventListener(event, cancel, true)
    if (activeScrolls.get(element) === cancel) activeScrolls.delete(element)
  }
  activeScrolls.set(element, cancel)
  for (const event of ['wheel', 'touchstart', 'pointerdown', 'keydown'])
    window.addEventListener(event, cancel, { passive: true, capture: true })
  const tick = (now: number) => {
    start ??= now
    if (!element.isConnected) {
      cancel()
      return
    }
    const progress = Math.min(1, (now - start) / duration)
    const eased = easeInOutCubic(progress)
    apply(startTop + (endTop - startTop) * eased, startLeft + (endLeft - startLeft) * eased)
    if (progress < 1) frame = requestAnimationFrame(tick)
    else cancel()
  }
  frame = requestAnimationFrame(tick)
  return cancel
}

export function smoothScrollIntoView(element: HTMLElement) {
  let parent = element.parentElement
  while (parent && parent !== document.documentElement) {
    if (/(auto|scroll)/.test(getComputedStyle(parent).overflowY) && parent.scrollHeight > parent.clientHeight)
      break
    parent = parent.parentElement
  }
  const container = parent ?? (document.scrollingElement as HTMLElement | null)
  if (!container) return
  const inset = parseFloat(getComputedStyle(container).scrollPaddingTop) || 0
  const top =
    element.getBoundingClientRect().top -
    (container === document.scrollingElement ? 0 : container.getBoundingClientRect().top)
  return smoothScrollTo(container, container.scrollTop + top - inset)
}
