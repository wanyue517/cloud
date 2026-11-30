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
) {
  const entries = new Map<string, ThumbCacheEntry>()
  const inflight = new Map<string, Promise<string | null>>()
  let totalBytes = 0
  let generation = 0

  function evictIfNeeded() {
    while (entries.size > maxEntries) {
      const oldestKey = entries.keys().next().value
      if (oldestKey === undefined) break
      const oldest = entries.get(oldestKey)
      entries.delete(oldestKey)
      if (oldest) {
        totalBytes = Math.max(0, totalBytes - oldest.bytes)
        revokeFn(oldest.url)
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
    getBlob(key: string): Blob | undefined {
      this.get(key)
      return entries.get(key)?.blob
    },
    set(key: string, url: string, bytes = 0, blob?: Blob) {
      const prev = entries.get(key)
      if (prev) {
        totalBytes = Math.max(0, totalBytes - prev.bytes)
        if (prev.url !== url) revokeFn(prev.url)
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
          const blob = await fetcher()
          if (current !== generation) return null
          if (!blob || blob.size === 0) {
            return null
          }
          const url = URL.createObjectURL(blob)
          this.set(key, url, blob.size, blob)
          return url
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
      for (const entry of entries.values()) {
        revokeFn(entry.url)
      }
      entries.clear()
      inflight.clear()
      totalBytes = 0
      void clearPersistentCache()
    },
    stats(): ThumbCacheStats {
      return { count: entries.size, bytes: totalBytes, maxEntries }
    },
  }
}

export const mobileThumbCache = createThumbLruCache(120)

// Reuse the exact same list resource without borrowing its revocable object URL.
export function cachedNodeThumbnail(node: { spaceId: string; id: string; currentVersionId?: string | null; revision?: number }): Blob | undefined {
  const version = node.currentVersionId || String(node.revision ?? '')
  for (const width of [480, 360, 240, 640]) {
    const blob = mobileThumbCache.getBlob(`${node.spaceId}:${node.id}:${version}:${width}`)
    if (blob) return blob
  }
  return undefined
}
