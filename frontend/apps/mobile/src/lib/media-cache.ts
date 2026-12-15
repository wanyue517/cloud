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
const TOUCH_THROTTLE_MS = 60_000
const PRUNE_WRITE_BATCH = 12
const PRUNE_IDLE_DELAY_MS = 2500

interface StoredMediaBlob {
  key: string
  buffer: ArrayBuffer
  mimeType: string
}

interface StoredMediaMeta {
  key: string
  category: MediaCacheCategory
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
  const blobStoreName = 'blobs'
  const metaStoreName = 'meta'
  let limitMb = options?.initialLimitMb ?? loadMediaCacheLimitMb()
  let dbPromise: Promise<IDBDatabase | null> | null = null
  let pruning = false
  let writesSincePrune = 0
  let pruneTimer: ReturnType<typeof setTimeout> | null = null
  const lastTouchMap = new Map<string, number>()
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
        const req = indexedDB.open(dbName, 3)
        req.onupgradeneeded = (event) => {
          const db = req.result
          // v3 splits lightweight metadata (`meta`) from binary payloads (`blobs`) so
          // LRU pruning, stats, and access-time touches never deserialize ArrayBuffers.
          if (event.oldVersion > 0 && event.oldVersion < 3) {
            if (db.objectStoreNames.contains(blobStoreName)) db.deleteObjectStore(blobStoreName)
            if (db.objectStoreNames.contains(metaStoreName)) db.deleteObjectStore(metaStoreName)
          }
          if (!db.objectStoreNames.contains(blobStoreName)) {
            db.createObjectStore(blobStoreName, { keyPath: 'key' })
          }
          if (!db.objectStoreNames.contains(metaStoreName)) {
            const metaStore = db.createObjectStore(metaStoreName, { keyPath: 'key' })
            metaStore.createIndex('by_accessed', 'lastAccessed', { unique: false })
            metaStore.createIndex('by_category', 'category', { unique: false })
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
    writesSincePrune = 0
    if (pruneTimer) {
      clearTimeout(pruneTimer)
      pruneTimer = null
    }
    const maxBytes = limitMb * 1024 * 1024
    try {
      await new Promise<void>((resolve) => {
        const tx = db.transaction([metaStoreName, blobStoreName], 'readwrite')
        const metaStore = tx.objectStore(metaStoreName)
        const blobStore = tx.objectStore(blobStoreName)
        const index = metaStore.index('by_accessed')
        const records: { key: string; bytes: number }[] = []
        let totalBytes = 0

        const cursorReq = index.openCursor(null, 'next')
        cursorReq.onsuccess = () => {
          const cursor = cursorReq.result
          if (cursor) {
            const val = cursor.value as StoredMediaMeta
            const bytes = Math.max(0, Number(val.bytes) || 0)
            records.push({ key: val.key, bytes })
            totalBytes += bytes
            cursor.continue()
            return
          }
          for (const rec of records) {
            if (totalBytes <= maxBytes) break
            metaStore.delete(rec.key)
            blobStore.delete(rec.key)
            lastTouchMap.delete(rec.key)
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

  function schedulePrune(db: IDBDatabase, category: MediaCacheCategory) {
    writesSincePrune += 1
    if (writesSincePrune >= PRUNE_WRITE_BATCH) {
      void pruneToLimit(db).then(() => notifyChange(category))
      return
    }
    if (pruneTimer) clearTimeout(pruneTimer)
    pruneTimer = setTimeout(() => {
      pruneTimer = null
      void pruneToLimit(db).then(() => notifyChange(category))
    }, PRUNE_IDLE_DELAY_MS)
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
        const record = await new Promise<StoredMediaBlob | undefined>((resolve) => {
          const tx = db.transaction(blobStoreName, 'readonly')
          const req = tx.objectStore(blobStoreName).get(id)
          req.onsuccess = () => resolve(req.result as StoredMediaBlob | undefined)
          req.onerror = () => resolve(undefined)
        })
        if (!record?.buffer || record.buffer.byteLength === 0) {
          if (record) {
            try {
              const delTx = db.transaction([metaStoreName, blobStoreName], 'readwrite')
              delTx.objectStore(metaStoreName).delete(id)
              delTx.objectStore(blobStoreName).delete(id)
            } catch {
              // ignore cleanup failures
            }
          }
          return null
        }
        const resultBlob = new Blob([record.buffer], { type: record.mimeType || 'application/octet-stream' })
        const now = Date.now()
        const prevTouch = lastTouchMap.get(id) ?? 0
        if (now - prevTouch >= TOUCH_THROTTLE_MS) {
          lastTouchMap.set(id, now)
          try {
            const touchTx = db.transaction(metaStoreName, 'readwrite')
            touchTx.objectStore(metaStoreName).put({
              key: id,
              category,
              bytes: record.buffer.byteLength,
              lastAccessed: now,
            } satisfies StoredMediaMeta)
          } catch {
            // ignore touch failures
          }
        }
        return resultBlob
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
        // Convert to ArrayBuffer before opening the IDB transaction (iOS WKWebView
        // cannot reliably round-trip raw Blob objects through IndexedDB).
        const buffer = await blob.arrayBuffer()
        if (!buffer || buffer.byteLength === 0 || buffer.byteLength > maxBytes) return
        const mimeType = blob.type || 'application/octet-stream'
        const now = Date.now()
        lastTouchMap.set(id, now)
        await new Promise<void>((resolve) => {
          const tx = db.transaction([blobStoreName, metaStoreName], 'readwrite')
          tx.objectStore(blobStoreName).put({
            key: id,
            buffer,
            mimeType,
          } satisfies StoredMediaBlob)
          tx.objectStore(metaStoreName).put({
            key: id,
            category,
            bytes: buffer.byteLength,
            lastAccessed: now,
          } satisfies StoredMediaMeta)
          tx.oncomplete = () => resolve()
          tx.onerror = () => resolve()
          tx.onabort = () => resolve()
        })
        schedulePrune(db, category)
      } catch {
        // Ignore storage quota errors gracefully
      }
    },
    async remove(category: MediaCacheCategory, key: string): Promise<void> {
      if (!key) return
      const db = await openDb()
      if (!db) return
      const id = fullKey(category, key)
      lastTouchMap.delete(id)
      try {
        await new Promise<void>((resolve) => {
          const tx = db.transaction([metaStoreName, blobStoreName], 'readwrite')
          tx.objectStore(metaStoreName).delete(id)
          tx.objectStore(blobStoreName).delete(id)
          tx.oncomplete = () => resolve()
          tx.onerror = () => resolve()
          tx.onabort = () => resolve()
        })
        notifyChange(category)
      } catch {
        // ignore
      }
    },
    async clearCategory(category: MediaCacheCategory): Promise<void> {
      const db = await openDb()
      if (db) {
        try {
          await new Promise<void>((resolve) => {
            const tx = db.transaction([metaStoreName, blobStoreName], 'readwrite')
            const metaStore = tx.objectStore(metaStoreName)
            const blobStore = tx.objectStore(blobStoreName)
            const index = metaStore.index('by_category')
            const cursorReq = index.openKeyCursor(IDBKeyRange.only(category))
            cursorReq.onsuccess = () => {
              const cursor = cursorReq.result
              if (cursor) {
                const pk = String(cursor.primaryKey)
                metaStore.delete(pk)
                blobStore.delete(pk)
                lastTouchMap.delete(pk)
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
      if (pruneTimer) {
        clearTimeout(pruneTimer)
        pruneTimer = null
      }
      writesSincePrune = 0
      lastTouchMap.clear()
      const db = await openDb()
      if (db) {
        try {
          await new Promise<void>((resolve) => {
            const tx = db.transaction([metaStoreName, blobStoreName], 'readwrite')
            tx.objectStore(metaStoreName).clear()
            tx.objectStore(blobStoreName).clear()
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
          const tx = db.transaction(metaStoreName, 'readonly')
          const cursorReq = tx.objectStore(metaStoreName).openCursor()
          cursorReq.onsuccess = () => {
            const cursor = cursorReq.result
            if (!cursor) return
            const rec = cursor.value as StoredMediaMeta
            const bytes = Math.max(0, Number(rec.bytes) || 0)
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
