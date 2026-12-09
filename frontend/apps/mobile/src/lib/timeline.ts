export interface TimelineMediaItem {
  id: string
  spaceId: string
  spaceName: string
  parentId: string
  name: string
  size: number
  mimeType: string
  mediaType: 'IMAGE' | 'VIDEO'
  takenAt: string
  dateGroup: string
  captureTimeSource?: string
  captureLocalTime?: string | null
  timezoneOffset?: number | null
  uploadedAt?: string
  width?: number | null
  height?: number | null
  durationSeconds?: number | null
  currentVersionId?: string | null
  revision: number
  livePhoto?: boolean
}

export interface TimelineDateGroup {
  date: string
  label: string
  items: TimelineMediaItem[]
}

function localDay(value: Date) {
  return `${value.getFullYear()}-${String(value.getMonth()+1).padStart(2,'0')}-${String(value.getDate()).padStart(2,'0')}`
}

export function formatTimelineDateLabel(dateStr: string, nowDate?: Date): string {
  const ref = nowDate ?? new Date()
  const today = localDay(ref)
  const yesterdayDate = new Date(ref)
  yesterdayDate.setDate(ref.getDate() - 1)
  const yesterday = localDay(yesterdayDate)
  if (dateStr === today) return '今天'
  if (dateStr === yesterday) return '昨天'
  const parts = dateStr.split('-')
  if (parts.length === 3) {
    const [y, m, d] = parts
    if (y === String(ref.getFullYear())) {
      return `${Number(m)}月${Number(d)}日`
    }
    return `${y}年${Number(m)}月${Number(d)}日`
  }
  return dateStr
}

export function groupTimelineByDate(items: TimelineMediaItem[], nowDate?: Date): TimelineDateGroup[] {
  const map = new Map<string, TimelineMediaItem[]>()
  for (const item of items) {
    const date = new Date(item.takenAt)
    const local = (item.captureTimeSource === 'NATIVE' || item.captureTimeSource === 'UPLOAD') && Number.isFinite(date.getTime()) ? localDay(date) : ''
    const key = local || item.dateGroup || (item.takenAt ? item.takenAt.slice(0, 10) : '未知日期')
    const list = map.get(key)
    if (list) list.push(item)
    else map.set(key, [item])
  }
  return Array.from(map.entries())
    .sort(([a], [b]) => {
      if (a === b) return 0
      if (a === '未知日期') return 1
      if (b === '未知日期') return -1
      return b.localeCompare(a)
    })
    .map(([date, list]) => ({
      date,
      label: formatTimelineDateLabel(date, nowDate),
      items: list,
    }))
}
