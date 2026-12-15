export function formatBytes(bytes: number | null | undefined): string {
  const value = typeof bytes === 'number' && Number.isFinite(bytes) && bytes > 0 ? bytes : 0
  if (value === 0) return '0 B'
  const units = ['B', 'KB', 'MB', 'GB', 'TB']
  const index = Math.min(units.length - 1, Math.floor(Math.log(value) / Math.log(1024)))
  const scaled = value / 1024 ** index
  return `${scaled.toFixed(index === 0 ? 0 : scaled >= 100 ? 0 : 1)} ${units[index]}`
}

export function formatDateTime(input: string | Date | null | undefined): string {
  if (!input) return '-'
  const date = input instanceof Date ? input : new Date(input)
  if (Number.isNaN(date.getTime())) return String(input)
  const pad = (n: number) => String(n).padStart(2, '0')
  return `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())} ${pad(date.getHours())}:${pad(date.getMinutes())}`
}

export function formatRelativeTime(input: string | Date | null | undefined, now: Date = new Date()): string {
  if (!input) return '-'
  const date = input instanceof Date ? input : new Date(input)
  if (Number.isNaN(date.getTime())) return String(input)
  const diffSec = Math.floor((now.getTime() - date.getTime()) / 1000)
  if (diffSec < 60) return '刚刚'
  if (diffSec < 3600) return `${Math.floor(diffSec / 60)} 分钟前`
  if (diffSec < 86400) return `${Math.floor(diffSec / 3600)} 小时前`
  if (diffSec < 86400 * 7) return `${Math.floor(diffSec / 86400)} 天前`
  return formatDateTime(date)
}

export function formatDuration(seconds: number | null | undefined): string {
  const safe = typeof seconds === 'number' && Number.isFinite(seconds) && seconds > 0 ? Math.floor(seconds) : 0
  const hrs = Math.floor(safe / 3600)
  const mins = Math.floor((safe % 3600) / 60)
  const secs = safe % 60
  const pad = (n: number) => String(n).padStart(2, '0')
  return hrs > 0 ? `${hrs}:${pad(mins)}:${pad(secs)}` : `${pad(mins)}:${pad(secs)}`
}

export function formatTransferSpeed(bytesPerSecond: number | null | undefined): string {
  const value = typeof bytesPerSecond === 'number' && Number.isFinite(bytesPerSecond) && bytesPerSecond > 0 ? bytesPerSecond : 0
  if (value <= 0) return ''
  const units = ['B/s', 'KB/s', 'MB/s', 'GB/s']
  const index = Math.min(units.length - 1, Math.floor(Math.log(value) / Math.log(1024)))
  const scaled = value / 1024 ** index
  const digits = index === 0 ? 0 : scaled >= 100 ? 0 : 1
  return `${Number(scaled.toFixed(digits))}${units[index]}`
}

export function formatTransferEta(seconds: number | null | undefined): string {
  if (typeof seconds !== 'number' || !Number.isFinite(seconds) || seconds <= 0) return ''
  const safe = Math.max(1, Math.ceil(seconds))
  if (safe < 60) return `${safe}s`
  const hrs = Math.floor(safe / 3600)
  const mins = Math.floor((safe % 3600) / 60)
  const secs = safe % 60
  if (hrs > 0) return `${hrs}h/${mins}m`
  return `${mins}m/${secs}s`
}

export interface TransferSpeedSample {
  speedBps: number
  etaSeconds: number | null
}

/**
 * 滑动窗口传输速率与预计完成时间采样器（默认 3 秒窗口平滑，消除瞬时波动）。
 */
export function createTransferSpeedMeter(windowMs = 3000) {
  const samples: { t: number; bytes: number }[] = []
  let lastSpeed = 0

  return {
    sample(loadedBytes: number, totalBytes: number, now = Date.now()): TransferSpeedSample {
      const clampedLoaded = Math.max(0, loadedBytes)
      if (samples.length > 0 && clampedLoaded < samples[samples.length - 1]!.bytes) {
        samples.length = 0
        lastSpeed = 0
      }
      samples.push({ t: now, bytes: clampedLoaded })
      const cutoff = now - windowMs
      while (samples.length > 2 && samples[0]!.t < cutoff) {
        samples.shift()
      }
      const first = samples[0]!
      const dt = (now - first.t) / 1000
      const dBytes = clampedLoaded - first.bytes
      if (dt >= 0.25 && dBytes > 0) {
        const instant = dBytes / dt
        lastSpeed = lastSpeed > 0 ? lastSpeed * 0.4 + instant * 0.6 : instant
      } else if (dt >= 3 && dBytes === 0) {
        lastSpeed = 0
      }
      const remaining = Math.max(0, totalBytes - clampedLoaded)
      const etaSeconds = lastSpeed > 0 && remaining > 0 ? remaining / lastSpeed : null
      return {
        speedBps: Math.round(lastSpeed),
        etaSeconds,
      }
    },
    reset() {
      samples.length = 0
      lastSpeed = 0
    },
  }
}
