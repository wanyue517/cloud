import { reactive } from 'vue'
import { Network } from '@capacitor/network'
import { getAccessToken, getRefreshToken, saveAccessToken, saveRefreshToken } from '@repo/session/auth'
import { canWriteInRole } from '@repo/drive-core/categories'
import { accountBackupScope, prepareMobileAccount, updateBackupSettings } from '@/stores/account-settings'
export { accountBackupScope } from '@/stores/account-settings'
import { mobileDriveApi } from '@/api/drive'
import { getServerOrigin } from './server-config'
import { onAppStateChange, subscribeNativeNetwork } from './lifecycle'
import {
  supportsNativeLivePhoto,
  listBackupAssets,
  readBackupStatus,
  uploadBackupAsset,
  beginNativeBackup,
  endNativeBackup,
  cancelNativeBackupTransfers,
  setBackupNotifications,
  syncNativeBackupConfig,
  drainNativeBackupCompletions,
  clearNativeBackupConfig,
} from './live-photo'
import { listPendingBackupKeys, removeBackupJournal } from './backup-journal'
import type { BackupAsset, BackupCursor } from './live-photo'
import { failureRecord, globalBackupDelay, loadBackupFailures, priorityBackupKeys, saveBackupFailures } from './backup-schedule'
import { backupLedgerScope, loadBackedUpLedger, loadPhotoBackupConfig, markBackedUpFingerprints, shouldRunAutoBackup, skippedBackupKey } from './photo-backup'

export interface BackupActiveTask {
  key: string
  name: string
  percent: number
  phase: 'preparing' | 'uploading' | 'processing'
}

export const backupRun = reactive<{
  running: boolean
  message: string
  bgDiagnostic: string
  revision: number
  activeTasks: BackupActiveTask[]
}>({ running: false, message: '', bgDiagnostic: '', revision: 0, activeTasks: [] })
let active = true
let backgroundExpired = false
let retryAfter = 0
let controller: AbortController | undefined
const scanCursors = new Map<string, BackupCursor>()
let rescanRequested = false
let scanGeneration = 0
let continueTimer: ReturnType<typeof setTimeout> | undefined
function clearContinueTimer() {
  if (continueTimer) { clearTimeout(continueTimer); continueTimer = undefined }
}
export function resetBackupScan() { retryAfter = 0; scanGeneration++; scanCursors.clear(); clearContinueTimer() }
export function restartPhotoBackup() {
  resetBackupScan()
  if (backupRun.running) { rescanRequested = true; stopPhotoBackup() }
  else void runPhotoBackup()
}
export function stopPhotoBackup() {
  clearContinueTimer()
  controller?.abort()
  if (supportsNativeLivePhoto()) void cancelNativeBackupTransfers().catch(() => {})
}

export async function syncNativeBackupSettings(includeLedger = true) {
  if (!supportsNativeLivePhoto()) return
  const token = getAccessToken()
  if (!token) {
    await clearNativeBackupConfig().catch(() => {})
    return
  }
  const profile = await prepareMobileAccount().catch(() => null)
  if (!profile) return
  const scope = accountBackupScope(profile.id)
  const config = loadPhotoBackupConfig(scope)
  const ledgerScope = backupLedgerScope(scope, config.targetSpaceId, config.targetParentId)
  const backedUpKeys = includeLedger && config.targetSpaceId ? [...loadBackedUpLedger(ledgerScope)] : undefined
  await syncNativeBackupConfig({
    enabled: config.enabled,
    serverOrigin: getServerOrigin(),
    targetSpaceId: config.targetSpaceId,
    targetParentId: config.targetParentId || '0',
    albums: config.selectedAlbums,
    order: config.order,
    conflictPolicy: config.conflictPolicy,
    wifiOnly: config.wifiOnly,
    chargingOnly: config.chargingOnly,
    includeLocation: config.includeLocation,
    notificationsEnabled: config.notificationsEnabled,
    ledgerScope,
    accessToken: token,
    refreshToken: getRefreshToken() ?? '',
    backedUpKeys,
  }).catch(() => {})
}

let mergeInFlight: Promise<boolean> | null = null
let nativeInFlightKeys = new Set<string>()

export function mergeNativeBackgroundCompletions(): Promise<boolean> {
  if (!supportsNativeLivePhoto()) return Promise.resolve(false)
  if (mergeInFlight) return mergeInFlight
  mergeInFlight = (async () => {
    let tokensUpdated = false
    try {
      const drained = await drainNativeBackupCompletions()
      nativeInFlightKeys = new Set(drained.inFlightKeys ?? [])
      if (drained.lastDiagnostic) {
        backupRun.bgDiagnostic = drained.lastDiagnostic
      }
      if (drained.accessToken) {
        saveAccessToken(drained.accessToken)
        tokensUpdated = true
      }
      if (drained.refreshToken) {
        saveRefreshToken(drained.refreshToken)
        tokensUpdated = true
      }
      const keys = [
        ...(drained.completedKeys ?? []),
        ...(drained.skippedKeys ?? []).map(skippedBackupKey),
      ]
      if (drained.ledgerScope && keys.length > 0) {
        markBackedUpFingerprints(keys, drained.ledgerScope)
        if (drained.uploadedCount > 0) {
          void prepareMobileAccount()
            .then(profile => {
              if (profile) updateBackupSettings({ lastRunAt: new Date().toISOString() }, accountBackupScope(profile.id))
            })
            .catch(() => {})
        }
        backupRun.revision++
      }
    } catch {
      // Best-effort sync from native background runner
    }
    return tokensUpdated
  })().finally(() => {
    mergeInFlight = null
  })
  return mergeInFlight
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
  let hitBatchLimit = false
  try {
    const profile = await prepareMobileAccount()
    if (!profile || !sameSession()) return
    await mergeNativeBackgroundCompletions()
    const scope = accountBackupScope(profile.id)
    const config = loadPhotoBackupConfig(scope)
    void syncNativeBackupSettings(true)
    if (!config.enabled || !config.targetSpaceId || config.selectedAlbums.length === 0) return
    const allowed = async () => {
      if (!sameSession() || backgroundExpired) return false
      const latest = loadPhotoBackupConfig(scope)
      if (!latest.enabled || latest.targetSpaceId !== config.targetSpaceId || latest.targetParentId !== config.targetParentId ||
          latest.order !== config.order || latest.conflictPolicy !== config.conflictPolicy || latest.includeLocation !== config.includeLocation ||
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
    const scanKey = JSON.stringify([ledgerScope, config.order, [...config.selectedAlbums].sort(), config.conflictPolicy])
    const generation = scanGeneration
    const failures = loadBackupFailures(ledgerScope)
    let uploaded = 0, skipped = 0, failed = 0, attempts = 0, pages = 0
    let blocked = false, consecutiveFailures = 0
    const visited = new Set<string>()
    const complete = (key: string) => ledger.has(key) || (config.conflictPolicy === 'SKIP' && ledger.has(skippedBackupKey(key)))
    const canContinue = async () => !blocked && attempts < 20 && await allowed()
    async function process(item: BackupAsset): Promise<boolean> {
      if (blocked || attempts >= 20 || !sameSession() || backgroundExpired) return false
      if (visited.has(item.key)) return true
      if (nativeInFlightKeys.has(item.key)) return true
      visited.add(item.key)
      if (complete(item.key)) {
        if (failures[item.key]) { delete failures[item.key]; saveBackupFailures(ledgerScope, failures) }
        return true
      }
      if (failures[item.key] && failures[item.key]!.due > Date.now()) return true
      if (!await canContinue()) return false
      attempts++
      backupRun.message = `正在备份 · 已完成 ${uploaded} 项`
      const taskRow: BackupActiveTask = reactive({
        key: item.key,
        name: '正在读取照片…',
        percent: 0,
        phase: 'preparing',
      })
      backupRun.activeTasks.push(taskRow)
      try {
        const result = await uploadBackupAsset(
          item,
          config.targetSpaceId,
          config.targetParentId || '0',
          abort.signal,
          ledgerScope,
          loadPhotoBackupConfig(scope).wifiOnly,
          config.conflictPolicy,
          config.includeLocation,
          progress => {
            taskRow.name = progress.name
            taskRow.percent = progress.percent
            taskRow.phase = progress.phase
          },
        )
        const key = result === 'skipped' ? skippedBackupKey(item.key) : item.key
        markBackedUpFingerprints([key], ledgerScope)
        ledger.add(key)
        if (result !== 'skipped') ledger.delete(skippedBackupKey(item.key))
        removeBackupJournal(ledgerScope, item.key)
        if (failures[item.key]) { delete failures[item.key]; saveBackupFailures(ledgerScope, failures) }
        updateBackupSettings({ lastRunAt: new Date().toISOString() }, scope)
        if (result === 'skipped') skipped++
        else uploaded++
        consecutiveFailures = 0
        backupRun.revision++
        void syncNativeBackupSettings(true)
      } catch (error) {
        if (abort.signal.aborted || !sameSession()) return false
        failed++
        const message = error instanceof Error ? error.message : String((error as {message?: string})?.message || '照片备份失败')
        backupRun.message = message
        const delay = globalBackupDelay(error)
        if (delay) {
          retryAfter = Date.now() + delay
          blocked = true
          return false
        }
        failures[item.key] = failureRecord(failures[item.key], message)
        saveBackupFailures(ledgerScope, failures)
        // Allow later assets to continue, but stop on a series of unknown failures.
        if (++consecutiveFailures >= 3) { blocked = true; retryAfter = Date.now() + 30000 }
      } finally {
        const idx = backupRun.activeTasks.findIndex(t => t.key === item.key)
        if (idx >= 0) backupRun.activeTasks.splice(idx, 1)
      }
      return true
    }

    // Resume existing sessions first, only if the asset is still in selected albums.
    const pending = priorityBackupKeys(listPendingBackupKeys(ledgerScope), failures).filter(key => !complete(key))
    if (pending.length && await canContinue()) {
      const page = await listBackupAssets(config.selectedAlbums, config.order, undefined, pending.slice(0, 500))
      for (const item of page.items) { if (!await process(item)) break }
    }
    // Revisit the newest edge every round without discarding the historical cursor.
    if (config.order === 'NEWEST' && scanCursors.has(scanKey) && await canContinue()) {
      const head = await listBackupAssets(config.selectedAlbums, config.order)
      for (const item of head.items) { if (!await process(item)) break }
    }
    let cursor = scanCursors.get(scanKey)
    while (pages++ < 5 && await canContinue()) {
      const page = await listBackupAssets(config.selectedAlbums, config.order, cursor)
      if (!page.items.length) { if (generation === scanGeneration) scanCursors.delete(scanKey); break }
      let consumed = true
      for (const item of page.items) {
        if (!await process(item)) { consumed = false; break }
        cursor = { id: item.id, time: item.time ?? null }
        if (generation === scanGeneration) scanCursors.set(scanKey, cursor)
      }
      if (!consumed || blocked) break
      if (!page.more) { if (generation === scanGeneration) scanCursors.delete(scanKey); break }
    }
    if (sameSession() && !backgroundExpired && !blocked) {
      outcome = 'finished'
      hitBatchLimit = attempts >= 20
      backupRun.message = `本轮完成 ${uploaded} 项，跳过 ${skipped} 项，失败 ${failed} 项${Object.keys(failures).length ? ' · 待重试 ' + Object.keys(failures).length + ' 项' : ''}`
    }

  } catch (error) {
    if (!abort.signal.aborted) backupRun.message = error instanceof Error ? error.message : '备份失败'
  } finally {
    clearInterval(guardTimer)
    if (nativeStarted) await endNativeBackup(outcome).catch(() => {})
    if (controller === abort) controller = undefined
    backupRun.activeTasks.splice(0, backupRun.activeTasks.length)
    backupRun.running = false
    backupRun.revision++
    if (rescanRequested) {
      rescanRequested = false
      void runPhotoBackup()
    } else if (hitBatchLimit && active && !abort.signal.aborted) {
      clearContinueTimer()
      continueTimer = setTimeout(() => {
        continueTimer = undefined
        if (active) void runPhotoBackup()
      }, 1500)
    }
  }
}

export function startPhotoBackupRunner() {
  if (!supportsNativeLivePhoto()) return () => {}
  active = true
  const unsubscribe = onAppStateChange(value => {
    active = value
    if (value) {
      if (backupRun.running) rescanRequested = true
      void mergeNativeBackgroundCompletions().then(() => runPhotoBackup())
    } else {
      // 切后台瞬间立即停止前台 JS 引擎与原生分片传输，避免与原生后台引擎并发重复上传
      stopPhotoBackup()
      void syncNativeBackupSettings(true)
    }
  })
  const unsubscribeNet = subscribeNativeNetwork((connected) => {
    if (connected && active && !backupRun.running) {
      void runPhotoBackup()
    }
  })
  const reset = () => { retryAfter = 0; resetBackupScan(); rescanRequested = false; void setBackupNotifications(false).catch(() => {}); void clearNativeBackupConfig().catch(() => {}); stopPhotoBackup() }
  const expired = () => { backgroundExpired = true; controller?.abort(); backupRun.message = '已转入系统后台继续备份' }
  const tokenRefreshed = () => { void syncNativeBackupSettings(false) }
  const nativeUpdated = () => { void mergeNativeBackgroundCompletions() }
  window.addEventListener('cloudlane-session-reset', reset)
  window.addEventListener('cloudlane-backup-expired', expired)
  window.addEventListener('cloudlane-token-refreshed', tokenRefreshed)
  window.addEventListener('cloudlane-native-backup-updated', nativeUpdated)
  const timer = setInterval(() => { if (active) void runPhotoBackup() }, 120_000)
  void runPhotoBackup()
  return () => { active = false; stopPhotoBackup(); clearInterval(timer); unsubscribe(); unsubscribeNet(); window.removeEventListener('cloudlane-session-reset', reset); window.removeEventListener('cloudlane-backup-expired', expired); window.removeEventListener('cloudlane-token-refreshed', tokenRefreshed); window.removeEventListener('cloudlane-native-backup-updated', nativeUpdated) }
}
