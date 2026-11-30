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
  photoVersionId?: string
  tracks: Record<string, BackupTrack>
}
const keyFor = (scope: string, asset: string) => 'cloudlane.backup.pending.v1:' + JSON.stringify([scope, asset])
export function openBackupJournal(scope: string, asset: string, stableStem?: string): BackupJournal {
  const raw = localStorage.getItem(keyFor(scope, asset))
  if (raw) return JSON.parse(raw) as BackupJournal
  const result: BackupJournal = { stem: stableStem || 'Live-' + crypto.randomUUID(), tracks: {} }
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
export function listPendingBackupKeys(scope: string): string[] {
  const prefix = 'cloudlane.backup.pending.v1:'
  const keys: string[] = []
  for (let i = 0; i < localStorage.length; i++) {
    const key = localStorage.key(i)
    if (!key?.startsWith(prefix)) continue
    try {
      const [storedScope, asset] = JSON.parse(key.slice(prefix.length))
      if (storedScope === scope && typeof asset === 'string') keys.push(asset)
    } catch { /* ignore unrelated legacy entries */ }
  }
  return keys
}
export function backupTrack(journal: BackupJournal, role: string, requestId?: string): BackupTrack {
  return journal.tracks[role] ??= { requestId: requestId || crypto.randomUUID() }
}

// Native PHAsset identity + modification date + destination; never derive from filename.
export async function stableBackupIdentity(scope: string, asset: string, role: string) {
  const bytes = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(JSON.stringify([scope, asset, role])))
  const hex = Array.from(new Uint8Array(bytes), n => n.toString(16).padStart(2, '0')).join('')
  return { stem: 'Live-' + hex.slice(0, 32), requestId: [hex.slice(0,8),hex.slice(8,12),hex.slice(12,16),hex.slice(16,20),hex.slice(20,32)].join('-') }
}
