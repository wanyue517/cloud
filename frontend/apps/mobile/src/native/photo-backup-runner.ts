import { reactive } from 'vue'
import { Network } from '@capacitor/network'
import { getAccessToken } from '@repo/session/auth'
import { canWriteInRole } from '@repo/drive-core/categories'
import { accountApi } from '@/api/account'
import { mobileDriveApi } from '@/api/drive'
import { getServerOrigin } from './server-config'
import { onAppStateChange } from './lifecycle'
import { supportsNativeLivePhoto, listBackupAssets, readBackupStatus, uploadBackupAsset } from './live-photo'
import { backupLedgerScope, loadBackedUpLedger, loadPhotoBackupConfig, markBackedUpFingerprints, savePhotoBackupConfig, shouldRunAutoBackup } from './photo-backup'

export const backupRun = reactive({ running: false, message: '', revision: 0 })
let active = true
let controller: AbortController | undefined
const scanOffsets = new Map<string, number>()
export function accountBackupScope(userId: string) { return JSON.stringify([getServerOrigin(), userId]) }
export function stopPhotoBackup() { controller?.abort() }

export async function runPhotoBackup() {
  const token = getAccessToken()
  if (!active || !token || backupRun.running || !supportsNativeLivePhoto()) return
  backupRun.running = true
  const abort = new AbortController()
  controller = abort
  const server = getServerOrigin()
  const sameSession = () => active && token === getAccessToken() && server === getServerOrigin()
  const guardTimer = setInterval(() => { if (!sameSession()) abort.abort() }, 500)
  try {
    const profile = await accountApi.me()
    if (!sameSession()) return
    const scope = accountBackupScope(profile.id)
    const config = loadPhotoBackupConfig(scope)
    if (!config.enabled || !config.targetSpaceId || config.selectedAlbums.length === 0) return
    const allowed = async () => {
      if (!sameSession() || abort.signal.aborted) return false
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
    if (!target || target.kind === 'PRIVATE' || target.privateEnabled || !canWriteInRole(target.role)) {
      backupRun.message = '备份目标不可写或属于私密空间，请重新选择'; return
    }
    const ledgerScope = backupLedgerScope(scope, config.targetSpaceId, config.targetParentId)
    const ledger = loadBackedUpLedger(ledgerScope)
    let offset = scanOffsets.get(ledgerScope) ?? 0, uploaded = 0, failed = 0, pages = 0
    // Bound one foreground run; the next scan will skip confirmed assets.
    while (uploaded < 20 && pages++ < 5 && await allowed()) {
      const page = await listBackupAssets(config.selectedAlbums, offset)
      if (!page.items.length) { scanOffsets.delete(ledgerScope); break }
      for (const item of page.items) {
        if (uploaded >= 20 || !await allowed()) break
        offset++
        scanOffsets.set(ledgerScope, offset)
        if (ledger.has(item.key)) continue
        backupRun.message = `正在增量备份 · 已完成 ${uploaded} 项`
        try {
          await uploadBackupAsset(item, config.targetSpaceId, config.targetParentId || '0', abort.signal)
          // Only a completed upload (including Live Photo pairing) is durable.
          markBackedUpFingerprints([item.key], ledgerScope)
          ledger.add(item.key)
          savePhotoBackupConfig({ lastRunAt: new Date().toISOString() }, scope)
          uploaded++
          backupRun.revision++
        } catch (error) {
          if (abort.signal.aborted || !sameSession()) break
          failed++
          backupRun.message = error instanceof Error ? error.message : '照片备份失败'
          // Avoid repeated costly failures when storage or authorization is unavailable.
          if (failed >= 3) break
        }
      }
      if (failed >= 3 || abort.signal.aborted || uploaded >= 20) break
      if (!await allowed()) break
      if (!page.more) { scanOffsets.delete(ledgerScope); break }
    }
    if (sameSession() && !abort.signal.aborted) backupRun.message = `本轮完成 ${uploaded} 项，失败 ${failed} 项`
  } catch (error) {
    if (!abort.signal.aborted) backupRun.message = error instanceof Error ? error.message : '备份失败'
  } finally {
    clearInterval(guardTimer)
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
    if (value) void runPhotoBackup()
    else stopPhotoBackup()
  })
  const timer = setInterval(() => { if (active) void runPhotoBackup() }, 120_000)
  void runPhotoBackup()
  return () => { active = false; stopPhotoBackup(); clearInterval(timer); unsubscribe() }
}
