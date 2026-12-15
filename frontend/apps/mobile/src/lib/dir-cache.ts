import type { DirectoryStats, DriveNode } from '@/api/drive'

export interface FilesDirSnapshot {
  items: DriveNode[]
  total: number
  finished: boolean
  stats: DirectoryStats | null
  ancestors: DriveNode[]
  pagesLoaded: number
}

export interface PrivateDirSnapshot {
  items: DriveNode[]
  hasMore: boolean
  page: number
}

/**
 * Pure in-memory LRU directory snapshot cache (SWR).
 * Enables instant 0ms folder entry/back navigation while silently revalidating in the background.
 * Private directory cache is kept strictly separate and cleared immediately on vault lock/expiry.
 */
export class DirectorySnapshotCache<T> {
  private readonly store = new Map<string, T>()
  private readonly maxEntries: number

  constructor(maxEntries = 24) {
    this.maxEntries = maxEntries
  }

  get(key: string): T | undefined {
    const value = this.store.get(key)
    if (value === undefined) return undefined
    // Refresh LRU order
    this.store.delete(key)
    this.store.set(key, value)
    return value
  }

  set(key: string, value: T): void {
    if (this.store.has(key)) this.store.delete(key)
    this.store.set(key, value)
    while (this.store.size > this.maxEntries) {
      const oldest = this.store.keys().next().value
      if (oldest === undefined) break
      this.store.delete(oldest)
    }
  }

  invalidatePrefix(prefix: string): void {
    for (const key of this.store.keys()) {
      if (key.startsWith(prefix)) this.store.delete(key)
    }
  }

  clear(): void {
    this.store.clear()
  }
}

export const filesDirCache = new DirectorySnapshotCache<FilesDirSnapshot>(24)
export const privateDirCache = new DirectorySnapshotCache<PrivateDirSnapshot>(24)
