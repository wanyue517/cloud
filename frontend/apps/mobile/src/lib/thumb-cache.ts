export interface ThumbCacheEntry {
  url: string
  bytes: number
  blob?: Blob
}

export interface ThumbCacheStats {
  count: number
  bytes: number
  maxEntries: number
}

export const THUMB_SUPPORTED_EXTS: ReadonlySet<string> = new Set([
  // 图片
  'png', 'jpg', 'jpeg', 'gif', 'webp', 'bmp', 'avif',
  // 视频抽帧封面
  'mp4', 'webm', 'mov', 'mkv', 'avi', 'm4v', 'flv', 'ts', 'wmv', 'ogv',
  // 音频内嵌专辑封面
  'mp3', 'flac', 'm4a', 'ogg', 'opus', 'aac', 'wav',
  // 文档与表格
  'pdf', 'docx', 'pptx', 'xlsx', 'xls', 'csv', 'zip',
  // 文本与代码
  'md', 'markdown', 'mdx', 'txt', 'log', 'env',
  'js', 'mjs', 'cjs', 'jsx', 'ts', 'mts', 'cts', 'tsx', 'vue',
  'html', 'htm', 'css', 'scss', 'less', 'json', 'xml', 'yaml', 'yml',
  'java', 'kt', 'py', 'go', 'rs', 'c', 'cpp', 'h', 'hpp', 'cs',
  'php', 'rb', 'sql', 'sh', 'bash', 'ps1', 'toml', 'ini', 'conf', 'properties',
])

export function supportsFileThumbnail(node: {
  nodeType: string
  name: string
  mimeType?: string
}): boolean {
  if (node.nodeType !== 'FILE') return false
  const mime = (node.mimeType || '').toLowerCase()
  if (mime.startsWith('image/') && !mime.includes('svg')) return true
  const ext = node.name.includes('.') ? node.name.split('.').pop()?.toLowerCase() || '' : ''
  return THUMB_SUPPORTED_EXTS.has(ext)
}

// Remove legacy durable thumbnails; cache entries now live only in this process.
export async function clearPersistentCache(): Promise<void> {
  if (typeof window !== 'undefined' && 'caches' in window) await window.caches.delete('cloudlane-mobile-thumbs-v1').catch(() => false)
}

export function createThumbLruCache(
  maxEntries = 120,
  revokeFn: (url: string) => void = url => {
    if (typeof URL !== 'undefined' && typeof URL.revokeObjectURL === 'function') {
      URL.revokeObjectURL(url)
    }
  },
  maxBytes = Number.POSITIVE_INFINITY,
) {
  const entries = new Map<string, ThumbCacheEntry>()
  // A mounted image can still be using an entry after it leaves the LRU.
  const leases = new Map<string, number>()
  const retired = new Set<string>()
  const clearListeners = new Set<() => void>()
  const inflight = new Map<string, Promise<string | null>>()
  let totalBytes = 0
  let generation = 0

  function retire(url: string) {
    if (leases.has(url)) retired.add(url)
    else revokeFn(url)
  }

  function evictIfNeeded() {
    while (entries.size > maxEntries || totalBytes > maxBytes) {
      const oldestKey = entries.keys().next().value
      if (oldestKey === undefined) break
      const oldest = entries.get(oldestKey)
      entries.delete(oldestKey)
      if (oldest) {
        totalBytes = Math.max(0, totalBytes - oldest.bytes)
        retire(oldest.url)
      }
    }
  }

  return {
    get(key: string): string | null {
      const hit = entries.get(key)
      if (!hit) return null
      // Move to most-recently-used position
      entries.delete(key)
      entries.set(key, hit)
      return hit.url
    },
    acquire(key: string): { url: string; release: () => void } | null {
      const url = this.get(key)
      if (!url) return null
      leases.set(url, (leases.get(url) ?? 0) + 1)
      let released = false
      return {
        url,
        release() {
          if (released) return
          released = true
          const count = leases.get(url)
          if (!count) return // A session reset already invalidated this URL.
          if (count > 1) leases.set(url, count - 1)
          else {
            leases.delete(url)
            if (retired.delete(url)) revokeFn(url)
          }
        },
      }
    },
    onClear(listener: () => void) {
      clearListeners.add(listener)
      return () => { clearListeners.delete(listener) }
    },
    getBlob(key: string): Blob | undefined {
      this.get(key)
      return entries.get(key)?.blob
    },
    set(key: string, url: string, bytes = 0, blob?: Blob) {
      const prev = entries.get(key)
      if (prev) {
        totalBytes = Math.max(0, totalBytes - prev.bytes)
        if (prev.url !== url) retire(prev.url)
        entries.delete(key)
      }
      const safeBytes = Math.max(0, bytes)
      entries.set(key, { url, bytes: safeBytes, blob })
      totalBytes += safeBytes
      evictIfNeeded()
    },
    async getOrFetch(key: string, fetcher: () => Promise<Blob | null>): Promise<string | null> {
      const existing = this.get(key)
      if (existing) return existing
      const pending = inflight.get(key)
      if (pending) return pending

      const current = generation
      const task = (async () => {
        try {
          const blob = await Promise.resolve().then(fetcher)
          if (current !== generation) return null
          if (!blob || blob.size === 0) {
            return null
          }
          const url = URL.createObjectURL(blob)
          this.set(key, url, blob.size, blob)
          return this.get(key)
        } catch {
          return null
        } finally {
          if (current === generation) inflight.delete(key)
        }
      })()

      inflight.set(key, task)
      return task
    },
    clear() {
      generation++
      const urls = new Set([...entries.values()].map(entry => entry.url))
      for (const url of retired) urls.add(url)
      for (const url of leases.keys()) urls.add(url)
      for (const url of urls) revokeFn(url)
      leases.clear()
      retired.clear()
      entries.clear()
      inflight.clear()
      totalBytes = 0
      for (const listener of clearListeners) listener()
      void clearPersistentCache()
    },
    stats(): ThumbCacheStats {
      return { count: entries.size, bytes: totalBytes, maxEntries }
    },
  }
}

// Keep enough compressed thumbnails for several album pages, but never grow the
// reusable cache without a byte limit. Live DOM consumers own a temporary lease.
export const mobileThumbCache = createThumbLruCache(360, undefined, 24 * 1024 * 1024)

type ThumbIdentity = { spaceId: string; id: string; currentVersionId?: string | null; revision?: number }
export function thumbnailIdentity(node: ThumbIdentity) {
  return JSON.stringify([node.spaceId, node.id, node.currentVersionId || String(node.revision ?? '')])
}
export function thumbnailCacheKey(node: ThumbIdentity, width: number) {
  // The backend normalizes 360 and 480 to the same derivative.
  const normalized = width <= 240 ? 240 : width <= 480 ? 480 : 640
  return thumbnailIdentity(node) + ':' + normalized
}
export function thumbnailCandidateKeys(node: ThumbIdentity, preferredWidth = 480) {
  return [...new Set([preferredWidth, 480, 240, 640].map(width => thumbnailCacheKey(node, width)))]
}
export function acquireCachedNodeThumbnail(node: ThumbIdentity, preferredWidth: number) {
  for (const key of thumbnailCandidateKeys(node, preferredWidth)) {
    const lease = mobileThumbCache.acquire(key)
    if (lease) return lease
  }
  return null
}
// Reuse the exact same list resource without borrowing its revocable object URL.
export function cachedNodeThumbnail(node: ThumbIdentity): Blob | undefined {
  for (const key of thumbnailCandidateKeys(node)) {
    const blob = mobileThumbCache.getBlob(key)
    if (blob) return blob
  }
  return undefined
}
