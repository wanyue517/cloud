// A bounded journal of unfinished backup assets, isolated by server/account/destination.
export interface BackupTrack {
  requestId: string
  uploadId?: string
  fileId?: string
  size?: number
  digest?: string
}
export interface BackupJournal {
  stem: string
  tracks: Record<string, BackupTrack>
}
const keyFor = (scope: string, asset: string) => 'cloudlane.backup.pending.v1:' + JSON.stringify([scope, asset])
export function openBackupJournal(scope: string, asset: string): BackupJournal {
  const raw = localStorage.getItem(keyFor(scope, asset))
  if (raw) return JSON.parse(raw) as BackupJournal
  const result: BackupJournal = { stem: 'Live-' + crypto.randomUUID(), tracks: {} }
  writeBackupJournal(scope, asset, result)
  return result
}
export function writeBackupJournal(scope: string, asset: string, journal: BackupJournal) {
  // Fail closed: do not allocate a server session unless its retry identity is durable.
  localStorage.setItem(keyFor(scope, asset), JSON.stringify(journal))
}
export function removeBackupJournal(scope: string, asset: string) {
  localStorage.removeItem(keyFor(scope, asset))
}
export function backupTrack(journal: BackupJournal, role: string): BackupTrack {
  return journal.tracks[role] ??= { requestId: crypto.randomUUID() }
}
