import { reactive } from 'vue'
import { Network } from '@capacitor/network'
import { getAccessToken, getRefreshToken, saveAccessToken, saveRefreshToken } from '@repo/session/auth'
import { canWriteInRole } from '@repo/drive-core/categories'
import { accountBackupScope, backupSettings, prepareMobileAccount, updateBackupSettings } from '@/stores/account-settings'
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
import { backupLedgerReady, backupLedgerScope, loadBackedUpLedger, loadPhotoBackupConfig, markBackedUpFingerprints, shouldRunAutoBackup, skippedBackupKey } from './photo-backup'

import { restoreBackupLedger } from './photo-backup-sync'
let syncController: AbortController | undefined
export interface BackupActiveTask {
  key: string
  name: string
  percent: number
  phase: 'preparing' | 'hashing' | 'uploading' | 'processing'
}

export const backupRun = reactive<{
  syncing: boolean
  syncPending: boolean
  running: boolean
  message: string
  bgDiagnostic: string
  bgInFlightCount: number
  revision: number
  activeTasks: BackupActiveTask[]
}>({ syncing: false, syncPending: false, running: false, message: '', bgDiagnostic: '', bgInFlightCount: 0, revision: 0, activeTasks: [] })
let active = true
let backgroundExpired = false
let retryAfter = 0
let controller: AbortController | undefined
const scanCursors = new Map<string, BackupCursor>()
let rescanRequested = false
let scanGeneration = 0
let continueTimer: ReturnType<typeof setTimeout> | undefined
let sessionUploaded = 0
let sessionSkipped = 0
let sessionFailed = 0
function resetSessionStats() {
  sessionUploaded = 0
  sessionSkipped = 0
  sessionFailed = 0
}
function clearContinueTimer() {
  if (continueTimer) { clearTimeout(continueTimer); continueTimer = undefined }
}
export function resetBackupScan() { retryAfter = 0; scanGeneration++; scanCursors.clear(); clearContinueTimer(); resetSessionStats() }
export function restartPhotoBackup() {
  resetBackupScan()
  if (backupRun.running) { rescanRequested = true; stopPhotoBackup() }
  else void runPhotoBackup()
}
export function stopPhotoBackup(userInitiated = false) {
  clearContinueTimer()
  const wasRunning = backupRun.running || Boolean(controller)
  controller?.abort()
  if (userInitiated && wasRunning) backupRun.message = '已暂停备份'
  if (supportsNativeLivePhoto()) void cancelNativeBackupTransfers().catch(() => {})
}

export async function syncNativeBackupSettings(includeLedger = true) {
  if (!supportsNativeLivePhoto()) return
  if (!getAccessToken()) {
    await clearNativeBackupConfig().catch(() => {})
    return
  }
  const profile = await prepareMobileAccount().catch(() => null)
  const token = getAccessToken()
  if (!profile || !token) return
  const scope = accountBackupScope(profile.id)
  if (backupSettings.scope !== scope) return
  const config = loadPhotoBackupConfig(scope)
  const ledgerScope = backupLedgerScope(scope, config.targetSpaceId, config.targetParentId)
  const ready = backupLedgerReady(ledgerScope)
  const backedUpKeys = includeLedger && config.targetSpaceId && ready ? [...loadBackedUpLedger(ledgerScope)] : undefined
  await syncNativeBackupConfig({
    enabled: config.enabled && ready && !backupRun.syncing && !backupRun.syncPending,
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
  if (!supportsNativeLivePhoto() || !backupSettings.scope) return Promise.resolve(false)
  if (mergeInFlight) return mergeInFlight
  mergeInFlight = (async () => {
    let tokensUpdated = false
    try {
      const drained = await drainNativeBackupCompletions()
      const belongsToAccount = (value?: string) => {
        try { return !!backupSettings.scope && JSON.parse(value || '[]')[0] === backupSettings.scope } catch { return false }
      }
      const sameConfig = belongsToAccount(drained.configScope)
      nativeInFlightKeys = new Set(sameConfig ? drained.inFlightKeys ?? [] : [])
      backupRun.bgInFlightCount = nativeInFlightKeys.size
      backupRun.bgDiagnostic = sameConfig ? drained.lastDiagnostic || '' : ''
      if (sameConfig && drained.accessToken) {
        saveAccessToken(drained.accessToken)
        tokensUpdated = true
      }
      if (sameConfig && drained.refreshToken) {
        saveRefreshToken(drained.refreshToken)
        tokensUpdated = true
      }
      const keys = [
        ...(drained.completedKeys ?? []),
        ...(drained.skippedKeys ?? []).map(skippedBackupKey),
      ]
      if (drained.ledgerScope && belongsToAccount(drained.ledgerScope) && keys.length > 0) {
        markBackedUpFingerprints(keys, drained.ledgerScope)
        if (drained.uploadedCount > 0) {
          updateBackupSettings({ lastRunAt: new Date().toISOString() }, backupSettings.scope)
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

async function restoreForCurrent(scope: string, config: ReturnType<typeof loadPhotoBackupConfig>, signal: AbortSignal) {
  const destination = backupLedgerScope(scope, config.targetSpaceId, config.targetParentId)
  const current = () => {
    const latest = loadPhotoBackupConfig(scope)
    return Boolean(getAccessToken()) && backupSettings.scope === scope &&
      latest.targetSpaceId === config.targetSpaceId && latest.targetParentId === config.targetParentId
  }
  backupRun.syncing = true
  backupRun.message = '正在同步云端增量记录'
  try {
    await syncNativeBackupSettings(false)
    const count = await restoreBackupLedger(config.targetSpaceId, config.targetParentId || '0', destination, signal, current, message => { backupRun.message = message })
    backupRun.message = count ? `已恢复 ${count} 项备份记录` : '增量记录已同步'
    resetBackupScan()
    return count
  } finally {
    backupRun.syncing = false
    backupRun.revision++
    await syncNativeBackupSettings(true)
  }
}
export async function synchronizePhotoBackup(): Promise<number | null> {
  if (backupRun.syncing || backupRun.syncPending) return null
  if (backupRun.running) {
    backupRun.syncPending = true
    void syncNativeBackupSettings(false)
    return null
  }
  backupRun.syncing = true
  const abort = new AbortController()
  syncController = abort
  try {
    const profile = await prepareMobileAccount()
    if (!profile || !supportsNativeLivePhoto()) throw new Error('请登录并授权相册访问')
    const scope = accountBackupScope(profile.id)
    const config = loadPhotoBackupConfig(scope)
    if (!config.targetSpaceId) throw new Error('请先选择备份目录')
    const status = await readBackupStatus()
    if (!status.authorized) throw new Error('请授权相册访问')
    return await restoreForCurrent(scope, config, abort.signal)
  } catch (error) {
    backupRun.message = error instanceof Error ? error.message : '增量记录同步失败'
    throw error
  } finally {
    if (syncController === abort) syncController = undefined
    backupRun.syncing = false
    backupRun.revision++
  }
}

export async function runPhotoBackup(continuing = false) {
  const token = getAccessToken()
  if (!active || !token || backupRun.running || backupRun.syncing || backupRun.syncPending || Date.now() < retryAfter || !supportsNativeLivePhoto()) return
  if (!continuing) resetSessionStats()
  backgroundExpired = false
  backupRun.running = true
  const abort = new AbortController()
  controller = abort
  const server = getServerOrigin()
  let initialScope = ''
  const sameSession = () => Boolean(getAccessToken()) && server === getServerOrigin() && (!initialScope || backupSettings.scope === initialScope) && !abort.signal.aborted
  const guardTimer = setInterval(() => { if (!sameSession()) abort.abort() }, 500)
  let nativeStarted = false
  let outcome = 'interrupted'
  let hitBatchLimit = false
  try {
    const profile = await prepareMobileAccount()
    if (!profile || !sameSession()) return
    const scope = accountBackupScope(profile.id)
    initialScope = scope
    await mergeNativeBackgroundCompletions()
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
    if (!backupLedgerReady(ledgerScope)) await restoreForCurrent(scope, config, abort.signal)
    const ledger = loadBackedUpLedger(ledgerScope)
    if (!sameSession() || !await allowed() || backupRun.syncPending) return
    await beginNativeBackup(config.notificationsEnabled)
    nativeStarted = true
    if (!sameSession()) return
    backupRun.message = sessionUploaded > 0 ? `正在备份 · 已完成 ${sessionUploaded} 项` : '正在扫描相册…'
    const scanKey = JSON.stringify([ledgerScope, config.order, [...config.selectedAlbums].sort(), config.conflictPolicy])
    const generation = scanGeneration
    const failures = loadBackupFailures(ledgerScope)
    let attempts = 0, pages = 0
    let blocked = false, consecutiveFailures = 0, scanExhausted = false
    const visited = new Set<string>()
    const complete = (key: string) => ledger.has(key) || (config.conflictPolicy === 'SKIP' && ledger.has(skippedBackupKey(key)))
    const canContinue = async () => !blocked && !backupRun.syncPending && attempts < 20 && await allowed()
    async function process(item: BackupAsset): Promise<boolean> {
      if (blocked || backupRun.syncPending || attempts >= 20 || !sameSession() || backgroundExpired) return false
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
      backupRun.message = `正在备份 · 已完成 ${sessionUploaded} 项`
      const taskRow: BackupActiveTask = reactive({
        key: item.key,
        name: '正在读取相册项目…',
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
        if (result === 'skipped') sessionSkipped++
        else sessionUploaded++
        consecutiveFailures = 0
        backupRun.message = `正在备份 · 已完成 ${sessionUploaded} 项`
        backupRun.revision++
        void syncNativeBackupSettings(true)
      } catch (error) {
        if (abort.signal.aborted || !sameSession()) return false
        sessionFailed++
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
      if (!page.items.length) { scanExhausted = true; if (generation === scanGeneration) scanCursors.delete(scanKey); break }
      let consumed = true
      for (const item of page.items) {
        if (!await process(item)) { consumed = false; break }
        cursor = { id: item.id, time: item.time ?? null }
        if (generation === scanGeneration) scanCursors.set(scanKey, cursor)
      }
      if (!consumed || blocked) break
      if (!page.more) { scanExhausted = true; if (generation === scanGeneration) scanCursors.delete(scanKey); break }
    }
    if (sameSession() && !backgroundExpired && !blocked) {
      outcome = scanExhausted && !backupRun.syncPending && !Object.keys(failures).length ? 'finished' : 'interrupted'
      hitBatchLimit = attempts >= 20
      const pendingRetryCount = Object.keys(failures).length
      const bgInFlight = nativeInFlightKeys.size
      if (hitBatchLimit) {
        backupRun.message = `正在备份 · 已完成 ${sessionUploaded} 项，继续处理下一批…`
      } else if (sessionUploaded === 0 && sessionSkipped === 0 && sessionFailed === 0) {
        if (bgInFlight > 0) backupRun.message = `另有 ${bgInFlight} 项正在系统后台传输`
        else if (pendingRetryCount > 0) backupRun.message = `暂无新项 · 待重试 ${pendingRetryCount} 项`
        else backupRun.message = '已是最新，暂无待备份项'
      } else {
        const parts: string[] = []
        if (sessionUploaded > 0) parts.push(`完成 ${sessionUploaded} 项`)
        if (sessionSkipped > 0) parts.push(`跳过 ${sessionSkipped} 项`)
        if (sessionFailed > 0) parts.push(`失败 ${sessionFailed} 项`)
        if (pendingRetryCount > 0) parts.push(`待重试 ${pendingRetryCount} 项`)
        if (bgInFlight > 0) parts.push(`后台传输中 ${bgInFlight} 项`)
        backupRun.message = `本次备份${parts.join(' · ')}`
      }
    }

  } catch (error) {
    if (!abort.signal.aborted) {
      backupRun.message = error instanceof Error ? error.message : '备份失败'
      retryAfter = Date.now() + (globalBackupDelay(error) || 30_000)
    }
  } finally {
    clearInterval(guardTimer)
    if (nativeStarted) await endNativeBackup(outcome).catch(() => {})
    if (controller === abort) controller = undefined
    backupRun.activeTasks.splice(0, backupRun.activeTasks.length)
    backupRun.running = false
    backupRun.revision++
    if (backupRun.syncPending) {
      backupRun.syncPending = false
      void synchronizePhotoBackup().then(() => runPhotoBackup()).catch(() => {})
    } else if (rescanRequested) {
      rescanRequested = false
      void runPhotoBackup()
    } else if (hitBatchLimit && active && !abort.signal.aborted) {
      clearContinueTimer()
      continueTimer = setTimeout(() => {
        continueTimer = undefined
        if (active) void runPhotoBackup(true)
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
      const wasRunning = backupRun.running
      stopPhotoBackup()
      if (wasRunning) backupRun.message = '已转入系统后台继续备份'
      void syncNativeBackupSettings(true)
    }
  })
  const unsubscribeNet = subscribeNativeNetwork((connected) => {
    if (connected && active && !backupRun.running) {
      void runPhotoBackup()
    }
  })
  const reset = () => {
    syncController?.abort()
    backupRun.syncPending = false
    retryAfter = 0
    resetBackupScan()
    rescanRequested = false
    nativeInFlightKeys.clear()
    backupRun.bgInFlightCount = 0
    backupRun.bgDiagnostic = ''
    backupRun.message = ''
    void setBackupNotifications(false).catch(() => {})
    void clearNativeBackupConfig().catch(() => {})
    stopPhotoBackup()
  }
  const expired = () => { backgroundExpired = true; controller?.abort(); backupRun.message = '已转入系统后台继续备份' }
  const tokenRefreshed = () => { void syncNativeBackupSettings(false) }
  const nativeUpdated = () => { void mergeNativeBackgroundCompletions() }
  window.addEventListener('cloudlane-session-reset', reset)
  window.addEventListener('cloudlane-backup-expired', expired)
  window.addEventListener('cloudlane-token-refreshed', tokenRefreshed)
  window.addEventListener('cloudlane-native-backup-updated', nativeUpdated)
  const timer = setInterval(() => { if (active) void runPhotoBackup() }, 120_000)
  void runPhotoBackup()
  return () => { active = false; syncController?.abort(); stopPhotoBackup(); clearInterval(timer); unsubscribe(); unsubscribeNet(); window.removeEventListener('cloudlane-session-reset', reset); window.removeEventListener('cloudlane-backup-expired', expired); window.removeEventListener('cloudlane-token-refreshed', tokenRefreshed); window.removeEventListener('cloudlane-native-backup-updated', nativeUpdated) }
}
