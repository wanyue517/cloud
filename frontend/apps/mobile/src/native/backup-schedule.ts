export interface BackupFailure { attempts: number; due: number; message: string }
export type BackupFailures = Record<string, BackupFailure>
const failureKey = (scope: string) => 'cloudlane.backup.failures.v1:' + scope
export function loadBackupFailures(scope: string): BackupFailures {
  try {
    const value = JSON.parse(localStorage.getItem(failureKey(scope)) || '{}')
    return value && typeof value === 'object' && !Array.isArray(value) ? value : {}
  } catch { return {} }
}
export function saveBackupFailures(scope: string, failures: BackupFailures) {
  localStorage.setItem(failureKey(scope), JSON.stringify(failures))
}
export function failureRecord(previous: BackupFailure | undefined, message: string, now = Date.now()): BackupFailure {
  const attempts = (previous?.attempts ?? 0) + 1
  return { attempts, due: now + Math.min(3600000, 30000 * 2 ** Math.min(attempts - 1, 7)), message: message.slice(0, 250) }
}
export function globalBackupDelay(error: unknown): number {
  const e = error as { httpStatus?: number; code?: number | string; message?: string } | null
  const status = Number(e?.httpStatus || e?.code || 0)
  if (status === 429) return 120000
  if ([401,403,408,423,507].includes(status) || status >= 500 && status <= 599 ||
      /network|timeout|timed out|failed to fetch|网络|超时|存储配额|空间不足|上传会话过多|已有原生媒体正在上传|备份记录保存失败|quota/i.test(e?.message || '')) return 30000
  return 0
}
export function priorityBackupKeys(pending: string[], failures: BackupFailures, now = Date.now()) {
  return [...new Set([...pending, ...Object.keys(failures)])].filter(key => !failures[key] || failures[key]!.due <= now)
}
