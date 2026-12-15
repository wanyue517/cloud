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

export interface PersistentThumbStore {
  get(key: string): Promise<Blob | null>
  set(key: string, blob: Blob): Promise<void>
  clear(): Promise<void>
}

export const THUMB_SUPPORTED_EXTS: ReadonlySet<string> = new Set([
  // 图片（含 iOS HEIC/HEIF/ProRAW DNG/相机 RAW/TIFF/JP2）
  'png', 'jpg', 'jpeg', 'jpe', 'gif', 'webp', 'bmp', 'avif',
  'heic', 'heif', 'hif', 'heics',
  'dng', 'raw', 'cr2', 'cr3', 'nef', 'arw', 'orf', 'rw2', 'raf',
  'tif', 'tiff', 'jp2',
  // 视频抽帧封面
  'mp4', 'webm', 'mov', 'qt', 'mkv', 'avi', 'm4v', '3gp', '3g2', 'flv', 'ts', 'mts', 'm2ts', 'wmv', 'ogv',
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

interface StoredThumbRecord {
  key: string
  blob: Blob
  bytes: number
  lastAccessed: number
}

/**
 * Bounded local IndexedDB thumbnail cache with automatic LRU eviction.
 * Only used for ordinary (non-private, non-hidden) thumbnails so revisited folders
 * and albums render immediately without re-fetching over the network.
 */
export function createIndexedDbThumbStore(options?: {
  dbName?: string
  maxEntries?: number
  maxBytes?: number
}): PersistentThumbStore {
  const dbName = options?.dbName ?? 'cloudlane-thumb-cache-v1'
  const storeName = 'thumbs'
  const maxEntries = options?.maxEntries ?? 800
  const maxBytes = options?.maxBytes ?? 64 * 1024 * 1024 // 64 MiB cap

  let dbPromise: Promise<IDBDatabase | null> | null = null
  let pruning = false

  function openDb(): Promise<IDBDatabase | null> {
    if (typeof indexedDB === 'undefined') return Promise.resolve(null)
    if (dbPromise) return dbPromise
    dbPromise = new Promise<IDBDatabase | null>((resolve) => {
      try {
        const req = indexedDB.open(dbName, 1)
        req.onupgradeneeded = () => {
          const db = req.result
          if (!db.objectStoreNames.contains(storeName)) {
            const store = db.createObjectStore(storeName, { keyPath: 'key' })
            store.createIndex('by_accessed', 'lastAccessed', { unique: false })
          }
        }
        req.onsuccess = () => resolve(req.result)
        req.onerror = () => resolve(null)
      } catch {
        resolve(null)
      }
    })
    return dbPromise
  }

  async function pruneOldest(db: IDBDatabase): Promise<void> {
    if (pruning) return
    pruning = true
    try {
      await new Promise<void>((resolve) => {
        const tx = db.transaction(storeName, 'readwrite')
        const store = tx.objectStore(storeName)
        const index = store.index('by_accessed')
        const records: { key: string; bytes: number }[] = []
        let totalBytes = 0

        const cursorReq = index.openCursor(null, 'next')
        cursorReq.onsuccess = () => {
          const cursor = cursorReq.result
          if (cursor) {
            const val = cursor.value as StoredThumbRecord
            const bytes = Math.max(0, Number(val.bytes) || val.blob?.size || 0)
            records.push({ key: val.key, bytes })
            totalBytes += bytes
            cursor.continue()
            return
          }
          // Evict oldest records first until both count and total bytes are within limits.
          let remainingCount = records.length
          for (const rec of records) {
            if (remainingCount <= maxEntries && totalBytes <= maxBytes) break
            store.delete(rec.key)
            remainingCount -= 1
            totalBytes = Math.max(0, totalBytes - rec.bytes)
          }
        }
        tx.oncomplete = () => resolve()
        tx.onerror = () => resolve()
        tx.onabort = () => resolve()
      })
    } catch {
      // Best-effort eviction; never interrupt UI.
    } finally {
      pruning = false
    }
  }

  return {
    async get(key: string): Promise<Blob | null> {
      const db = await openDb()
      if (!db) return null
      try {
        const record = await new Promise<StoredThumbRecord | undefined>((resolve) => {
          const tx = db.transaction(storeName, 'readonly')
          const req = tx.objectStore(storeName).get(key)
          req.onsuccess = () => resolve(req.result as StoredThumbRecord | undefined)
          req.onerror = () => resolve(undefined)
        })
        if (!record?.blob || record.blob.size === 0) return null
        // Touch lastAccessed asynchronously to preserve LRU ordering.
        try {
          const touchTx = db.transaction(storeName, 'readwrite')
          touchTx.objectStore(storeName).put({ ...record, lastAccessed: Date.now() })
        } catch {
          // ignore touch failures
        }
        return record.blob
      } catch {
        return null
      }
    },
    async set(key: string, blob: Blob): Promise<void> {
      if (!blob || blob.size === 0 || blob.size > maxBytes) return
      const db = await openDb()
      if (!db) return
      try {
        await new Promise<void>((resolve) => {
          const tx = db.transaction(storeName, 'readwrite')
          const record: StoredThumbRecord = {
            key,
            blob,
            bytes: blob.size,
            lastAccessed: Date.now(),
          }
          tx.objectStore(storeName).put(record)
          tx.oncomplete = () => resolve()
          tx.onerror = () => resolve()
          tx.onabort = () => resolve()
        })
        void pruneOldest(db)
      } catch {
        // Ignore quota or storage write errors gracefully.
      }
    },
    async clear(): Promise<void> {
      const db = await openDb()
      if (!db) return
      try {
        await new Promise<void>((resolve) => {
          const tx = db.transaction(storeName, 'readwrite')
          tx.objectStore(storeName).clear()
          tx.oncomplete = () => resolve()
          tx.onerror = () => resolve()
          tx.onabort = () => resolve()
        })
      } catch {
        // ignore
      }
    },
  }
}

let activePersistentThumbStore: PersistentThumbStore = createIndexedDbThumbStore({
  dbName: 'cloudlane-thumb-cache-v1',
  maxEntries: 800,
  maxBytes: 64 * 1024 * 1024,
})

const defaultPersistentThumbStore: PersistentThumbStore = {
  get: (key) => activePersistentThumbStore.get(key),
  set: (key, blob) => activePersistentThumbStore.set(key, blob),
  clear: () => activePersistentThumbStore.clear(),
}

export function setDefaultPersistentThumbStore(store: PersistentThumbStore) {
  activePersistentThumbStore = store
}

// Clear both legacy Cache Storage and current persistent thumbnail store on logout/reset.
export async function clearPersistentCache(): Promise<void> {
  if (typeof window !== 'undefined' && 'caches' in window) {
    await window.caches.delete('cloudlane-mobile-thumbs-v1').catch(() => false)
  }
  await activePersistentThumbStore.clear()
}

export function createThumbLruCache(
  maxEntries = 120,
  revokeFn: (url: string) => void = url => {
    if (typeof URL !== 'undefined' && typeof URL.revokeObjectURL === 'function') {
      URL.revokeObjectURL(url)
    }
  },
  maxBytes = Number.POSITIVE_INFINITY,
  persistentStore?: PersistentThumbStore,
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
          if (persistentStore) {
            const persisted = await persistentStore.get(key).catch(() => null)
            if (current !== generation) return null
            if (persisted && persisted.size > 0) {
              const url = URL.createObjectURL(persisted)
              this.set(key, url, persisted.size, persisted)
              return this.get(key)
            }
          }
          const blob = await Promise.resolve().then(fetcher)
          if (current !== generation) return null
          if (!blob || blob.size === 0) {
            return null
          }
          const url = URL.createObjectURL(blob)
          this.set(key, url, blob.size, blob)
          if (persistentStore) {
            void persistentStore.set(key, blob)
          }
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
      if (persistentStore) {
        void persistentStore.clear()
        void clearPersistentCache()
      }
    },
    stats(): ThumbCacheStats {
      return { count: entries.size, bytes: totalBytes, maxEntries }
    },
  }
}

// Keep enough compressed thumbnails for several album pages in memory, backed by a
// bounded 64 MiB / 800-entry IndexedDB LRU cache on disk to avoid duplicate fetches.
export const mobileThumbCache = createThumbLruCache(360, undefined, 24 * 1024 * 1024, defaultPersistentThumbStore)

// 私密空间专用纯内存缩略图缓存（绝不写入 IndexedDB / Cache Storage，锁定或离开即清空）
export const privateThumbCache = createThumbLruCache(160, undefined, 16 * 1024 * 1024, undefined)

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
export function acquireCachedNodeThumbnail(node: ThumbIdentity, preferredWidth: number, ephemeral = false) {
  const cache = ephemeral ? privateThumbCache : mobileThumbCache
  for (const key of thumbnailCandidateKeys(node, preferredWidth)) {
    const lease = cache.acquire(key)
    if (lease) return lease
  }
  return null
}
// Reuse the exact same list resource without borrowing its revocable object URL.
export function cachedNodeThumbnail(node: ThumbIdentity, ephemeral = false): Blob | undefined {
  const cache = ephemeral ? privateThumbCache : mobileThumbCache
  for (const key of thumbnailCandidateKeys(node)) {
    const blob = cache.getBlob(key)
    if (blob) return blob
  }
  return undefined
}
