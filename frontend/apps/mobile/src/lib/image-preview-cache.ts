// Session-local, bounded encoded image cache. Never persist private or hidden images.
export function createImagePreviewCache(maxBytes = 48 * 1024 * 1024, maxEntries = 32, ttlMs = 15 * 60_000, maxItemBytes = 8 * 1024 * 1024) {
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
      // Sliding idle TTL: recently viewed content remains reusable.
      entry.expires = Date.now() + ttlMs
      entries.set(key, entry)
      return entry.blob
    },
    remove,
    set(key: string, blob: Blob, generation: number) {
      if (generation !== epoch || !blob.size || blob.size > Math.min(maxBytes, maxItemBytes)) return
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
export const imagePreviewCache = createImagePreviewCache(32 * 1024 * 1024, 40)
// Separate budget keeps a few full-resolution images from evicting all screen previews.
export const originalImageCache = createImagePreviewCache(64 * 1024 * 1024, 12, 15 * 60_000, 32 * 1024 * 1024)
export function clearImagePreviewCaches() { imagePreviewCache.clear(); originalImageCache.clear() }
export function previewImageKey(scope: string, user: string, node: { spaceId: string; id: string; currentVersionId?: string | null; revision?: number; hidden?: boolean }, version: string | undefined, quality: 'screen' | 'original', privateMode = false) {
  const versionKey = version ?? node.currentVersionId ?? node.revision
  if (!user || privateMode || node.hidden || versionKey == null) return undefined
  return JSON.stringify([scope, user, node.spaceId, node.id, versionKey, quality])
}
