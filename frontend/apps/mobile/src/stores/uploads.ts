import { computed, reactive } from 'vue'
import { showConfirmDialog, showToast } from '@/lib/feedback'
import { formatBytes } from '@repo/drive-core/format'
import { createUploadQueue, type UploadQueueItem } from '@repo/drive-core/upload-queue'
import { getPrivateSpaceToken, isTrackedPrivateSpace, onPrivateSessionChange } from '@repo/session/private-session'
import { mobileDriveApi } from '@/api/drive'
import type { BackupConflict } from '@/native/photo-backup'
import { networkPrefs, networkStatus, shouldConfirmUploadOnNetwork } from '@/lib/network'
import { executeChunkedUpload } from '@/lib/upload-engine'
import { setActiveUploadCount } from '@/stores/mobile-ui'
import { spacesState } from '@/stores/spaces'
import { onAppStateChange } from '@/native/lifecycle'
import { getServerOrigin } from '@/native/server-config'
import {
  beginNativeUploadLease,
  cancelNativeManualUpload,
  clearFinishedNativeManualUploads,
  endNativeUploadLease,
  listNativeManualUploads,
  lockNativePrivateManualUploads,
  pauseAllNativeManualUploads,
  pauseNativeManualUpload,
  previewNativeManualUpload,
  resumeNativeManualUpload,
  retryAllNativeManualUploads,
  stageNativeManualUpload,
  supportsNativeLivePhoto,
  type NativeManualUploadItem,
} from '@/native/live-photo'

export interface UploadCompleteEvent {
  spaceId: string
  parentId: string
  name: string
}

type CompleteListener = (event: UploadCompleteEvent) => void

const completeListeners = new Set<CompleteListener>()
const fileCompletion = new WeakMap<File, (file: File, skipped: boolean) => void>()
const backupOptions = new WeakMap<File, { conflict: BackupConflict; scope: string }>()
const manualConflictOverrides = new WeakMap<File, 'KEEP_BOTH' | 'REPLACE'>()

let jsQueueItems: UploadQueueItem[] = []
let nativeQueueItems: UploadQueueItem[] = []

export const uploadState = reactive<{
  items: UploadQueueItem[]
  offlinePausedIds: string[]
  backgroundPausedIds: string[]
}>({
  items: [],
  offlinePausedIds: [],
  backgroundPausedIds: [],
})

let nativeUploadLeaseHeld = false
let appInBackground = false

function isPrivateSpaceId(spaceId: string): boolean {
  return isTrackedPrivateSpace(spaceId) || spacesState.all.some(s => s.id === spaceId && s.kind === 'PRIVATE')
}

function toQueueItem(raw: NativeManualUploadItem): UploadQueueItem {
  // Placeholder File reference satisfies UploadQueueItem type & reports accurate file.size; native manager owns the persisted file on disk.
  const placeholder = (typeof File !== 'undefined'
    ? new File([], raw.name, { type: raw.mimeType || 'application/octet-stream' })
    : ({ name: raw.name, size: raw.size, type: raw.mimeType } as unknown as File))
  if (typeof File !== 'undefined') {
    try { Object.defineProperty(placeholder, 'size', { value: raw.size }) } catch { /* ignore */ }
  }
  return {
    id: raw.id,
    file: placeholder,
    name: raw.name,
    spaceId: raw.spaceId,
    parentId: raw.parentId,
    status: raw.status,
    percent: raw.percent,
    message: raw.error || raw.message || '',
    attempts: raw.attempts || 0,
  }
}

function emitCompleted(event: UploadCompleteEvent) {
  for (const listener of completeListeners) {
    try {
      listener(event)
    } catch {
      // isolate subscriber errors
    }
  }
}

function syncMergedItems() {
  const merged = [...nativeQueueItems, ...jsQueueItems]
  uploadState.items = merged
  const active = merged.filter(i => i.status === 'uploading' || i.status === 'queued').length
  setActiveUploadCount(active)
  const activeJs = jsQueueItems.filter(i => i.status === 'uploading' || i.status === 'queued').length
  syncNativeUploadLease(activeJs)
}

function syncNativeUploadLease(activeCount: number) {
  if (activeCount > 0 && !nativeUploadLeaseHeld) {
    nativeUploadLeaseHeld = true
    void beginNativeUploadLease().catch(() => { nativeUploadLeaseHeld = false })
  } else if (activeCount === 0 && nativeUploadLeaseHeld) {
    nativeUploadLeaseHeld = false
    void endNativeUploadLease().catch(() => {})
  }
}

export async function hydrateNativeManualUploads(): Promise<void> {
  if (!supportsNativeLivePhoto()) return
  try {
    const items = await listNativeManualUploads()
    nativeQueueItems = items.map(toQueueItem)
    syncMergedItems()
  } catch {
    // ignore on unsupported environments
  }
}

const storage =
  typeof globalThis.localStorage !== 'undefined' ? globalThis.localStorage : null

const queue = createUploadQueue(
  async (item, onProgress, signal) => {
    const backup = backupOptions.get(item.file)
    const manualConflict = manualConflictOverrides.get(item.file)
    const effectiveConflict = backup?.conflict ?? manualConflict
    const fileId = await executeChunkedUpload(
      {
        getSession: (id, sig) => mobileDriveApi.getUploadSession(id, sig),
        createSession: (payload, sig, requestId) => {
          // For manual conflict resolution (KEEP_BOTH / REPLACE), strip expectedSha256 so backend strictly
          // renames or replaces by name without hash-skipping.
          const finalPayload = manualConflict ? { ...payload, expectedSha256: undefined } : payload
          return mobileDriveApi.createUploadSession(finalPayload, sig, requestId, effectiveConflict)
        },
        uploadChunk: (id, idx, blob, name, onChunk, sig) =>
          mobileDriveApi.uploadChunk(id, idx, blob, name, onChunk, sig),
        completeSession: (id, sig) => mobileDriveApi.completeUploadSession(id, sig, undefined, effectiveConflict),
        uploadDirect: (session, file, progress, sig) => mobileDriveApi.uploadDirect(session, file, progress, sig),
        cancelSession: id => mobileDriveApi.cancelUploadSession(id),
        storage,
      },
      {
        spaceId: item.spaceId,
        parentId: item.parentId,
        file: item.file,
        name: item.name,
        backupScope: backup?.scope,
        onProgress,
        signal,
      },
    )
    const completed = fileCompletion.get(item.file)
    if (completed) {
      fileCompletion.delete(item.file)
      try { completed(item.file, !fileId) } catch { showToast('文件已上传，但备份记录保存失败') }
    }
    backupOptions.delete(item.file)
    manualConflictOverrides.delete(item.file)
    if (!fileId && backup) return
    emitCompleted({ spaceId: item.spaceId, parentId: item.parentId, name: item.name })
  },
  items => {
    const prevById = new Map(jsQueueItems.map(i => [i.id, i.status]))
    jsQueueItems = items
    syncMergedItems()
    if (appInBackground) {
      const newlyErrored = items
        .filter(i => i.status === 'error' && prevById.get(i.id) === 'uploading')
        .map(i => i.id)
      if (newlyErrored.length > 0) {
        uploadState.backgroundPausedIds = Array.from(new Set([...uploadState.backgroundPausedIds, ...newlyErrored]))
      }
    }
  },
)

export const activeUploadItems = computed(() =>
  uploadState.items.filter(i => i.status === 'uploading' || i.status === 'queued'),
)

export const pausedOrFailedUploadItems = computed(() =>
  uploadState.items.filter(i => i.status === 'paused' || i.status === 'error'),
)

export function isUploadConflictTask(item: Pick<UploadQueueItem, 'status' | 'message'>): boolean {
  return item.status === 'error' && Boolean(item.message && item.message.includes('同名'))
}

export const conflictUploadItems = computed(() =>
  pausedOrFailedUploadItems.value.filter(isUploadConflictTask),
)

export const completedUploadItems = computed(() =>
  uploadState.items.filter(i => i.status === 'completed' || i.status === 'cancelled'),
)

export function onUploadCompleted(listener: CompleteListener): () => void {
  completeListeners.add(listener)
  return () => completeListeners.delete(listener)
}

async function enqueueToNativePersistentQueue(spaceId: string, parentId: string, entries: Array<{ file: File; name: string }>) {
  const serverOrigin = getServerOrigin()
  const isPrivate = isPrivateSpaceId(spaceId)
  const privateToken = isPrivate ? getPrivateSpaceToken(spaceId) : undefined
  for (const { file, name } of entries) {
    try {
      const items = await stageNativeManualUpload({
        spaceId,
        parentId,
        file,
        name,
        isPrivate,
        serverOrigin,
        privateToken,
      })
      nativeQueueItems = items.map(toQueueItem)
      syncMergedItems()
    } catch {
      // Fallback to in-memory JS queue if staging fails unexpectedly
      queue.enqueue([{ file, name, spaceId, parentId }])
    }
  }
}

export async function enqueueFilesWithGuard(
  spaceId: string,
  parentId: string,
  files: File[],
  onCompleted?: (file: File, skipped: boolean) => void,
  backup?: { conflict: BackupConflict; scope: string },
): Promise<boolean> {
  if (files.length === 0) return false
  if (!networkStatus.online) {
    showToast('当前处于离线状态，恢复网络后再上传')
    return false
  }
  if (shouldConfirmUploadOnNetwork(networkPrefs, networkStatus)) {
    const totalBytes = files.reduce((sum, f) => sum + f.size, 0)
    try {
      await showConfirmDialog({
        title: '移动网络上传提醒',
        message: `当前为移动网络，仍要上传 ${files.length} 个文件（共 ${formatBytes(totalBytes)}）吗？`,
        confirmButtonText: '继续上传',
        cancelButtonText: '取消',
      })
    } catch {
      return false
    }
  }
  // On iOS native, hand off normal manual uploads to persistent native URLSessionConfiguration.background
  // so uploads continue beyond 30s in background and survive app termination.
  if (supportsNativeLivePhoto() && !backup && !onCompleted) {
    void enqueueToNativePersistentQueue(spaceId, parentId, files.map(file => ({ file, name: file.name })))
    return true
  }
  if (onCompleted) for (const file of files) fileCompletion.set(file, onCompleted)
  // Different File instances with identical metadata must never share a resume session.
  if (backup) for (const file of files) backupOptions.set(file, { ...backup, scope: backup.scope + ':' + crypto.randomUUID() })
  queue.enqueue(files.map(file => ({ file, name: file.name, spaceId, parentId })))
  return true
}

export function enqueueNamedFile(spaceId: string, parentId: string, file: File, customName?: string) {
  const name = customName || file.name
  if (supportsNativeLivePhoto()) {
    void enqueueToNativePersistentQueue(spaceId, parentId, [{ file, name }])
    return
  }
  queue.enqueue([{ file, name, spaceId, parentId }])
}

function isNativeTaskId(id: string): boolean {
  return id.startsWith('native-')
}

export function pauseUploadTask(id: string) {
  if (isNativeTaskId(id)) {
    void pauseNativeManualUpload(id).catch(() => {})
    return
  }
  queue.pause(id)
}

export function resumeUploadTask(id: string) {
  uploadState.offlinePausedIds = uploadState.offlinePausedIds.filter(i => i !== id)
  uploadState.backgroundPausedIds = uploadState.backgroundPausedIds.filter(i => i !== id)
  if (isNativeTaskId(id)) {
    const target = nativeQueueItems.find(i => i.id === id)
    const token = target && isPrivateSpaceId(target.spaceId) ? getPrivateSpaceToken(target.spaceId) : undefined
    if (target && isPrivateSpaceId(target.spaceId) && !token) {
      showToast('私密空间已锁定，请先解锁后再重试')
      return
    }
    void resumeNativeManualUpload(id, token).catch(() => {})
    return
  }
  queue.resume(id)
}

export async function retryAllUploadTasks(): Promise<void> {
  if (!networkStatus.online) {
    showToast('当前处于离线状态，恢复网络后再重试')
    return
  }
  const targets = pausedOrFailedUploadItems.value
  if (targets.length === 0) return

  const vaultToken = getPrivateSpaceToken()
  let skippedLockedPrivate = 0
  let retriedCount = 0

  const nativeTargets = targets.filter(t => isNativeTaskId(t.id))
  if (nativeTargets.length > 0) {
    const lockedCount = nativeTargets.filter(t => isPrivateSpaceId(t.spaceId) && !getPrivateSpaceToken(t.spaceId)).length
    skippedLockedPrivate += lockedCount
    retriedCount += await retryAllNativeManualUploads(vaultToken).catch(() => 0)
  }

  for (const item of targets.filter(t => !isNativeTaskId(t.id))) {
    if (isPrivateSpaceId(item.spaceId) && !getPrivateSpaceToken(item.spaceId)) {
      skippedLockedPrivate++
      continue
    }
    uploadState.offlinePausedIds = uploadState.offlinePausedIds.filter(i => i !== item.id)
    uploadState.backgroundPausedIds = uploadState.backgroundPausedIds.filter(i => i !== item.id)
    queue.resume(item.id)
    retriedCount++
  }

  if (skippedLockedPrivate > 0 && retriedCount === 0) {
    showToast('私密空间已锁定，请先解锁后再重试')
  } else if (skippedLockedPrivate > 0) {
    showToast(`已重试 ${retriedCount} 项，${skippedLockedPrivate} 项私密任务需解锁后重试`)
  } else if (retriedCount > 0) {
    showToast(`已重新开始 ${retriedCount} 个上传任务`)
  }
}

export type UploadConflictDecision = 'KEEP_BOTH' | 'REPLACE' | 'SKIP'

export async function previewLocalUploadTask(item: UploadQueueItem): Promise<{ url: string; revoke: boolean }> {
  if (isNativeTaskId(item.id)) {
    const dataUrl = await previewNativeManualUpload(item.id)
    return { url: dataUrl, revoke: false }
  }
  if (typeof URL !== 'undefined' && item.file instanceof Blob && item.file.size > 0) {
    const mime = item.file.type || ''
    if (mime.startsWith('image/') || /\.(png|jpe?g|gif|webp|bmp|heic|heif)$/i.test(item.name)) {
      return { url: URL.createObjectURL(item.file), revoke: true }
    }
  }
  return { url: '', revoke: false }
}

export async function resolveUploadConflict(
  id: string,
  decision: UploadConflictDecision,
  applyToAll: boolean,
): Promise<void> {
  const targets = applyToAll
    ? [...conflictUploadItems.value]
    : uploadState.items.filter(i => i.id === id)
  if (targets.length === 0) return

  if (decision === 'SKIP') {
    for (const item of targets) cancelUploadTask(item.id)
    showToast(targets.length > 1 ? `已跳过 ${targets.length} 个同名文件` : '已跳过该同名文件')
    return
  }

  if (!networkStatus.online) {
    showToast('当前处于离线状态，恢复网络后再试')
    return
  }

  const vaultToken = getPrivateSpaceToken()
  let skippedLocked = 0
  let resumed = 0

  if (applyToAll) {
    const nativeTargets = targets.filter(t => isNativeTaskId(t.id))
    if (nativeTargets.length > 0) {
      skippedLocked += nativeTargets.filter(t => isPrivateSpaceId(t.spaceId) && !getPrivateSpaceToken(t.spaceId)).length
      resumed += await retryAllNativeManualUploads(vaultToken, decision, true).catch(() => 0)
    }
    for (const item of targets.filter(t => !isNativeTaskId(t.id))) {
      if (isPrivateSpaceId(item.spaceId) && !getPrivateSpaceToken(item.spaceId)) {
        skippedLocked++
        continue
      }
      manualConflictOverrides.set(item.file, decision)
      queue.resume(item.id)
      resumed++
    }
  } else {
    const item = targets[0]!
    if (isPrivateSpaceId(item.spaceId) && !getPrivateSpaceToken(item.spaceId)) {
      showToast('私密空间已锁定，请先解锁后再处理')
      return
    }
    if (isNativeTaskId(item.id)) {
      await resumeNativeManualUpload(item.id, getPrivateSpaceToken(item.spaceId), decision).catch(() => {})
      resumed = 1
    } else {
      manualConflictOverrides.set(item.file, decision)
      queue.resume(item.id)
      resumed = 1
    }
  }

  const actionLabel = decision === 'KEEP_BOTH' ? '自动重命名上传' : '覆盖云端文件'
  if (skippedLocked > 0 && resumed === 0) {
    showToast('私密空间已锁定，请先解锁后再处理')
  } else if (skippedLocked > 0) {
    showToast(`已对 ${resumed} 项执行「${actionLabel}」，${skippedLocked} 项私密任务需解锁后处理`)
  } else if (resumed > 0) {
    showToast(resumed > 1 ? `已对 ${resumed} 项执行「${actionLabel}」` : `已开始${actionLabel}`)
  }
}

export function cancelUploadTask(id: string) {
  uploadState.offlinePausedIds = uploadState.offlinePausedIds.filter(i => i !== id)
  uploadState.backgroundPausedIds = uploadState.backgroundPausedIds.filter(i => i !== id)
  if (isNativeTaskId(id)) {
    void cancelNativeManualUpload(id).catch(() => {})
    return
  }
  queue.cancel(id)
}

export function pauseAllUploadTasks() {
  if (supportsNativeLivePhoto()) {
    void pauseAllNativeManualUploads().catch(() => {})
  }
  queue.abortAll()
}

export function resumeOfflinePausedTasks() {
  const ids = [...uploadState.offlinePausedIds]
  uploadState.offlinePausedIds = []
  for (const id of ids) {
    resumeUploadTask(id)
  }
}

export function clearFinishedUploadTasks() {
  if (supportsNativeLivePhoto()) {
    void clearFinishedNativeManualUploads().catch(() => {})
  }
  queue.clearFinished()
}

let networkListenerBound = false

export function initUploadNetworkBridge() {
  if (networkListenerBound || typeof window === 'undefined') return
  networkListenerBound = true

  if (supportsNativeLivePhoto()) {
    void hydrateNativeManualUploads()
    window.addEventListener('cloudlane-manual-upload-update', (event: Event) => {
      const detail = (event as CustomEvent<NativeManualUploadItem[]>).detail
      if (Array.isArray(detail)) {
        nativeQueueItems = detail.map(toQueueItem)
        syncMergedItems()
      }
    })
    window.addEventListener('cloudlane-manual-upload-completed', (event: Event) => {
      const detail = (event as CustomEvent<UploadCompleteEvent>).detail
      if (detail?.spaceId) emitCompleted(detail)
    })
  }

  onPrivateSessionChange(event => {
    if (event.reason !== 'lock' && event.reason !== 'expired') return
    if (supportsNativeLivePhoto()) {
      void lockNativePrivateManualUploads().catch(() => {})
    }
    for (const item of jsQueueItems) {
      if ((item.status === 'uploading' || item.status === 'queued') && isPrivateSpaceId(item.spaceId)) {
        if (!event.scope || event.scope === item.spaceId) {
          queue.pause(item.id)
        }
      }
    }
  })

  window.addEventListener('offline', () => {
    const running = jsQueueItems
      .filter(i => i.status === 'uploading' || i.status === 'queued')
      .map(i => i.id)
    if (running.length > 0) {
      uploadState.offlinePausedIds = Array.from(new Set([...uploadState.offlinePausedIds, ...running]))
      queue.abortAll()
      showToast('网络已断开，上传任务已自动暂停')
    }
  })

  window.addEventListener('online', () => {
    if (uploadState.offlinePausedIds.length > 0) {
      showToast('网络已恢复，可点击底部胶囊一键续传')
    }
  })

  // iOS background task lease expired while JS upload queue was still running:
  // cleanly pause active JS tasks (preserving uploaded chunks) and auto-resume on foreground return.
  window.addEventListener('cloudlane-upload-bg-expired', () => {
    nativeUploadLeaseHeld = false
    const running = jsQueueItems
      .filter(i => i.status === 'uploading' || i.status === 'queued')
      .map(i => i.id)
    if (running.length > 0) {
      uploadState.backgroundPausedIds = Array.from(new Set([...uploadState.backgroundPausedIds, ...running]))
      for (const id of running) queue.pause(id)
    }
  })

  onAppStateChange(active => {
    appInBackground = !active
    if (!active) {
      const runningCount = jsQueueItems.filter(i => i.status === 'uploading' || i.status === 'queued').length
      if (runningCount > 0) syncNativeUploadLease(runningCount)
      return
    }
    if (supportsNativeLivePhoto()) {
      void hydrateNativeManualUploads()
    }
    // Returning to foreground: auto-resume any JS uploads paused or interrupted by background suspension.
    if (uploadState.backgroundPausedIds.length > 0 && networkStatus.online) {
      const ids = [...uploadState.backgroundPausedIds]
      uploadState.backgroundPausedIds = []
      for (const id of ids) queue.resume(id)
    }
  })
}
