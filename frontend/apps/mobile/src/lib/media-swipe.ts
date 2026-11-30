export type MediaDragAxis = 'horizontal' | 'dismiss' | 'ignore' | ''
export const MEDIA_PAGE_GAP = 12

export function mediaDragAxis(dx: number, dy: number, allowDismiss: boolean): MediaDragAxis {
  if (Math.hypot(dx, dy) < 10) return ''
  if (Math.abs(dx) > Math.abs(dy) * 1.2) return 'horizontal'
  if (Math.abs(dy) > Math.abs(dx) * 1.2) return allowDismiss && dy > 0 ? 'dismiss' : 'ignore'
  return Math.hypot(dx, dy) > 24 ? 'ignore' : ''
}

export function pageDragOffset(dx: number, width: number, hasPrev: boolean, hasNext: boolean) {
  if ((dx > 0 && !hasPrev) || (dx < 0 && !hasNext)) return dx * 0.22
  return Math.max(-width - MEDIA_PAGE_GAP, Math.min(width + MEDIA_PAGE_GAP, dx))
}

export function mediaPageTarget(dx: number, width: number, velocity: number, hasPrev: boolean, hasNext: boolean): -1 | 0 | 1 {
  const distance = Math.abs(dx)
  const enough = distance >= Math.min(120, width * 0.28) || (distance >= 28 && Math.abs(velocity) >= 0.5 && Math.sign(velocity) === Math.sign(dx))
  if (!enough) return 0
  return dx > 0 && hasPrev ? -1 : dx < 0 && hasNext ? 1 : 0
}

export function shouldDismissMedia(dy: number, height: number, velocity: number): boolean {
  return dy >= Math.min(160, height * 0.24) || (dy >= 55 && velocity >= 0.65)
}
