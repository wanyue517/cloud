// Preview blobs are deliberately not persisted. A file can become private on another
// device without changing its content version; revalidate authorization on every new open.
export async function clearPreviewCaches(): Promise<void> {
  if (typeof window === 'undefined' || !('caches' in window)) return
  await Promise.all(['cloudlane-thumbs-v1', 'cloudlane-preview-v1'].map(name => window.caches.delete(name).catch(() => false)))
}
export async function getOrFetchThumbnail(_cacheKey: string, fetcher: () => Promise<Blob>): Promise<Blob> { return fetcher() }
export async function matchPreviewBlob(_cacheKey: string): Promise<Blob | null> { return null }
export async function getOrFetchPreviewBlob(_cacheKey: string, fetcher: () => Promise<Blob>, _maxBytes?: number): Promise<Blob> { return fetcher() }
