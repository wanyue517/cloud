import { onPrivateSessionChange } from '@repo/session/private-session'

interface CacheEntry {
  blob: Blob
  bytes: number
}

class MemoryBlobLru {
  private readonly map = new Map<string, CacheEntry>()
  private readonly inflight = new Map<string, Promise<Blob>>()
  private totalBytes = 0
  private readonly maxItems: number
  private readonly maxBytes: number

  constructor(maxItems: number, maxBytes: number) {
    this.maxItems = maxItems
    this.maxBytes = maxBytes
  }

  get(key: string): Blob | null {
    const entry = this.map.get(key)
    if (!entry) return null
    // Refresh LRU recency
    this.map.delete(key)
    this.map.set(key, entry)
    return entry.blob
  }

  set(key: string, blob: Blob): void {
    const bytes = blob.size || 0
    if (bytes <= 0 || bytes > this.maxBytes) return
    const existing = this.map.get(key)
    if (existing) {
      this.totalBytes -= existing.bytes
      this.map.delete(key)
    }
    this.map.set(key, { blob, bytes })
    this.totalBytes += bytes
    this.evict()
  }

  async getOrFetch(key: string, fetcher: () => Promise<Blob>): Promise<Blob> {
    const hit = this.get(key)
    if (hit) return hit
    const pending = this.inflight.get(key)
    if (pending) return pending
    const task = fetcher()
      .then(blob => {
        if (blob && blob.size > 0) this.set(key, blob)
        return blob
      })
      .finally(() => {
        if (this.inflight.get(key) === task) this.inflight.delete(key)
      })
    this.inflight.set(key, task)
    return task
  }

  clear(): void {
    this.map.clear()
    this.inflight.clear()
    this.totalBytes = 0
  }

  private evict(): void {
    while (this.map.size > this.maxItems || this.totalBytes > this.maxBytes) {
      const oldestKey = this.map.keys().next().value as string | undefined
      if (!oldestKey) break
      const oldest = this.map.get(oldestKey)
      this.map.delete(oldestKey)
      if (oldest) this.totalBytes -= oldest.bytes
    }
  }
}

// Session-scoped in-memory LRU caches only (never persisted to Cache Storage / disk,
// and immediately wiped on logout or private-space lock).
const thumbLru = new MemoryBlobLru(220, 24 * 1024 * 1024)
const previewLru = new MemoryBlobLru(24, 96 * 1024 * 1024)

onPrivateSessionChange(event => {
  if (event.reason === 'lock' || event.reason === 'expired') {
    thumbLru.clear()
    previewLru.clear()
  }
})

export async function clearPreviewCaches(): Promise<void> {
  thumbLru.clear()
  previewLru.clear()
  if (typeof window === 'undefined' || !('caches' in window)) return
  await Promise.all(['cloudlane-thumbs-v1', 'cloudlane-preview-v1'].map(name => window.caches.delete(name).catch(() => false)))
}

export function matchThumbnailBlob(cacheKey: string): Blob | null {
  return thumbLru.get(cacheKey)
}

export async function getOrFetchThumbnail(cacheKey: string, fetcher: () => Promise<Blob>): Promise<Blob> {
  return thumbLru.getOrFetch(cacheKey, fetcher)
}

export async function matchPreviewBlob(cacheKey: string): Promise<Blob | null> {
  return previewLru.get(cacheKey)
}

export async function getOrFetchPreviewBlob(cacheKey: string, fetcher: () => Promise<Blob>, _maxBytes?: number): Promise<Blob> {
  return previewLru.getOrFetch(cacheKey, fetcher)
}
