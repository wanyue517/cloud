import { Capacitor, registerPlugin } from '@capacitor/core'
import { Directory, Filesystem } from '@capacitor/filesystem'
import { mobileDriveApi, uploadFileDirect, type DriveNode, type UploadSession } from '@/api/drive'
import { backupTrack, openBackupJournal, stableBackupIdentity, writeBackupJournal, type BackupTrack } from './backup-journal'
import { matchesBackupContent, type BackupConflict, type BackupOrder, type BackupScanIdentity, type BackupSnapshotItem } from './photo-backup'
import type { UploadBackupConflict } from '@/api/drive'

import type { NativeMediaMetadata } from './media-metadata'

interface Resource { path: string; name: string; mimeType: string }
interface Selection { sessionId: string; name?: string; photo: Resource; video: Resource; poster: Resource }
export type MediaSelection = ((Selection & { kind: 'live' }) | { kind: 'file'; sessionId: string; file: Resource }) & { metadata?: NativeMediaMetadata }
export interface PickedAssetRef {
  kind: 'asset'
  assetId: string
  mediaKind: 'live' | 'file'
  name: string
  mimeType: string
  size: number
}
export type PickedMediaEntry = PickedAssetRef | MediaSelection
export interface LivePhotoPartialState {
  stem?: string
  nodeId?: string
  versionId?: string
  videoId?: string
  posterId?: string
}
export type BackupAsset = BackupScanIdentity
export interface BackupCursor { id: string; time: number | null }
export interface BackupAlbum { id: string; title: string; count: number; legacy?: string }
export interface BackupPage { items: BackupAsset[]; more: boolean; cursorVersion: number }
interface LivePhotoBridge {
  backupPermission(): Promise<{ authorized: boolean }>
  backupNotificationPermission(): Promise<{ authorized: boolean }>
  backupDigest(options: { path: string }): Promise<{ sha256: string }>
  backupSetNotifications(options: { enabled: boolean }): Promise<void>
  backupBegin(options: { notificationsEnabled: boolean }): Promise<void>
  backupEnd(options: { state: string }): Promise<void>
  uploadLeaseBegin(): Promise<void>
  uploadLeaseEnd(): Promise<void>
  manualUploadStageBegin(options: {
    id: string
    spaceId: string
    parentId: string
    name: string
    mimeType: string
    size: number
    serverOrigin: string
    isPrivate: boolean
    sha256?: string
  }): Promise<void>
  manualUploadStageAppend(options: { id: string; data: string }): Promise<void>
  manualUploadStageCommit(options: { id: string; privateToken?: string }): Promise<{ items: NativeManualUploadItem[] }>
  manualUploadList(): Promise<{ items: NativeManualUploadItem[] }>
  manualUploadPause(options: { id: string }): Promise<void>
  manualUploadResume(options: { id: string; privateToken?: string; conflictPolicy?: string }): Promise<void>
  manualUploadRetryAll(options: { privateToken?: string; conflictPolicy?: string; onlyConflicts?: boolean }): Promise<{ retried: number }>
  manualUploadPauseAll(): Promise<void>
  manualUploadCancel(options: { id: string }): Promise<void>
  manualUploadClearFinished(): Promise<void>
  manualUploadClearAll(): Promise<void>
  manualUploadLockPrivate(): Promise<void>
  manualUploadPreview(options: { id: string }): Promise<{ dataUrl: string }>
  backupCancelTransfers(): Promise<void>
  backupPutPart(options: { path: string; url: string; key: string; start: number; end: number; wifiOnly: boolean }): Promise<void>
  backupSyncConfig(options: {
    enabled: boolean
    serverOrigin: string
    targetSpaceId: string
    targetParentId: string
    albums: string[]
    order: BackupOrder
    conflictPolicy: BackupConflict
    wifiOnly: boolean
    chargingOnly: boolean
    includeLocation: boolean
    notificationsEnabled: boolean
    ledgerScope: string
    accessToken: string
    refreshToken: string
    backedUpKeys?: string[]
  }): Promise<void>
  backupDrainCompleted(): Promise<{
    ledgerScope: string
    configScope?: string
    completedKeys: string[]
    skippedKeys: string[]
    inFlightKeys?: string[]
    uploadedCount: number
    lastDiagnostic?: string
    accessToken?: string
    refreshToken?: string
  }>
  backupClearConfig(): Promise<void>
  backupStatus(): Promise<{ authorized: boolean; charging: boolean }>
  backupAlbums(): Promise<{ albums: BackupAlbum[]; limited: boolean }>
  backupList(options: { albums: string[]; order: BackupOrder; cursor?: BackupCursor; pendingKeys?: string[]; includeIdentity?: boolean; limit: number }): Promise<BackupPage>
  backupExport(options: { id: string; key: string; includeLocation: boolean }): Promise<MediaSelection>
  pick(): Promise<Selection>
  pickMedia(): Promise<{ items: PickedMediaEntry[]; errors: string[] }>
  exportPickedAsset(options: { assetId: string }): Promise<MediaSelection>
  save(options: { sessionId: string; photoName: string; videoName: string }): Promise<void>
  cleanup(options: { sessionId: string }): Promise<void>
  tempCacheStats(): Promise<{ bytes: number; count: number }>
  clearTempCaches(): Promise<void>
  otherCacheStats(): Promise<{ bytes: number; count: number }>
  clearOtherCaches(): Promise<void>
  addListener?(
    eventName: 'pickMediaProgress',
    listenerFunc: (event: { current: number; total: number }) => void,
  ): Promise<{ remove: () => Promise<void> }>
}
const bridge = registerPlugin<LivePhotoBridge>('LivePhoto')
export function supportsNativeLivePhoto(): boolean {
  return Capacitor.isNativePlatform() && Capacitor.getPlatform() === 'ios' && Capacitor.isPluginAvailable('LivePhoto')
}

async function resourceFile(resource: Resource, name: string, maxBytes = 64 * 1024 * 1024): Promise<File> {
  // Read the native file URL directly: WebView file serving can fail before upload starts.
  const { size } = await Filesystem.stat({ path: resource.path })
  if (size <= 0 || size > maxBytes) throw new Error(`原件为空或超出大小限制（${Math.round(maxBytes / 1024 / 1024)} MB）`)
  const chunks: BlobPart[] = []
  const chunkSize = 768 * 1024
  for (let offset = 0; offset < size; offset += chunkSize) {
    const length = Math.min(chunkSize, size - offset)
    const { data } = await Filesystem.readFile({ path: resource.path, offset, length })
    if (typeof data !== 'string') throw new Error('实况临时文件格式无效，请重新选择照片')
    const binary = atob(data)
    if (binary.length !== length) throw new Error('实况临时文件不完整，请重新选择照片')
    const bytes = new Uint8Array(binary.length)
    for (let index = 0; index < binary.length; index++) bytes[index] = binary.charCodeAt(index)
    chunks.push(bytes)
  }
  return new File(chunks, name, { type: resource.mimeType })
}

/** Ordinary videos can be much larger than live tracks: keep only one upload chunk in memory. */
async function uploadResource(
  resource: Resource,
  spaceId: string,
  parentId: string,
  progress: (value: number) => void,
  signal?: AbortSignal,
  resume?: { track: BackupTrack; save: () => void; wifiOnly: boolean; conflict: UploadBackupConflict },
  sessionResume?: { uploadSessionId?: string; onSessionId: (sid: string | undefined) => void },
): Promise<string> {
  if (resume?.track.fileId) {
    // Only journal recovery needs this check, never the normal incremental scan.
    // Preserve an already committed resource and never recreate it on an ambiguous error.
    // Live components may already be hidden by a completed binding. Let the
    // existing immutable pair/source APIs validate them instead of using the
    // ordinary-file versions endpoint (which may require vault access).
    if (resume.conflict !== 'LIVE') {
      const versions = await mobileDriveApi.versions(spaceId, resume.track.fileId, true)
      signal?.throwIfAborted()
      if (!versions.length) throw new Error('已上传资源的版本不存在，请检查云端文件')
    }
    return resume.track.fileId
  }
  const { size } = await Filesystem.stat({ path: resource.path })
  if (size <= 0 || size > 10 * 1024 ** 3) throw new Error('原件为空或超过上传大小限制')
  const readPart = async (start: number, end: number) => {
    const { data } = await Filesystem.readFile({ path: resource.path, offset: start, length: end - start })
    if (typeof data !== 'string') throw new Error('相册临时文件格式无效')
    const binary = atob(data)
    if (binary.length !== end - start) throw new Error('相册临时文件不完整，请重新选择')
    const bytes = new Uint8Array(binary.length)
    for (let index = 0; index < binary.length; index++) bytes[index] = binary.charCodeAt(index)
    return new Blob([bytes], { type: resource.mimeType })
  }
  let session: UploadSession | undefined
  const track = resume?.track
  if (track && resume) {
    const { sha256 } = await bridge.backupDigest({ path: resource.path })
    signal?.throwIfAborted()
    if (track.size !== undefined && (track.size !== size || (track.digest && track.digest !== sha256))) {
      // Never mix old and new chunks, including regenerated Live Photo posters.
      let previous: UploadSession | undefined
      try {
        previous = track.uploadId
          ? await mobileDriveApi.getUploadSession(track.uploadId, signal)
          : await mobileDriveApi.createUploadSession({ spaceId, parentId, name: resource.name, size: track.size, mimeType: resource.mimeType, expectedSha256: track.digest }, signal, track.requestId, resume.conflict)
      } catch (error) {
        if (signal?.aborted || ![404, 410].includes((error as { httpStatus?: number }).httpStatus ?? 0)) throw error
      }
      if (previous?.status === 'SKIPPED') return ''
      if (previous?.status === 'COMPLETED' && previous.fileId) {
        track.fileId = previous.fileId; resume.save(); return previous.fileId
      }
      if (previous && ['QUEUED', 'PROCESSING'].includes(previous.status)) {
        const completed = await mobileDriveApi.completeUploadSession(previous.id, signal, track.digest, resume.conflict)
        if (completed) { track.fileId = completed; resume.save() }
        return completed
      }
      if (previous && !['CANCELLED', 'EXPIRED'].includes(previous.status)) await mobileDriveApi.cancelUploadSession(previous.id)
      track.requestId = crypto.randomUUID()
      track.uploadId = undefined
    }
    track.size = size
    track.digest = sha256
    resume.save()
    if (track.uploadId) {
      try { session = await mobileDriveApi.getUploadSession(track.uploadId, signal) }
      catch (error) {
        if (signal?.aborted || ![404, 410].includes((error as { httpStatus?: number }).httpStatus ?? 0)) throw error
        // Replaying the original request ID may recover an already committed file
        // even after the short-lived session status endpoint has expired.
        track.uploadId = undefined
        resume.save()
      }
    }
    if (session && ['CANCELLED', 'EXPIRED'].includes(session.status)) {
      // Replay the original durable request ID first: an expired session may already own a committed file.
      session = undefined
      track.uploadId = undefined
      resume.save()
    }
  }
  if (!track && sessionResume?.uploadSessionId) {
    try {
      session = await mobileDriveApi.getUploadSession(sessionResume.uploadSessionId, signal)
      if (['CANCELLED', 'EXPIRED'].includes(session.status)) {
        session = undefined
        sessionResume.onSessionId(undefined)
      }
    } catch (error) {
      if (signal?.aborted || ![404, 410].includes((error as { httpStatus?: number }).httpStatus ?? 0)) throw error
      sessionResume.onSessionId(undefined)
    }
  }
  signal?.throwIfAborted()
  if (!session) {
    const payload = { spaceId, parentId, name: resource.name, size, mimeType: resource.mimeType, expectedSha256: track?.digest }
    try { session = await mobileDriveApi.createUploadSession(payload, signal, track?.requestId, resume?.conflict) }
    catch (error) {
      if (!track || !resume || signal?.aborted || ![404, 410].includes((error as { httpStatus?: number }).httpStatus ?? 0)) throw error
      track.requestId = crypto.randomUUID()
      resume.save()
      session = await mobileDriveApi.createUploadSession(payload, signal, track.requestId, resume.conflict)
    }
    if (track && resume) { track.uploadId = session.id; resume.save() }
    else if (sessionResume) { sessionResume.onSessionId(session.id) }
  }
  if (session.status === 'SKIPPED' && resume && resume.conflict !== 'LIVE') return ''
  let fileId = session.fileId || ''
  if (session.status !== 'COMPLETED') {
    const useNativeRangePut = supportsNativeLivePhoto()
    if (!['QUEUED', 'PROCESSING'].includes(session.status)) session = await mobileDriveApi.uploadDirect(session, { size, slice: () => { throw new Error('原生文件必须按块读取') } }, progress, signal, readPart, useNativeRangePut ? async (url, index, start, end, partSignal) => {
      partSignal.throwIfAborted()
      const putPromise = bridge.backupPutPart({ path: resource.path, url, key: `${session!.id}-${index}`, start, end, wifiOnly: resume ? resume.wifiOnly : false })
      await new Promise<void>((resolve, reject) => {
        if (partSignal.aborted) { reject(partSignal.reason ?? new Error('备份已暂停')); return }
        const onAbort = () => reject(partSignal.reason ?? new Error('备份已暂停'))
        partSignal.addEventListener('abort', onAbort, { once: true })
        putPromise.then(
          () => { partSignal.removeEventListener('abort', onAbort); resolve() },
          (err) => { partSignal.removeEventListener('abort', onAbort); reject(err) },
        )
      })
      partSignal.throwIfAborted()
    } : undefined)
    const received = new Set(session.received ?? [])
    for (let index = 0; !['QUEUED', 'PROCESSING'].includes(session.status) && index < session.chunkCount; index++) {
      signal?.throwIfAborted()
      if (!received.has(index)) {
        const chunk = await readPart(index * session.chunkSize, Math.min(size, (index + 1) * session.chunkSize))
        await mobileDriveApi.uploadChunk(session.id, index, chunk, resource.name, () => {}, signal)
      }
      progress(Math.min(99, Math.round((index + 1) / session.chunkCount * 100)))
    }
    fileId = await mobileDriveApi.completeUploadSession(session.id, signal, track?.digest, resume?.conflict)
  }
  if (!fileId && resume && resume.conflict !== 'LIVE') return ''
  if (!fileId) throw new Error('服务端未返回已完成文件')
  if (track && resume) { track.fileId = fileId; resume.save() }
  else if (sessionResume) { sessionResume.onSessionId(undefined) }
  progress(100)
  return fileId
}

/** Upload all original tracks before publishing the immutable pairing. Partial files are retained for recovery. */
let uploadInProgress = false
export async function uploadNativeLivePhoto(
  spaceId: string, parentId: string, progress: (message: string) => void,
  confirm: (bytes: number) => Promise<boolean> = async () => true,
): Promise<boolean> {
  if (uploadInProgress) throw new Error('已有实况照片正在上传，请稍候')
  uploadInProgress = true
  try { return await performUpload(spaceId, parentId, progress, confirm) }
  finally { uploadInProgress = false }
}

async function performUpload(
  spaceId: string, parentId: string,
  progress: (message: string) => void,
  confirm: (bytes: number) => Promise<boolean> = async () => true,
): Promise<boolean> {
  if (!supportsNativeLivePhoto()) throw new Error('请在支持实况的 挽月云盘 iOS App 中使用')
  progress('正在从相册导出实况原件…')
  const selection = await bridge.pick()
  return uploadSelection(selection, spaceId, parentId, progress, confirm)
}

async function uploadSelection(selection: Selection, spaceId: string, parentId: string,
  progress: (message: string) => void, confirm: (bytes: number) => Promise<boolean>, signal?: AbortSignal): Promise<boolean> {
  const uploaded: string[] = []
  try {
    const stem = `Live-${new Date().toISOString().replace(/[:.]/g, '-')}-${selection.sessionId.slice(0, 8)}`
    const photo = await resourceFile(selection.photo, `${stem}.${selection.photo.name.split('.').pop()}`)
    const video = await resourceFile(selection.video, `${stem}.MOV`)
    const poster = await resourceFile(selection.poster, `${stem}.preview.jpg`)
    if (!await confirm(photo.size + video.size + poster.size)) return false
    progress('正在上传照片原件…')
    const nodeId = await uploadFileDirect(spaceId, parentId, photo, value => progress(`正在上传照片原件 ${value}%`), signal)
    uploaded.push(nodeId)
    const versions = await mobileDriveApi.versions(spaceId, nodeId)
    const version = versions[0]?.id
    if (!version) throw new Error('照片版本不存在')
    const videoId = await uploadFileDirect(spaceId, parentId, video, value => progress(`正在上传实况视频 ${value}%`), signal)
    uploaded.push(videoId)
    const posterId = await uploadFileDirect(spaceId, parentId, poster, value => progress(`正在上传兼容预览图 ${value}%`), signal)
    uploaded.push(posterId)
    signal?.throwIfAborted()
    progress('正在绑定实况照片…')
    await mobileDriveApi.pairLivePhoto(spaceId, nodeId, version, videoId, posterId)
    return true
  } catch (error) {
    if (uploaded.length) throw new Error(`${error instanceof Error ? error.message : '上传失败'}；已上传的 ${uploaded.length} 个原件保留在当前目录，可重新上传或手动处理`)
    throw error
  } finally {
    await bridge.cleanup({ sessionId: selection.sessionId }).catch(() => {})
  }
}

export async function pickNativeMediaItems(
  onProgress?: (current: number, total: number) => void,
): Promise<{ items: PickedMediaEntry[]; errors: string[]; totalBytes: number }> {
  if (!supportsNativeLivePhoto()) throw new Error('当前设备不支持原生相册选择')
  let progressHandle: { remove: () => Promise<void> } | null = null
  try {
    if (onProgress && typeof bridge.addListener === 'function') {
      progressHandle = await bridge.addListener('pickMediaProgress', (evt) => {
        if (evt && evt.total > 0) onProgress(evt.current, evt.total)
      }).catch(() => null)
    }
    const selection = await bridge.pickMedia()
    const items = selection.items ?? []
    const errors = [...(selection.errors ?? [])]
    let totalBytes = 0
    for (const item of items) {
      if (item.kind === 'asset') {
        totalBytes += Math.max(0, Number(item.size) || 0)
      } else {
        const resources = item.kind === 'live' ? [item.photo, item.video, item.poster] : [item.file]
        for (const res of resources) {
          try { totalBytes += (await Filesystem.stat({ path: res.path })).size } catch { /* ignore */ }
        }
      }
    }
    return { items, errors, totalBytes }
  } finally {
    await progressHandle?.remove().catch(() => {})
  }
}

export async function exportNativePickedAsset(assetId: string): Promise<MediaSelection> {
  return bridge.exportPickedAsset({ assetId })
}

export async function cleanupNativeSession(sessionId: string): Promise<void> {
  await bridge.cleanup({ sessionId }).catch(() => {})
}

export async function readNativeTempCacheStats(): Promise<{ bytes: number; count: number }> {
  if (!supportsNativeLivePhoto()) return { bytes: 0, count: 0 }
  try {
    const res = await bridge.tempCacheStats()
    return {
      bytes: Math.max(0, Number(res?.bytes) || 0),
      count: Math.max(0, Number(res?.count) || 0),
    }
  } catch {
    return { bytes: 0, count: 0 }
  }
}

export async function clearNativeTempCaches(): Promise<void> {
  if (!supportsNativeLivePhoto()) return
  await bridge.clearTempCaches().catch(() => {})
}

export async function readNativeOtherCacheStats(): Promise<{ bytes: number; count: number }> {
  if (!supportsNativeLivePhoto()) return { bytes: 0, count: 0 }
  try {
    const res = await bridge.otherCacheStats()
    return {
      bytes: Math.max(0, Number(res?.bytes) || 0),
      count: Math.max(0, Number(res?.count) || 0),
    }
  } catch {
    return { bytes: 0, count: 0 }
  }
}

export async function clearNativeOtherCaches(): Promise<void> {
  if (!supportsNativeLivePhoto()) return
  await bridge.clearOtherCaches().catch(() => {})
}

export async function cleanupPartialLiveNodes(spaceId: string, partial: LivePhotoPartialState): Promise<void> {
  const ids = [partial.posterId, partial.videoId, partial.nodeId].filter((id): id is string => Boolean(id))
  for (const id of ids) {
    try {
      await mobileDriveApi.trashNode({ id, spaceId, revision: 0 })
    } catch {
      // Best-effort cleanup of unpaired components
    }
  }
  partial.nodeId = undefined
  partial.versionId = undefined
  partial.videoId = undefined
  partial.posterId = undefined
}

async function savePickedMediaSource(
  selection: MediaSelection,
  resourcePath: string,
  spaceId: string,
  nodeId: string,
  versionId?: string,
  signal?: AbortSignal,
): Promise<void> {
  if (!selection.metadata || !nodeId) return
  try {
    const { sha256 } = await bridge.backupDigest({ path: resourcePath })
    if (!sha256) return
    signal?.throwIfAborted()
    const { latitude: _lat, longitude: _lon, altitude: _alt, ...rest } = selection.metadata
    await mobileDriveApi.saveMediaSource({ ...rest, spaceId, nodeId, versionId, sha256 }, signal)
  } catch {
    // Best-effort source metadata upload; never fail the primary manual upload.
  }
}

export async function uploadNativeMediaItem(
  selection: MediaSelection,
  spaceId: string,
  parentId: string,
  onProgress: (percent: number, stage: string) => void,
  signal?: AbortSignal,
  partialLive?: LivePhotoPartialState,
  sessionResume?: { uploadSessionId?: string; onSessionId: (sid: string | undefined) => void },
): Promise<void> {
  signal?.throwIfAborted()
  if (selection.kind === 'live') {
    const partial = partialLive ?? {}
    const stem =
      partial.stem ||
      (selection.name ? selection.name.replace(/\.[^.]+$/, '') : `Live-${new Date().toISOString().replace(/[:.]/g, '-')}-${selection.sessionId.slice(0, 8)}`)
    partial.stem = stem
    const photoExt = selection.photo.name.split('.').pop() || 'heic'
    if (!partial.nodeId) {
      onProgress(5, '准备照片原件…')
      const photo = await resourceFile(selection.photo, `${stem}.${photoExt}`)
      signal?.throwIfAborted()
      partial.nodeId = await uploadFileDirect(
        spaceId,
        parentId,
        photo,
        (value) => onProgress(5 + Math.round(value * 0.4), `上传照片原件 ${value}%`),
        signal,
      )
    }
    if (!partial.versionId) {
      const versions = await mobileDriveApi.versions(spaceId, partial.nodeId)
      const version = versions[0]?.id
      if (!version) throw new Error('照片版本不存在')
      partial.versionId = version
    }
    if (!partial.videoId) {
      signal?.throwIfAborted()
      onProgress(46, '准备实况视频…')
      const video = await resourceFile(selection.video, `${stem}.MOV`)
      signal?.throwIfAborted()
      partial.videoId = await uploadFileDirect(
        spaceId,
        parentId,
        video,
        (value) => onProgress(46 + Math.round(value * 0.34), `上传实况视频 ${value}%`),
        signal,
      )
    }
    if (!partial.posterId) {
      signal?.throwIfAborted()
      onProgress(81, '准备实况预览图…')
      const poster = await resourceFile(selection.poster, `${stem}.preview.jpg`)
      signal?.throwIfAborted()
      partial.posterId = await uploadFileDirect(
        spaceId,
        parentId,
        poster,
        (value) => onProgress(81 + Math.round(value * 0.12), `上传实况预览图 ${value}%`),
        signal,
      )
    }
    signal?.throwIfAborted()
    onProgress(95, '正在绑定实况照片…')
    await savePickedMediaSource(selection, selection.photo.path, spaceId, partial.nodeId, partial.versionId, signal)
    await mobileDriveApi.pairLivePhoto(spaceId, partial.nodeId, partial.versionId, partial.videoId, partial.posterId)
    onProgress(100, '实况上传完成')
    return
  }

  const fileId = await uploadResource(
    selection.file,
    spaceId,
    parentId,
    (value) => onProgress(value, `正在上传 ${value}%`),
    signal,
    undefined,
    sessionResume,
  )
  await savePickedMediaSource(selection, selection.file.path, spaceId, fileId, undefined, signal)
  onProgress(100, '上传完成')
}

/** The native picker preserves Live Photo tracks before classifying ordinary images/videos. */
export async function uploadNativeMedia(
  spaceId: string,
  parentId: string,
  progress: (message: string) => void,
  confirm: (bytes: number) => Promise<boolean>,
  onItemUploaded?: (info: { uploaded: number; total: number }) => void,
) {
  if (!supportsNativeLivePhoto()) throw new Error('当前设备不支持原生相册选择')
  if (uploadInProgress) throw new Error('已有照片正在上传，请稍候')
  uploadInProgress = true
  const items: PickedMediaEntry[] = []
  try {
    const picked = await pickNativeMediaItems((current, total) => {
      progress(`正在准备相册原件 ${current}/${total}…`)
    })
    items.push(...picked.items)
    const errors = [...picked.errors]
    if (!await confirm(picked.totalBytes)) return { uploaded: 0, errors, cancelled: true }
    let uploaded = 0
    for (const [index, entry] of items.entries()) {
      const report = (message: string) => progress(`${index + 1}/${items.length} · ${message}`)
      let exported: MediaSelection | null = null
      try {
        if (entry.kind === 'asset') {
          report('正在准备原件…')
          exported = await exportNativePickedAsset(entry.assetId)
        } else {
          exported = entry
        }
        await uploadNativeMediaItem(exported, spaceId, parentId, (_pct, stage) => report(stage))
        uploaded++
        onItemUploaded?.({ uploaded, total: items.length })
      } catch (error) { errors.push(error instanceof Error ? error.message : '上传失败') }
      finally {
        if (exported) await cleanupNativeSession(exported.sessionId)
      }
    }
    return { uploaded, errors, cancelled: false }
  } finally {
    await Promise.all(
      items
        .filter((item): item is MediaSelection => item.kind !== 'asset')
        .map(item => cleanupNativeSession(item.sessionId)),
    )
    uploadInProgress = false
  }
}

async function stageBlob(sessionId: string, name: string, blob: Blob) {
  if (blob.size <= 0 || blob.size > 64 * 1024 * 1024) throw new Error('实况原件须在 64 MB 以内')
  // Decode each base64 chunk on the native side rather than retaining multiple full-size copies in JS.
  const path = `cloudlane-live/${sessionId}/${name}`
  const chunkSize = 768 * 1024
  for (let offset = 0; offset < blob.size; offset += chunkSize) {
    const bytes = new Uint8Array(await blob.slice(offset, offset + chunkSize).arrayBuffer())
    let binary = ''
    for (let index = 0; index < bytes.length; index += 0x8000) binary += String.fromCharCode(...bytes.subarray(index, index + 0x8000))
    if (offset === 0) await Filesystem.writeFile({ directory: Directory.Cache, path, data: btoa(binary), recursive: true })
    else await Filesystem.appendFile({ directory: Directory.Cache, path, data: btoa(binary) })
  }
}

export async function saveNativeLivePhoto(node: DriveNode, versionId?: string): Promise<void> {
  // Pin the photo version before any asynchronous download or navigation.
  const version = versionId ?? node.currentVersionId ?? undefined
  return saveNativeLivePhotoFromParts(async () => ({
    photo: await mobileDriveApi.livePhotoPart(node, 'photo', version),
    video: await mobileDriveApi.livePhotoPart(node, 'video', version),
  }))
}

export async function saveNativeLivePhotoFromParts(load: () => Promise<{ photo: Blob; video: Blob }>): Promise<void> {
  if (!supportsNativeLivePhoto()) throw new Error('请在 挽月云盘 iOS App 中保存实况照片')
  const sessionId = crypto.randomUUID()
  try {
    const { photo, video } = await load()
    const photoName = /hei[cf]/i.test(photo.type) ? 'photo.heic' : 'photo.jpg'
    await stageBlob(sessionId, photoName, photo)
    await stageBlob(sessionId, 'paired.mov', video)
    await bridge.save({ sessionId, photoName, videoName: 'paired.mov' })
  } finally {
    await bridge.cleanup({ sessionId }).catch(() => {})
  }
}

export function requestBackupPermission() { return bridge.backupPermission() }
export function readBackupStatus() { return bridge.backupStatus() }
export function listBackupAlbums() { return bridge.backupAlbums() }
export async function listBackupAssets(albums: string[], order: BackupOrder, cursor?: BackupCursor, pendingKeys?: string[], includeIdentity = false) {
  const page = await bridge.backupList({ albums, order, cursor, pendingKeys, includeIdentity, limit: 500 })
  if (page.cursorVersion !== 1) throw new Error('请更新 App 以支持新版相册备份排序')
  return page
}
// Only unresolved legacy candidates are exported and hashed locally; no upload or per-asset API request.
export async function verifyBackupSnapshotCandidate(asset: BackupAsset, candidates: BackupSnapshotItem[], signal: AbortSignal): Promise<boolean> {
  signal.throwIfAborted()
  const item = await bridge.backupExport({ id: asset.id, key: asset.key, includeLocation: false })
  try {
    signal.throwIfAborted()
    const resource = item.kind === 'live' ? item.photo : item.file
    const [{ sha256 }, { size }] = await Promise.all([bridge.backupDigest({ path: resource.path }), Filesystem.stat({ path: resource.path })])
    signal.throwIfAborted()
    if (item.kind !== 'live') return candidates.some(row => matchesBackupContent(asset, row, sha256, size))
    const video = await Promise.all([bridge.backupDigest({ path: item.video.path }), Filesystem.stat({ path: item.video.path })])
    signal.throwIfAborted()
    return candidates.some(row => matchesBackupContent(asset, row, sha256, size, video[0].sha256, video[1].size))
  } finally {
    await bridge.cleanup({ sessionId: item.sessionId }).catch(() => {})
  }
}
export function requestBackupNotifications() { return bridge.backupNotificationPermission() }
export function setBackupNotifications(enabled: boolean) { return bridge.backupSetNotifications({ enabled }) }
export function beginNativeBackup(notificationsEnabled: boolean) { return bridge.backupBegin({ notificationsEnabled }) }
export function endNativeBackup(state: string) { return bridge.backupEnd({ state }) }
export function cancelNativeBackupTransfers() { return bridge.backupCancelTransfers() }
export function syncNativeBackupConfig(options: Parameters<LivePhotoBridge['backupSyncConfig']>[0]) {
  return bridge.backupSyncConfig(options)
}
export function drainNativeBackupCompletions() {
  return bridge.backupDrainCompleted()
}
export function clearNativeBackupConfig() {
  return bridge.backupClearConfig()
}
export function beginNativeUploadLease() {
  if (!supportsNativeLivePhoto()) return Promise.resolve()
  return bridge.uploadLeaseBegin()
}
export interface NativeManualUploadItem {
  id: string
  spaceId: string
  parentId: string
  name: string
  mimeType: string
  size: number
  isPrivate: boolean
  status: 'queued' | 'uploading' | 'paused' | 'completed' | 'error' | 'cancelled'
  percent: number
  message: string
  error: string
  attempts: number
}

function arrayBufferToBase64(buffer: ArrayBuffer): string {
  const bytes = new Uint8Array(buffer)
  const step = 0x8000
  let binary = ''
  for (let i = 0; i < bytes.length; i += step) {
    binary += String.fromCharCode(...bytes.subarray(i, i + step))
  }
  return btoa(binary)
}

export async function stageNativeManualUpload(options: {
  spaceId: string
  parentId: string
  file: File
  name: string
  isPrivate: boolean
  serverOrigin: string
  privateToken?: string
  sha256?: string
}): Promise<NativeManualUploadItem[]> {
  const id = `native-${typeof globalThis.crypto?.randomUUID === 'function' ? globalThis.crypto.randomUUID() : `${Date.now()}-${Math.random().toString(36).slice(2, 8)}`}`
  try {
    await bridge.manualUploadStageBegin({
      id,
      spaceId: options.spaceId,
      parentId: options.parentId,
      name: options.name,
      mimeType: options.file.type || 'application/octet-stream',
      size: options.file.size,
      serverOrigin: options.serverOrigin,
      isPrivate: options.isPrivate,
      sha256: options.sha256,
    })
    const CHUNK_BYTES = 4 * 1024 * 1024
    for (let offset = 0; offset < options.file.size; offset += CHUNK_BYTES) {
      const slice = options.file.slice(offset, Math.min(options.file.size, offset + CHUNK_BYTES))
      const buf = await slice.arrayBuffer()
      await bridge.manualUploadStageAppend({ id, data: arrayBufferToBase64(buf) })
    }
    const { items } = await bridge.manualUploadStageCommit({ id, privateToken: options.privateToken })
    return items ?? []
  } catch (err) {
    await bridge.manualUploadCancel({ id }).catch(() => {})
    throw err
  }
}

export async function listNativeManualUploads(): Promise<NativeManualUploadItem[]> {
  if (!supportsNativeLivePhoto()) return []
  const { items } = await bridge.manualUploadList()
  return items ?? []
}
export function pauseNativeManualUpload(id: string) {
  if (!supportsNativeLivePhoto()) return Promise.resolve()
  return bridge.manualUploadPause({ id })
}
export function pauseAllNativeManualUploads() {
  if (!supportsNativeLivePhoto()) return Promise.resolve()
  return bridge.manualUploadPauseAll()
}
export function resumeNativeManualUpload(id: string, privateToken?: string, conflictPolicy?: 'KEEP_BOTH' | 'REPLACE') {
  if (!supportsNativeLivePhoto()) return Promise.resolve()
  return bridge.manualUploadResume({ id, privateToken, conflictPolicy })
}
export async function retryAllNativeManualUploads(privateToken?: string, conflictPolicy?: 'KEEP_BOTH' | 'REPLACE', onlyConflicts = false): Promise<number> {
  if (!supportsNativeLivePhoto()) return 0
  const res = await bridge.manualUploadRetryAll({ privateToken, conflictPolicy, onlyConflicts })
  return res?.retried ?? 0
}
export async function previewNativeManualUpload(id: string): Promise<string> {
  if (!supportsNativeLivePhoto()) return ''
  try {
    const res = await bridge.manualUploadPreview({ id })
    return res?.dataUrl ?? ''
  } catch {
    return ''
  }
}
export function cancelNativeManualUpload(id: string) {
  if (!supportsNativeLivePhoto()) return Promise.resolve()
  return bridge.manualUploadCancel({ id })
}
export function clearFinishedNativeManualUploads() {
  if (!supportsNativeLivePhoto()) return Promise.resolve()
  return bridge.manualUploadClearFinished()
}
export function clearAllNativeManualUploads() {
  if (!supportsNativeLivePhoto()) return Promise.resolve()
  return bridge.manualUploadClearAll()
}
export function lockNativePrivateManualUploads() {
  if (!supportsNativeLivePhoto()) return Promise.resolve()
  return bridge.manualUploadLockPrivate()
}

export function endNativeUploadLease() {
  if (!supportsNativeLivePhoto()) return Promise.resolve()
  return bridge.uploadLeaseEnd()
}
export interface BackupAssetProgress {
  name: string
  percent: number
  phase: 'preparing' | 'hashing' | 'uploading' | 'processing'
}

export async function uploadBackupAsset(
  asset: BackupAsset,
  spaceId: string,
  parentId: string,
  signal: AbortSignal,
  scope: string,
  wifiOnly: boolean,
  conflict: BackupConflict = 'KEEP_BOTH',
  includeLocation = false,
  onProgress?: (info: BackupAssetProgress) => void,
): Promise<'backed-up' | 'skipped'> {
  if (uploadInProgress) throw new Error('已有原生媒体正在上传')
  uploadInProgress = true
  let item: MediaSelection | undefined
  try {
    signal.throwIfAborted()
    item = await bridge.backupExport({ id: asset.id, key: asset.key, includeLocation })
    signal.throwIfAborted()
    const displayName = item.kind === 'live' ? item.photo.name : item.file.name
    onProgress?.({ name: displayName, percent: 0, phase: 'hashing' })
    const stable = item.kind === 'live' ? await stableBackupIdentity(scope, asset.key, 'stem') : undefined
    const journal = openBackupJournal(scope, asset.key, stable?.stem)
    const save = () => writeBackupJournal(scope, asset.key, journal)
    let highestPercent = 0
    const upload = async (resource: Resource, role: string, rangeStart = 0, rangeEnd = 100) => {
      // Live resources are an immutable group, never skip/replace individual tracks.
      const identity = role === 'file' ? undefined : await stableBackupIdentity(scope, asset.key, role)
      const track = backupTrack(journal, role, identity?.requestId)
      save()
      const fileId = await uploadResource(
        resource,
        spaceId,
        parentId,
        (pct: number) => {
          const clamped = Math.max(0, Math.min(100, Math.round(pct || 0)))
          const mapped = Math.min(99, Math.round(rangeStart + (clamped / 100) * (rangeEnd - rangeStart)))
          highestPercent = Math.max(highestPercent, mapped)
          onProgress?.({ name: displayName, percent: highestPercent, phase: 'uploading' })
        },
        signal,
        { track, save, wifiOnly, conflict: role === 'file' ? conflict : 'LIVE' },
      )
      highestPercent = Math.max(highestPercent, Math.min(99, rangeEnd))
      onProgress?.({ name: displayName, percent: highestPercent, phase: 'uploading' })
      return fileId
    }
    const saveSource = async (nodeId: string, role: string, versionId?: string) => {
      if (!item?.metadata) return
      const sha256 = journal.tracks[role]?.digest
      if (!sha256) throw new Error('缺少媒体校验信息，无法保存相册元数据')
      signal.throwIfAborted()
      const { latitude, longitude, altitude, ...rest } = item.metadata
      // Defense in depth: optional system location is not submitted when disabled.
      await mobileDriveApi.saveMediaSource({ ...rest, ...(includeLocation ? { latitude, longitude, altitude } : {}), spaceId, nodeId, versionId, sha256 }, signal)
    }
    if (item.kind === 'live') {
      const photo = await upload({ ...item.photo, name: `${journal.stem}.${item.photo.name.split('.').pop()}` }, 'photo', 0, 45)
      const version = journal.photoVersionId || (await mobileDriveApi.versions(spaceId, photo))[0]?.id
      if (!version) throw new Error('照片版本不存在')
      journal.photoVersionId = version
      save()
      const video = await upload({ ...item.video, name: `${journal.stem}.MOV` }, 'video', 45, 90)
      const poster = await upload({ ...item.poster, name: `${journal.stem}.preview.jpg` }, 'poster', 90, 98)
      signal.throwIfAborted()
      onProgress?.({ name: displayName, percent: 99, phase: 'processing' })
      // Save on the exact still-photo version, never on the poster or paired MOV.
      await saveSource(photo, 'photo', version)
      await mobileDriveApi.pairLivePhoto(spaceId, photo, version, video, poster)
    } else {
      const id = await upload(item.file, 'file', 0, 99)
      if (!id) return 'skipped'
      onProgress?.({ name: displayName, percent: 99, phase: 'processing' })
      await saveSource(id, 'file')
    }
    return 'backed-up'
  } finally {
    if (item) await bridge.cleanup({ sessionId: item.sessionId }).catch(() => {})
    uploadInProgress = false
  }
}
