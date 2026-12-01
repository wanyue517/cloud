export type MediaCacheCategory = 'thumb' | 'image' | 'live'

export interface MediaCacheStats {
  thumbBytes: number
  thumbCount: number
  imageBytes: number
  imageCount: number
  liveBytes: number
  liveCount: number
  totalBytes: number
  totalCount: number
  limitBytes: number
  limitMb: number
}

export const MEDIA_CACHE_LIMIT_OPTIONS_MB = [64, 128, 256, 512, 1024, 2048] as const
const LIMIT_STORAGE_KEY = 'cloudlane:media-cache-limit-mb'
const DEFAULT_LIMIT_MB = 256
const MIN_LIMIT_MB = 32
const MAX_LIMIT_MB = 4096

interface StoredMediaRecord {
  key: string
  category: MediaCacheCategory
  blob: Blob
  bytes: number
  lastAccessed: number
}

export function loadMediaCacheLimitMb(): number {
  try {
    const raw = Number(localStorage.getItem(LIMIT_STORAGE_KEY))
    if (Number.isFinite(raw) && raw >= MIN_LIMIT_MB && raw <= MAX_LIMIT_MB) return Math.round(raw)
  } catch {
    // ignore storage errors
  }
  return DEFAULT_LIMIT_MB
}

export function saveMediaCacheLimitMb(mb: number): number {
  const clamped = Math.round(Math.min(MAX_LIMIT_MB, Math.max(MIN_LIMIT_MB, mb)))
  try {
    localStorage.setItem(LIMIT_STORAGE_KEY, String(clamped))
  } catch {
    // ignore storage errors
  }
  return clamped
}

export function createUnifiedMediaCache(options?: { dbName?: string; initialLimitMb?: number }) {
  const dbName = options?.dbName ?? 'cloudlane-media-cache-v1'
  const storeName = 'blobs'
  let limitMb = options?.initialLimitMb ?? loadMediaCacheLimitMb()
  let dbPromise: Promise<IDBDatabase | null> | null = null
  let pruning = false
  const changeListeners = new Set<(category?: MediaCacheCategory) => void>()

  function notifyChange(category?: MediaCacheCategory) {
    for (const listener of changeListeners) {
      try { listener(category) } catch { /* ignore */ }
    }
  }

  function fullKey(category: MediaCacheCategory, key: string) {
    return `${category}:${key}`
  }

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
            store.createIndex('by_category', 'category', { unique: false })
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

  async function pruneToLimit(db: IDBDatabase): Promise<void> {
    if (pruning) return
    pruning = true
    const maxBytes = limitMb * 1024 * 1024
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
            const val = cursor.value as StoredMediaRecord
            const bytes = Math.max(0, Number(val.bytes) || val.blob?.size || 0)
            records.push({ key: val.key, bytes })
            totalBytes += bytes
            cursor.continue()
            return
          }
          for (const rec of records) {
            if (totalBytes <= maxBytes) break
            store.delete(rec.key)
            totalBytes = Math.max(0, totalBytes - rec.bytes)
          }
        }
        tx.oncomplete = () => resolve()
        tx.onerror = () => resolve()
        tx.onabort = () => resolve()
      })
    } catch {
      // Best-effort LRU eviction
    } finally {
      pruning = false
    }
  }

  return {
    getLimitMb(): number {
      return limitMb
    },
    getLimitBytes(): number {
      return limitMb * 1024 * 1024
    },
    async setLimitMb(nextMb: number): Promise<number> {
      limitMb = saveMediaCacheLimitMb(nextMb)
      const db = await openDb()
      if (db) await pruneToLimit(db)
      notifyChange()
      return limitMb
    },
    onChange(listener: (category?: MediaCacheCategory) => void) {
      changeListeners.add(listener)
      return () => { changeListeners.delete(listener) }
    },
    async get(category: MediaCacheCategory, key: string): Promise<Blob | null> {
      if (!key) return null
      const db = await openDb()
      if (!db) return null
      const id = fullKey(category, key)
      try {
        const record = await new Promise<StoredMediaRecord | undefined>((resolve) => {
          const tx = db.transaction(storeName, 'readonly')
          const req = tx.objectStore(storeName).get(id)
          req.onsuccess = () => resolve(req.result as StoredMediaRecord | undefined)
          req.onerror = () => resolve(undefined)
        })
        if (!record?.blob || record.blob.size === 0) return null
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
    async set(category: MediaCacheCategory, key: string, blob: Blob): Promise<void> {
      const maxBytes = limitMb * 1024 * 1024
      if (!key || !blob || blob.size === 0 || blob.size > maxBytes) return
      const db = await openDb()
      if (!db) return
      const id = fullKey(category, key)
      try {
        await new Promise<void>((resolve) => {
          const tx = db.transaction(storeName, 'readwrite')
          const record: StoredMediaRecord = {
            key: id,
            category,
            blob,
            bytes: blob.size,
            lastAccessed: Date.now(),
          }
          tx.objectStore(storeName).put(record)
          tx.oncomplete = () => resolve()
          tx.onerror = () => resolve()
          tx.onabort = () => resolve()
        })
        void pruneToLimit(db).then(() => notifyChange(category))
      } catch {
        // Ignore storage quota errors gracefully
      }
    },
    async clearCategory(category: MediaCacheCategory): Promise<void> {
      const db = await openDb()
      if (db) {
        try {
          await new Promise<void>((resolve) => {
            const tx = db.transaction(storeName, 'readwrite')
            const store = tx.objectStore(storeName)
            const index = store.index('by_category')
            const cursorReq = index.openKeyCursor(IDBKeyRange.only(category))
            cursorReq.onsuccess = () => {
              const cursor = cursorReq.result
              if (cursor) {
                store.delete(cursor.primaryKey)
                cursor.continue()
              }
            }
            tx.oncomplete = () => resolve()
            tx.onerror = () => resolve()
            tx.onabort = () => resolve()
          })
        } catch {
          // ignore
        }
      }
      notifyChange(category)
    },
    async clearAll(): Promise<void> {
      const db = await openDb()
      if (db) {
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
      }
      if (typeof indexedDB !== 'undefined') {
        try { indexedDB.deleteDatabase('cloudlane-thumb-cache-v1') } catch { /* ignore */ }
      }
      notifyChange()
    },
    async getStats(): Promise<MediaCacheStats> {
      const stats: MediaCacheStats = {
        thumbBytes: 0,
        thumbCount: 0,
        imageBytes: 0,
        imageCount: 0,
        liveBytes: 0,
        liveCount: 0,
        totalBytes: 0,
        totalCount: 0,
        limitBytes: limitMb * 1024 * 1024,
        limitMb,
      }
      const db = await openDb()
      if (!db) return stats
      try {
        await new Promise<void>((resolve) => {
          const tx = db.transaction(storeName, 'readonly')
          const cursorReq = tx.objectStore(storeName).openCursor()
          cursorReq.onsuccess = () => {
            const cursor = cursorReq.result
            if (!cursor) return
            const rec = cursor.value as StoredMediaRecord
            const bytes = Math.max(0, Number(rec.bytes) || rec.blob?.size || 0)
            if (rec.category === 'thumb') {
              stats.thumbBytes += bytes
              stats.thumbCount += 1
            } else if (rec.category === 'image') {
              stats.imageBytes += bytes
              stats.imageCount += 1
            } else if (rec.category === 'live') {
              stats.liveBytes += bytes
              stats.liveCount += 1
            }
            stats.totalBytes += bytes
            stats.totalCount += 1
            cursor.continue()
          }
          tx.oncomplete = () => resolve()
          tx.onerror = () => resolve()
          tx.onabort = () => resolve()
        })
      } catch {
        // ignore
      }
      return stats
    },
  }
}

export const mobileMediaCache = createUnifiedMediaCache()
