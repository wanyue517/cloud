export type MediaDragAxis = 'horizontal' | 'dismiss' | 'ignore' | ''
export const MEDIA_PAGE_GAP = 12
export function mediaDragAxis(dx: number, dy: number, allowDismiss: boolean): MediaDragAxis {
  const dist = Math.hypot(dx, dy)
  if (dist < 5.5) return ''
  if (Math.abs(dx) > Math.abs(dy) * 1.05) return 'horizontal'
  if (Math.abs(dy) > Math.abs(dx) * 1.15) return allowDismiss && dy > 0 ? 'dismiss' : 'ignore'
  return dist > 20 ? (Math.abs(dx) >= Math.abs(dy) ? 'horizontal' : allowDismiss && dy > 0 ? 'dismiss' : 'ignore') : ''
}

// Native-style progressive resistance: near the edge it follows the finger,
// then gradually saturates instead of hitting a hard clamp or fixed multiplier.
export function rubberBand(distance: number, dimension: number) {
  const size = Math.max(1, dimension)
  const d = Math.abs(distance)
  return Math.sign(distance) * (0.55 * d * size) / (size + 0.55 * d)
}
export function pageDragOffset(dx: number, width: number, hasPrev: boolean, hasNext: boolean) {
  if ((dx > 0 && !hasPrev) || (dx < 0 && !hasNext)) return rubberBand(dx, width * 0.45)
  const limit = width + MEDIA_PAGE_GAP
  if (Math.abs(dx) <= limit) return dx
  return Math.sign(dx) * (limit + rubberBand(Math.abs(dx) - limit, width * 0.3))
}
export function dismissDragOffset(dy: number, height: number) {
  const d = Math.max(0, dy), limit = height * 0.55
  return d <= limit ? d : limit + rubberBand(d - limit, height * 0.6)
}
export function mediaPageTarget(dx: number, width: number, velocity: number, hasPrev: boolean, hasNext: boolean): -1 | 0 | 1 {
  const distance = Math.abs(dx)
  const projected = distance + (Math.sign(velocity) === Math.sign(dx) ? Math.min(Math.abs(velocity), 2.4) * 110 : 0)
  const enough = distance >= Math.min(96, width * 0.24) || (distance >= 20 && projected >= Math.min(92, width * 0.24) && Math.abs(velocity) >= 0.35)
  if (!enough) return 0
  return dx > 0 && hasPrev ? -1 : dx < 0 && hasNext ? 1 : 0
}
export function shouldDismissMedia(dy: number, height: number, velocity: number): boolean {
  return dy >= Math.min(155, height * 0.23) || (dy >= 48 && velocity >= 0.65)
}
export function mediaSettleDuration(distance: number, velocity: number, dimension: number, closing = false) {
  const ratio = Math.min(1, Math.abs(distance) / Math.max(1, dimension))
  return Math.round(Math.max(150, Math.min(closing ? 270 : 290, 175 + ratio * 115 - Math.min(Math.abs(velocity), 2.2) * 28)))
}
export function smoothMediaVelocity(previous: number, delta: number, dt: number) {
  const sample = Math.max(-3.5, Math.min(3.5, delta / Math.max(1, dt)))
  return previous * 0.35 + sample * 0.65
}
