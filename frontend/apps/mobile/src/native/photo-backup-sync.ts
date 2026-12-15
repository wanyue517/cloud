import { mobileDriveApi } from '@/api/drive'
import { listBackupAssets, verifyBackupSnapshotCandidate, type BackupCursor } from './live-photo'
import { backupCandidateName, compatibleBackupKind, matchesBackupIdentity, commitBackupSnapshot, loadBackedUpLedger, type BackupSnapshotItem } from './photo-backup'

// The cloud snapshot is fetched before scanning, with keyset pagination. Only the
// existing local ledger is committed; a failed/aborted snapshot never replaces it.
export async function restoreBackupLedger(spaceId: string, parentId: string, scope: string, signal: AbortSignal, current: () => boolean, progress: (message: string) => void): Promise<number> {
  const assertCurrent = () => { signal.throwIfAborted(); if (!current()) throw new Error('备份账号或目录已变化') }
  const existing = loadBackedUpLedger(scope)
  const rows: BackupSnapshotItem[] = []
  let afterNodeId: string | undefined, afterSourceId: string | undefined
  do {
    assertCurrent()
    const page = await mobileDriveApi.backupSnapshot({ spaceId, parentId, afterNodeId, afterSourceId, limit: 2000 }, signal)
    if (page.snapshotVersion !== 1 || !Array.isArray(page.items)) throw new Error('云端增量记录版本不兼容')
    rows.push(...page.items)
    progress(`正在获取云端增量记录 · ${rows.length} 项`)
    if (!page.nextNodeId) break
    if (page.nextNodeId === afterNodeId && page.nextSourceId === afterSourceId) throw new Error('云端增量记录分页异常')
    afterNodeId = page.nextNodeId
    afterSourceId = page.nextSourceId ?? '0'
  } while (true)
  const byAsset = new Map<string, BackupSnapshotItem[]>()
  const byName = new Map<string, BackupSnapshotItem[]>()
  const byTime = new Map<number, BackupSnapshotItem[]>()
  const add = <K>(map: Map<K, BackupSnapshotItem[]>, key: K, row: BackupSnapshotItem) => {
    const list = map.get(key)
    if (list) list.push(row); else map.set(key, [row])
  }
  for (const row of rows) {
    if (row.assetId) add(byAsset, row.assetId, row)
    if (!row.sha256 || row.livePhoto && (!row.livePhotoComplete || !row.videoSha256)) continue
    for (const name of new Set([backupCandidateName(row.originalFilename), backupCandidateName(row.filename)])) if (name) add(byName, name, row)
    if (row.takenAtMs != null && row.width && row.height) add(byTime, Math.floor(row.takenAtMs / 1000), row)
  }
  const recovered: string[] = []
  let cursor: BackupCursor | undefined
  // Camera represents all accessible photos/videos, not merely the current album selection.
  while (rows.length) {
    assertCurrent()
    const page = await listBackupAssets(['Camera'], 'NEWEST', cursor, undefined, true)
    if (!page.items.length) break
    if (page.items.some(asset => !asset.assetHash || asset.mediaType == null || asset.livePhoto == null))
      throw new Error('请更新 App 以恢复云端增量记录')
    for (const asset of page.items) {
      assertCurrent()
      if (existing.has(asset.key)) continue
      if (asset.assetHash && [...(byAsset.get(asset.assetHash) ?? []), ...(byAsset.get(asset.id) ?? [])].some(row => matchesBackupIdentity(asset, row))) {
        recovered.push(asset.key)
        continue
      }
      // Legacy clients may have different identity/filename metadata. Use names or
      // capture time/dimensions only to shortlist; exact bytes (both live tracks) prove reuse.
      const time = asset.time == null ? undefined : Math.floor(asset.time)
      const candidates = [...new Set([
        ...(byName.get(backupCandidateName(asset.originalFilename)) ?? []),
        ...(time == null ? [] : [time-1,time,time+1].flatMap(t => byTime.get(t) ?? []).filter(row =>
          asset.width === row.width && asset.height === row.height && Math.abs((asset.time ?? 0)*1000-(row.takenAtMs ?? 0)) <= 1000)),
      ])].filter(row => compatibleBackupKind(asset, row))
      if (candidates.length) {
        progress(`正在恢复历史备份记录 · ${recovered.length} 项`)
        try {
          if (await verifyBackupSnapshotCandidate(asset, candidates, signal)) recovered.push(asset.key)
        } catch {
          assertCurrent() // An inaccessible/iCloud-only candidate stays unconfirmed; normal retry rules remain.
        }
      }
    }
    if (!page.more) break
    const last = page.items[page.items.length-1]!
    if (cursor?.id === last.id) throw new Error('本地相册分页异常')
    cursor = { id: last.id, time: last.time ?? null }
  }
  assertCurrent()
  // Merge, never erase historical completed/skip markers, including completions arriving during sync.
  commitBackupSnapshot(recovered, scope)
  return recovered.length
}
