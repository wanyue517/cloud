// Session-local, bounded encoded image cache. Never persist private or hidden images.
export function createImagePreviewCache(maxBytes = 48 * 1024 * 1024, maxEntries = 32, ttlMs = 120_000) {
  const entries = new Map<string, { blob: Blob; expires: number }>()
  let bytes = 0
  let epoch = 0
  function remove(key: string) {
    const entry = entries.get(key)
    if (entry) bytes -= entry.blob.size
    entries.delete(key)
  }
  return {
    generation: () => epoch,
    get(key: string): Blob | undefined {
      const entry = entries.get(key)
      if (!entry) return undefined
      if (entry.expires <= Date.now()) { remove(key); return undefined }
      entries.delete(key)
      entries.set(key, entry)
      return entry.blob
    },
    remove,
    set(key: string, blob: Blob, generation: number) {
      if (generation !== epoch || !blob.size || blob.size > Math.min(maxBytes, 8 * 1024 * 1024)) return
      remove(key)
      entries.set(key, { blob, expires: Date.now() + ttlMs })
      bytes += blob.size
      while (entries.size > maxEntries || bytes > maxBytes) {
        const oldest = entries.keys().next().value
        if (oldest === undefined) break
        remove(oldest)
      }
    },
    clear() { epoch++; entries.clear(); bytes = 0 },
  }
}
export const imagePreviewCache = createImagePreviewCache()
