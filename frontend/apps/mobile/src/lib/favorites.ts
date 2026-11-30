import type { DriveNode, NodePage } from '@/api/drive'

export const HOME_FAVORITE_LIMIT = 12
export async function loadFavoriteSummary(
  spaces: readonly { id: string; kind: string }[],
  fetchPage: (spaceId: string, page: number, pageSize: number, sort: 'updated') => Promise<NodePage>,
  limit = HOME_FAVORITE_LIMIT,
) {
  const visible = [...new Set(spaces.filter(space => space.kind !== 'PRIVATE').map(space => space.id))]
  const items: DriveNode[] = []
  let total = 0
  // Bound simultaneous requests, but do not silently ignore later spaces.
  for (let i = 0; i < visible.length; i += 6) {
    const pages = await Promise.all(visible.slice(i, i + 6).map(id => fetchPage(id, 1, limit, 'updated')))
    for (const page of pages) {
      total += page.total
      items.push(...page.items)
    }
  }
  // Each space returns its newest N favorites; merging those gives global top N.
  items.sort((a, b) => (b.updatedAt || '').localeCompare(a.updatedAt || '') || a.id.length - b.id.length || a.id.localeCompare(b.id))
  return { items: items.slice(0, limit), total }
}
