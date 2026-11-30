import { reactive } from 'vue'
import { Network } from '@capacitor/network'
import { getAccessToken } from '@repo/session/auth'
import { canWriteInRole } from '@repo/drive-core/categories'
import { accountBackupScope, prepareMobileAccount, updateBackupSettings } from '@/stores/account-settings'
export { accountBackupScope } from '@/stores/account-settings'
import { mobileDriveApi } from '@/api/drive'
import { getServerOrigin } from './server-config'
import { onAppStateChange } from './lifecycle'
import { supportsNativeLivePhoto, listBackupAssets, readBackupStatus, uploadBackupAsset, beginNativeBackup, endNativeBackup, cancelNativeBackupTransfers, setBackupNotifications } from './live-photo'
import { removeBackupJournal } from './backup-journal'
import { backupLedgerScope, loadBackedUpLedger, loadPhotoBackupConfig, markBackedUpFingerprints, shouldRunAutoBackup, skippedBackupKey } from './photo-backup'

export const backupRun = reactive({ running: false, message: '', revision: 0 })
let active = true
let backgroundExpired = false
let retryAfter = 0
let controller: AbortController | undefined
const scanOffsets = new Map<string, number>()
export function resetBackupScan() { retryAfter = 0; scanOffsets.clear() }
export function stopPhotoBackup() {
  controller?.abort()
  if (supportsNativeLivePhoto()) void cancelNativeBackupTransfers().catch(() => {})
}

export async function runPhotoBackup() {
  const token = getAccessToken()
  if (!active || !token || backupRun.running || Date.now() < retryAfter || !supportsNativeLivePhoto()) return
  backgroundExpired = false
  backupRun.running = true
  const abort = new AbortController()
  controller = abort
  const server = getServerOrigin()
  const sameSession = () => Boolean(getAccessToken()) && server === getServerOrigin() && !abort.signal.aborted
  const guardTimer = setInterval(() => { if (!sameSession()) abort.abort() }, 500)
  let nativeStarted = false
  let outcome = 'interrupted'
  try {
    const profile = await prepareMobileAccount()
    if (!profile || !sameSession()) return
    const scope = accountBackupScope(profile.id)
    const config = loadPhotoBackupConfig(scope)
    if (!config.enabled || !config.targetSpaceId || config.selectedAlbums.length === 0) return
    const allowed = async () => {
      if (!sameSession() || backgroundExpired) return false
      const latest = loadPhotoBackupConfig(scope)
      if (!latest.enabled || latest.targetSpaceId !== config.targetSpaceId || latest.targetParentId !== config.targetParentId ||
          JSON.stringify(latest.selectedAlbums) !== JSON.stringify(config.selectedAlbums)) return false
      const [net, battery] = await Promise.all([Network.getStatus(), readBackupStatus()])
      const state = shouldRunAutoBackup(latest, { online: net.connected, isWifi: net.connectionType === 'wifi', isCharging: battery.charging })
      backupRun.message = battery.authorized ? state.reason || '' : '请授权相册访问'
      return battery.authorized && state.allowed
    }
    if (!await allowed()) return
    const spaces = await mobileDriveApi.spaces()
    const target = spaces.find(s => s.id === config.targetSpaceId)
    if (!target || target.kind === 'PRIVATE' || !canWriteInRole(target.role)) {
      backupRun.message = '备份目标不可写或属于私密空间，请重新选择'; return
    }
    const ledgerScope = backupLedgerScope(scope, config.targetSpaceId, config.targetParentId)
    const ledger = loadBackedUpLedger(ledgerScope)
    if (!sameSession()) return
    await beginNativeBackup(config.notificationsEnabled)
    nativeStarted = true
    if (!sameSession()) return
    let offset = scanOffsets.get(ledgerScope) ?? 0, uploaded = 0, skipped = 0, failed = 0, pages = 0
    let blocked = false
    // Bound one foreground run; the next scan will skip confirmed assets.
    while (uploaded + skipped < 20 && pages++ < 5 && await allowed()) {
      const page = await listBackupAssets(config.selectedAlbums, offset)
      if (!page.items.length) { scanOffsets.delete(ledgerScope); break }
      for (const item of page.items) {
        if (uploaded + skipped >= 20 || !await allowed()) break
        const policy = loadPhotoBackupConfig(scope).conflictPolicy
        if (ledger.has(item.key) || (policy === 'SKIP' && ledger.has(skippedBackupKey(item.key)))) { scanOffsets.set(ledgerScope, ++offset); continue }
        backupRun.message = `正在增量备份 · 已完成 ${uploaded} 项`
        try {
          const result = await uploadBackupAsset(item, config.targetSpaceId, config.targetParentId || '0', abort.signal, ledgerScope, loadPhotoBackupConfig(scope).wifiOnly, policy)
          // Explicit skips are tracked separately, and become eligible again when policy changes.
          const key = result === 'skipped' ? skippedBackupKey(item.key) : item.key
          markBackedUpFingerprints([key], ledgerScope)
          ledger.add(key)
          if (result !== 'skipped') ledger.delete(skippedBackupKey(item.key))
          removeBackupJournal(ledgerScope, item.key)
          scanOffsets.set(ledgerScope, ++offset)
          updateBackupSettings({ lastRunAt: new Date().toISOString() }, scope)
          if (result === 'skipped') skipped++
          else uploaded++
          backupRun.revision++
        } catch (error) {
          if (abort.signal.aborted || !sameSession()) break
          failed++
          backupRun.message = error instanceof Error ? error.message : '照片备份失败'
          // Retain the failed asset at the cursor; do not allocate sessions for later assets on a full queue.
          const status = (error as { httpStatus?: number }).httpStatus
          retryAfter = Date.now() + (status === 429 ? 120_000 : 30_000)
          blocked = true
          break
        }
      }
      if (blocked || abort.signal.aborted || backgroundExpired || uploaded + skipped >= 20) break
      if (!await allowed()) break
      if (!page.more) { scanOffsets.delete(ledgerScope); break }
    }
    if (sameSession() && !backgroundExpired && !blocked) {
      outcome = 'finished'
      backupRun.message = `本轮完成 ${uploaded} 项，跳过 ${skipped} 项，失败 ${failed} 项`
    }
  } catch (error) {
    if (!abort.signal.aborted) backupRun.message = error instanceof Error ? error.message : '备份失败'
  } finally {
    clearInterval(guardTimer)
    if (nativeStarted) await endNativeBackup(outcome).catch(() => {})
    if (controller === abort) controller = undefined
    backupRun.running = false
    backupRun.revision++
  }
}

export function startPhotoBackupRunner() {
  if (!supportsNativeLivePhoto()) return () => {}
  active = true
  const unsubscribe = onAppStateChange(value => {
    active = value
    if (value) { retryAfter = 0; void runPhotoBackup() }
  })
  const reset = () => { retryAfter = 0; scanOffsets.clear(); void setBackupNotifications(false).catch(() => {}); stopPhotoBackup() }
  const expired = () => { backgroundExpired = true; controller?.abort(); backupRun.message = '后台执行时间已结束，返回 App 后自动续传' }
  window.addEventListener('cloudlane-session-reset', reset)
  window.addEventListener('cloudlane-backup-expired', expired)
  const timer = setInterval(() => { if (active) void runPhotoBackup() }, 120_000)
  void runPhotoBackup()
  return () => { active = false; stopPhotoBackup(); clearInterval(timer); unsubscribe(); window.removeEventListener('cloudlane-session-reset', reset); window.removeEventListener('cloudlane-backup-expired', expired) }
}
