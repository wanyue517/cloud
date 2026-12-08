import { computed, reactive } from 'vue'
import { showConfirmDialog, showToast } from '@/lib/feedback'
import { isLockedError, normalizeErrorMessage } from '@repo/drive-core/errors'
import { createTransferSpeedMeter, formatBytes } from '@repo/drive-core/format'
import { createUploadQueue, type UploadQueueItem } from '@repo/drive-core/upload-queue'
import { getPrivateSpaceToken, isTrackedPrivateSpace, onPrivateSessionChange } from '@repo/session/private-session'
import { mobileDriveApi } from '@/api/drive'
import { request } from '@repo/session/request'
import { setDownloadConcurrency } from '@/stores/downloads'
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
  cleanupNativeSession,
  cleanupPartialLiveNodes,
  clearFinishedNativeManualUploads,
  endNativeUploadLease,
  exportNativePickedAsset,
  listNativeManualUploads,
  lockNativePrivateManualUploads,
  pauseAllNativeManualUploads,
  pauseNativeManualUpload,
  pickNativeMediaItems,
  previewNativeManualUpload,
  resumeNativeManualUpload,
  retryAllNativeManualUploads,
  stageNativeManualUpload,
  supportsNativeLivePhoto,
  uploadNativeMediaItem,
  type LivePhotoPartialState,
  type MediaSelection,
  type NativeManualUploadItem,
  type PickedMediaEntry,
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

interface AlbumTaskRecord {
  id: string
  spaceId: string
  parentId: string
  name: string
  mimeType: string
  size: number
  isLive: boolean
  entry: PickedMediaEntry
  exported: MediaSelection | null
  partialLive: LivePhotoPartialState
  uploadSessionId?: string
  status: UploadQueueItem['status']
  percent: number
  message: string
  attempts: number
  controller: AbortController | null
}

let jsQueueItems: UploadQueueItem[] = []
let nativeQueueItems: UploadQueueItem[] = []
const albumTasks: AlbumTaskRecord[] = []
let albumPumping = false

export const uploadState = reactive<{
  items: UploadQueueItem[]
  offlinePausedIds: string[]
  backgroundPausedIds: string[]
  albumBannerMessage: string
  albumBannerSpaceId: string
  albumBannerParentId: string
}>({
  items: [],
  offlinePausedIds: [],
  backgroundPausedIds: [],
  albumBannerMessage: '',
  albumBannerSpaceId: '',
  albumBannerParentId: '',
})

let nativeUploadLeaseHeld = false
let appInBackground = false

function isPrivateSpaceId(spaceId: string): boolean {
  return isTrackedPrivateSpace(spaceId) || spacesState.all.some(s => s.id === spaceId && s.kind === 'PRIVATE')
}

const nativeSpeedMeters = new Map<string, ReturnType<typeof createTransferSpeedMeter>>()

function toQueueItem(raw: NativeManualUploadItem): UploadQueueItem {
  // Placeholder File reference satisfies UploadQueueItem type & reports accurate file.size; native manager owns the persisted file on disk.
  const placeholder = (typeof File !== 'undefined'
    ? new File([], raw.name, { type: raw.mimeType || 'application/octet-stream' })
    : ({ name: raw.name, size: raw.size, type: raw.mimeType } as unknown as File))
  if (typeof File !== 'undefined') {
    try { Object.defineProperty(placeholder, 'size', { value: raw.size }) } catch { /* ignore */ }
  }
  let speedBps = 0
  let etaSeconds: number | null = null
  const loadedBytes = Math.round((Math.max(0, Math.min(100, raw.percent || 0)) / 100) * (raw.size || 0))
  if (raw.status === 'uploading' && raw.size > 0 && raw.percent < 100 && !(raw.message || '').includes('合并')) {
    let meter = nativeSpeedMeters.get(raw.id)
    if (!meter) {
      meter = createTransferSpeedMeter()
      nativeSpeedMeters.set(raw.id, meter)
    }
    const sample = meter.sample(loadedBytes, raw.size)
    speedBps = sample.speedBps
    etaSeconds = sample.etaSeconds
  } else {
    nativeSpeedMeters.delete(raw.id)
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
    speedBps,
    etaSeconds,
    loadedBytes,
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

function toAlbumQueueItem(task: AlbumTaskRecord): UploadQueueItem {
  const placeholder = (typeof File !== 'undefined'
    ? new File([], task.name, { type: task.mimeType || 'application/octet-stream' })
    : ({ name: task.name, size: task.size, type: task.mimeType } as unknown as File))
  if (typeof File !== 'undefined') {
    try { Object.defineProperty(placeholder, 'size', { value: task.size }) } catch { /* ignore */ }
  }
  return {
    id: task.id,
    file: placeholder,
    name: task.name,
    spaceId: task.spaceId,
    parentId: task.parentId,
    status: task.status,
    percent: task.percent,
    message: task.message,
    attempts: task.attempts,
  }
}

function updateAlbumBanner() {
  const active = albumTasks.filter(t => t.status === 'uploading' || t.status === 'queued')
  if (active.length === 0) {
    uploadState.albumBannerMessage = ''
    uploadState.albumBannerSpaceId = ''
    uploadState.albumBannerParentId = ''
    return
  }
  const current = albumTasks.find(t => t.status === 'uploading') ?? active[0]!
  const batchTasks = albumTasks.filter(
    t => t.spaceId === current.spaceId && t.parentId === current.parentId && t.status !== 'cancelled',
  )
  const doneCount = batchTasks.filter(t => t.status === 'completed').length
  const totalCount = Math.max(batchTasks.length, doneCount + active.length)
  const idx = Math.min(totalCount, doneCount + 1)
  const tag = current.isLive ? '实况' : '相册'
  uploadState.albumBannerSpaceId = current.spaceId
  uploadState.albumBannerParentId = current.parentId
  uploadState.albumBannerMessage = `${tag}上传 ${idx}/${totalCount} · ${current.message || '准备中…'}`
}

const ALBUM_QUEUE_STORAGE_KEY = 'cloudlane:mobile:album-upload-queue:v1'
let albumQueueHydrated = false

function persistAlbumTasks() {
  if (!storage) return
  try {
    // Security invariant: NEVER persist private space tasks to disk.
    // Only persist PHAsset-backed unfinished tasks (assetIdentifier stays valid across app restarts).
    const serializable = albumTasks
      .filter(
        t =>
          !isPrivateSpaceId(t.spaceId) &&
          t.entry.kind === 'asset' &&
          (t.status === 'queued' || t.status === 'uploading' || t.status === 'paused' || t.status === 'error'),
      )
      .slice(0, 500)
      .map(t => ({
        id: t.id,
        spaceId: t.spaceId,
        parentId: t.parentId,
        name: t.name,
        mimeType: t.mimeType,
        size: t.size,
        isLive: t.isLive,
        entry: t.entry,
        partialLive: t.partialLive,
        uploadSessionId: t.uploadSessionId,
        percent: t.percent,
        message: t.message,
        attempts: t.attempts,
      }))
    if (serializable.length === 0) {
      storage.removeItem(ALBUM_QUEUE_STORAGE_KEY)
    } else {
      storage.setItem(ALBUM_QUEUE_STORAGE_KEY, JSON.stringify(serializable))
    }
  } catch {
    // ignore storage quota errors
  }
}

function hydratePersistedAlbumTasks() {
  if (albumQueueHydrated || !storage || !supportsNativeLivePhoto()) return
  albumQueueHydrated = true
  try {
    const raw = storage.getItem(ALBUM_QUEUE_STORAGE_KEY)
    if (!raw) return
    const parsed = JSON.parse(raw)
    if (!Array.isArray(parsed)) return
    const existingIds = new Set(albumTasks.map(t => t.id))
    let restored = 0
    for (const item of parsed) {
      if (!item || typeof item !== 'object' || typeof item.id !== 'string' || existingIds.has(item.id)) continue
      if (isPrivateSpaceId(String(item.spaceId || ''))) continue
      if (!item.entry || item.entry.kind !== 'asset' || typeof item.entry.assetId !== 'string') continue
      albumTasks.push({
        id: item.id,
        spaceId: String(item.spaceId),
        parentId: String(item.parentId ?? '0'),
        name: String(item.name || '相册文件'),
        mimeType: String(item.mimeType || 'application/octet-stream'),
        size: Math.max(0, Number(item.size) || 0),
        isLive: Boolean(item.isLive),
        entry: item.entry,
        exported: null,
        partialLive: item.partialLive && typeof item.partialLive === 'object' ? { ...item.partialLive } : {},
        uploadSessionId: typeof item.uploadSessionId === 'string' && item.uploadSessionId ? item.uploadSessionId : undefined,
        status: 'paused',
        percent: Math.max(0, Math.min(99, Number(item.percent) || 0)),
        message: '应用重启，点击继续上传',
        attempts: Math.max(0, Number(item.attempts) || 0),
        controller: null,
      })
      restored++
    }
    if (restored > 0) syncMergedItems()
  } catch {
    try { storage.removeItem(ALBUM_QUEUE_STORAGE_KEY) } catch { /* ignore */ }
  }
}

function syncMergedItems() {
  const albumItems = albumTasks.map(toAlbumQueueItem)
  const merged = [...albumItems, ...nativeQueueItems, ...jsQueueItems]
  uploadState.items = merged
  const active = merged.filter(i => i.status === 'uploading' || i.status === 'queued').length
  setActiveUploadCount(active)
  const activeJsAndAlbum =
    jsQueueItems.filter(i => i.status === 'uploading' || i.status === 'queued').length +
    albumTasks.filter(i => i.status === 'uploading' || i.status === 'queued').length
  syncNativeUploadLease(activeJsAndAlbum)
  updateAlbumBanner()
  persistAlbumTasks()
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

function isAlbumTaskId(id: string): boolean {
  return id.startsWith('album-')
}

function isAbortLikeError(err: unknown): boolean {
  if (!err || typeof err !== 'object') return false
  const e = err as { name?: string; code?: string }
  return e.name === 'AbortError' || e.name === 'CanceledError' || e.code === 'ERR_CANCELED'
}

function releaseAssetExportedTemp(task: AlbumTaskRecord) {
  // PHAsset-backed tasks can re-export on demand via assetId; never keep 20-60MB temp files on disk when paused/failed.
  if (task.entry.kind === 'asset' && task.exported) {
    const sessionId = task.exported.sessionId
    task.exported = null
    void cleanupNativeSession(sessionId)
  }
}

function pauseAlbumTaskInternal(task: AlbumTaskRecord, reason: string) {
  if (task.status !== 'uploading' && task.status !== 'queued') return
  task.status = 'paused'
  task.message = reason
  if (task.controller) {
    task.controller.abort()
    task.controller = null
  }
  releaseAssetExportedTemp(task)
}

function isCloudPhotoThrottleError(err: unknown): boolean {
  const msg = normalizeErrorMessage(err, '')
  return /CloudPhotoLibrary|PHPhotosErrorDomain|iCloud/i.test(msg)
}

async function pumpAlbumQueue() {
  if (albumPumping) return
  albumPumping = true
  let consecutiveCloudErrors = 0
  try {
    while (true) {
      const next = albumTasks.find(t => t.status === 'queued')
      if (!next) break
      if (!networkStatus.online) {
        const queued = albumTasks.filter(t => t.status === 'queued')
        for (const t of queued) {
          pauseAlbumTaskInternal(t, '网络已断开，恢复后可继续')
          if (!uploadState.offlinePausedIds.includes(t.id)) uploadState.offlinePausedIds.push(t.id)
        }
        syncMergedItems()
        break
      }
      if (isPrivateSpaceId(next.spaceId) && !getPrivateSpaceToken(next.spaceId)) {
        pauseAlbumTaskInternal(next, '私密空间已锁定，解锁后可继续')
        syncMergedItems()
        continue
      }

      next.status = 'uploading'
      next.attempts += 1
      next.controller = new AbortController()
      const signal = next.controller.signal
      next.percent = Math.max(next.percent, 2)
      next.message = next.entry.kind === 'asset'
        ? '正在准备原件…'
        : '准备上传…'
      syncMergedItems()

      try {
        let exported = next.exported
        if (!exported) {
          if (next.entry.kind === 'asset') {
            exported = await exportNativePickedAsset(next.entry.assetId)
            if (signal.aborted) {
              await cleanupNativeSession(exported.sessionId)
              continue
            }
            next.exported = exported
            if (exported.kind === 'live') next.isLive = true
          } else {
            exported = next.entry
            next.exported = exported
          }
        }

        await uploadNativeMediaItem(
          exported,
          next.spaceId,
          next.parentId,
          (percent, stage) => {
            if (next.status !== 'uploading') return
            next.percent = percent
            next.message = stage
            syncMergedItems()
          },
          signal,
          next.partialLive,
          {
            uploadSessionId: next.uploadSessionId,
            onSessionId: (sid) => {
              next.uploadSessionId = sid
              persistAlbumTasks()
            },
          },
        )

        next.status = 'completed'
        next.percent = 100
        next.message = next.isLive ? '实况照片上传完成' : '上传完成'
        next.controller = null
        consecutiveCloudErrors = 0
        if (next.exported) {
          await cleanupNativeSession(next.exported.sessionId)
          next.exported = null
        }
        syncMergedItems()
        emitCompleted({ spaceId: next.spaceId, parentId: next.parentId, name: next.name })
      } catch (err) {
        next.controller = null
        releaseAssetExportedTemp(next)
        const statusNow = next.status as UploadQueueItem['status']
        if (statusNow === 'paused' || statusNow === 'cancelled') {
          syncMergedItems()
          continue
        }
        if (isLockedError(err) && isPrivateSpaceId(next.spaceId)) {
          for (const t of albumTasks) {
            if ((t.status === 'uploading' || t.status === 'queued') && isPrivateSpaceId(t.spaceId)) {
              pauseAlbumTaskInternal(t, '私密空间已锁定，解锁后可继续')
            }
          }
          syncMergedItems()
          continue
        }
        if (!networkStatus.online || appInBackground || isAbortLikeError(err)) {
          const reason = !networkStatus.online
            ? '网络中断，恢复后可继续'
            : '应用切入后台，回到前台自动继续'
          next.status = 'paused'
          next.message = reason
          const targetBucket = !networkStatus.online
            ? uploadState.offlinePausedIds
            : uploadState.backgroundPausedIds
          if (!targetBucket.includes(next.id)) targetBucket.push(next.id)
          for (const t of albumTasks) {
            if (t.status === 'queued') {
              pauseAlbumTaskInternal(t, reason)
              if (!targetBucket.includes(t.id)) targetBucket.push(t.id)
            }
          }
          syncMergedItems()
          break
        }
        if (isCloudPhotoThrottleError(err)) {
          consecutiveCloudErrors += 1
          if (consecutiveCloudErrors >= 2) {
            const reason = 'iCloud 原件下载繁忙，已自动暂停，稍后点击继续'
            next.status = 'paused'
            next.message = reason
            for (const t of albumTasks) {
              if (t.status === 'queued') {
                pauseAlbumTaskInternal(t, reason)
              }
            }
            syncMergedItems()
            showToast('iCloud 下载繁忙，剩余任务已自动暂停，稍后可一键继续')
            break
          }
          next.status = 'error'
          next.message = 'iCloud 原件下载繁忙，可稍后重试'
          syncMergedItems()
          // Cool down 2s before next item so we don't hammer cloudphotod back-to-back.
          await new Promise(resolve => setTimeout(resolve, 2000))
          continue
        }
        consecutiveCloudErrors = 0
        next.status = 'error'
        next.message = normalizeErrorMessage(err, '上传失败')
        syncMergedItems()
      }
    }
  } finally {
    albumPumping = false
    syncMergedItems()
  }
}

export async function enqueueNativeAlbumUpload(
  spaceId: string,
  parentId: string,
  onPreparingHint?: (message: string) => void,
): Promise<{ enqueued: number; errors: string[]; cancelled: boolean }> {
  if (!supportsNativeLivePhoto()) throw new Error('当前设备不支持原生相册选择')
  if (!networkStatus.online) {
    showToast('当前无网络连接，请联网后上传')
    return { enqueued: 0, errors: [], cancelled: true }
  }
  const picked = await pickNativeMediaItems((current, total) => {
    onPreparingHint?.(`正在准备相册原件 ${current}/${total}…`)
  })
  onPreparingHint?.('')
  if (picked.items.length === 0) {
    return { enqueued: 0, errors: picked.errors, cancelled: picked.errors.length === 0 }
  }

  if (shouldConfirmUploadOnNetwork(networkPrefs, networkStatus)) {
    try {
      await showConfirmDialog({
        title: '移动网络上传提醒',
        message: `当前为移动网络，仍要上传 ${picked.items.length} 项照片和视频（约 ${formatBytes(picked.totalBytes)}）吗？`,
        confirmButtonText: '继续上传',
        cancelButtonText: '取消',
      })
    } catch {
      await Promise.all(
        picked.items
          .filter((item): item is MediaSelection => item.kind !== 'asset')
          .map(item => cleanupNativeSession(item.sessionId)),
      )
      return { enqueued: 0, errors: picked.errors, cancelled: true }
    }
  }

  const now = Date.now()
  for (const [idx, entry] of picked.items.entries()) {
    const id = `album-${now}-${idx}-${Math.random().toString(36).slice(2, 7)}`
    const isLive = entry.kind === 'asset' ? entry.mediaKind === 'live' : entry.kind === 'live'
    const name =
      entry.kind === 'asset'
        ? entry.name
        : entry.kind === 'live'
          ? entry.name || `实况照片-${idx + 1}.heic`
          : entry.file.name
    const mimeType =
      entry.kind === 'asset'
        ? entry.mimeType
        : entry.kind === 'live'
          ? entry.photo.mimeType
          : entry.file.mimeType
    const size = entry.kind === 'asset' ? entry.size : 0
    albumTasks.push({
      id,
      spaceId,
      parentId,
      name,
      mimeType,
      size,
      isLive,
      entry,
      exported: entry.kind === 'asset' ? null : entry,
      partialLive: {},
      status: 'queued',
      percent: 0,
      message: isLive ? '实况照片 · 等待上传' : '等待上传',
      attempts: 0,
      controller: null,
    })
  }
  syncMergedItems()
  void pumpAlbumQueue()
  return { enqueued: picked.items.length, errors: picked.errors, cancelled: false }
}

export function pauseUploadTask(id: string) {
  if (isAlbumTaskId(id)) {
    const task = albumTasks.find(t => t.id === id)
    if (task) {
      pauseAlbumTaskInternal(task, '已暂停')
      syncMergedItems()
    }
    return
  }
  if (isNativeTaskId(id)) {
    void pauseNativeManualUpload(id).catch(() => {})
    return
  }
  queue.pause(id)
}

export function resumeUploadTask(id: string) {
  uploadState.offlinePausedIds = uploadState.offlinePausedIds.filter(i => i !== id)
  uploadState.backgroundPausedIds = uploadState.backgroundPausedIds.filter(i => i !== id)
  if (isAlbumTaskId(id)) {
    const task = albumTasks.find(t => t.id === id)
    if (!task) return
    if (isPrivateSpaceId(task.spaceId) && !getPrivateSpaceToken(task.spaceId)) {
      showToast('私密空间已锁定，请先解锁后再重试')
      return
    }
    task.status = 'queued'
    task.message = task.isLive ? '实况照片 · 等待重试' : '等待重试'
    syncMergedItems()
    void pumpAlbumQueue()
    return
  }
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
    if (isAlbumTaskId(item.id)) {
      const task = albumTasks.find(t => t.id === item.id)
      if (task) {
        task.status = 'queued'
        task.message = task.isLive ? '实况照片 · 等待重试' : '等待重试'
        retriedCount++
      }
      continue
    }
    queue.resume(item.id)
    retriedCount++
  }
  if (albumTasks.some(t => t.status === 'queued')) {
    syncMergedItems()
    void pumpAlbumQueue()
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
      if (isAlbumTaskId(item.id)) {
        resumeUploadTask(item.id)
      } else {
        manualConflictOverrides.set(item.file, decision)
        queue.resume(item.id)
      }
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
    } else if (isAlbumTaskId(item.id)) {
      resumeUploadTask(item.id)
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
  if (isAlbumTaskId(id)) {
    const task = albumTasks.find(t => t.id === id)
    if (task) {
      task.status = 'cancelled'
      task.message = '已取消'
      if (task.controller) {
        task.controller.abort()
        task.controller = null
      }
      if (task.exported) {
        void cleanupNativeSession(task.exported.sessionId)
        task.exported = null
      }
      if (task.uploadSessionId) {
        void mobileDriveApi.cancelUploadSession(task.uploadSessionId).catch(() => {})
        task.uploadSessionId = undefined
      }
      if (task.isLive && (task.partialLive.nodeId || task.partialLive.videoId || task.partialLive.posterId)) {
        void cleanupPartialLiveNodes(task.spaceId, task.partialLive)
      }
      syncMergedItems()
    }
    return
  }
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
  for (const task of albumTasks) {
    pauseAlbumTaskInternal(task, '已暂停')
  }
  syncMergedItems()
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
  for (let i = albumTasks.length - 1; i >= 0; i--) {
    const st = albumTasks[i]!.status
    if (st === 'completed' || st === 'cancelled') {
      albumTasks.splice(i, 1)
    }
  }
  syncMergedItems()
  queue.clearFinished()
}

let networkListenerBound = false

export function initUploadNetworkBridge() {
  if (networkListenerBound || typeof window === 'undefined') return
  networkListenerBound = true

  if (supportsNativeLivePhoto()) {
    hydratePersistedAlbumTasks()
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
    let albumChanged = false
    for (const task of albumTasks) {
      if ((task.status === 'uploading' || task.status === 'queued') && isPrivateSpaceId(task.spaceId)) {
        if (!event.scope || event.scope === task.spaceId) {
          pauseAlbumTaskInternal(task, '私密空间已锁定，解锁后可继续')
          albumChanged = true
        }
      }
    }
    if (albumChanged) syncMergedItems()
  })

  window.addEventListener('offline', () => {
    const runningJs = jsQueueItems
      .filter(i => i.status === 'uploading' || i.status === 'queued')
      .map(i => i.id)
    const runningAlbum = albumTasks
      .filter(i => i.status === 'uploading' || i.status === 'queued')
    if (runningJs.length > 0 || runningAlbum.length > 0) {
      uploadState.offlinePausedIds = Array.from(
        new Set([...uploadState.offlinePausedIds, ...runningJs, ...runningAlbum.map(t => t.id)]),
      )
      if (runningJs.length > 0) queue.abortAll()
      for (const task of runningAlbum) pauseAlbumTaskInternal(task, '网络已断开，恢复后可继续')
      if (runningAlbum.length > 0) syncMergedItems()
      showToast('网络已断开，上传任务已自动暂停')
    }
  })

  window.addEventListener('online', () => {
    if (uploadState.offlinePausedIds.length > 0) {
      showToast('网络已恢复，可点击顶部横幅查看并续传')
    }
  })

  // iOS background task lease expired while JS upload queue was still running:
  // cleanly pause active JS/album tasks (preserving uploaded chunks) and auto-resume on foreground return.
  window.addEventListener('cloudlane-upload-bg-expired', () => {
    nativeUploadLeaseHeld = false
    const runningJs = jsQueueItems
      .filter(i => i.status === 'uploading' || i.status === 'queued')
      .map(i => i.id)
    const runningAlbum = albumTasks
      .filter(i => i.status === 'uploading' || i.status === 'queued')
    if (runningJs.length > 0 || runningAlbum.length > 0) {
      uploadState.backgroundPausedIds = Array.from(
        new Set([...uploadState.backgroundPausedIds, ...runningJs, ...runningAlbum.map(t => t.id)]),
      )
      for (const id of runningJs) queue.pause(id)
      for (const task of runningAlbum) pauseAlbumTaskInternal(task, '应用切入后台，回到前台自动继续')
      if (runningAlbum.length > 0) syncMergedItems()
    }
  })

  syncClientTransferConcurrency()

  onAppStateChange(active => {
    appInBackground = !active
    if (!active) {
      const runningCount =
        jsQueueItems.filter(i => i.status === 'uploading' || i.status === 'queued').length +
        albumTasks.filter(i => i.status === 'uploading' || i.status === 'queued').length
      if (runningCount > 0) syncNativeUploadLease(runningCount)
      return
    }
    syncClientTransferConcurrency()
    if (supportsNativeLivePhoto()) {
      void hydrateNativeManualUploads()
    }
    // Returning to foreground: auto-resume any JS/album uploads paused or interrupted by background suspension.
    if (uploadState.backgroundPausedIds.length > 0 && networkStatus.online) {
      const ids = [...uploadState.backgroundPausedIds]
      uploadState.backgroundPausedIds = []
      for (const id of ids) {
        if (isAlbumTaskId(id)) resumeUploadTask(id)
        else queue.resume(id)
      }
    }
  })
}

function syncClientTransferConcurrency() {
  void request
    .get<{ clientUploadConcurrency?: number; clientDownloadConcurrency?: number }>('/v1/public/site-config', undefined, { silent: true })
    .then(cfg => {
      if (cfg?.clientUploadConcurrency) queue.setConcurrency(cfg.clientUploadConcurrency)
      if (cfg?.clientDownloadConcurrency) setDownloadConcurrency(cfg.clientDownloadConcurrency)
    })
    .catch(() => { /* keep default concurrency */ })
}
