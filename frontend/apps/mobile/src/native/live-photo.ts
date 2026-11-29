import { Capacitor, registerPlugin } from '@capacitor/core'
import { Directory, Filesystem } from '@capacitor/filesystem'
import { mobileDriveApi, uploadFileDirect, type DriveNode } from '@/api/drive'

interface Resource { path: string; name: string; mimeType: string }
interface Selection { sessionId: string; photo: Resource; video: Resource; poster: Resource }
type MediaSelection = (Selection & { kind: 'live' }) | { kind: 'file'; sessionId: string; file: Resource }
interface BackupAsset { id: string; key: string }
interface LivePhotoBridge {
  backupPermission(): Promise<{ authorized: boolean }>
  backupStatus(): Promise<{ authorized: boolean; charging: boolean }>
  backupList(options: { albums: string[]; offset: number; limit: number }): Promise<{ items: BackupAsset[]; more: boolean }>
  backupExport(options: { id: string; key: string }): Promise<MediaSelection>
  pick(): Promise<Selection>
  pickMedia(): Promise<{ items: MediaSelection[]; errors: string[] }>
  save(options: { sessionId: string; photoName: string; videoName: string }): Promise<void>
  cleanup(options: { sessionId: string }): Promise<void>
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
async function uploadResource(resource: Resource, spaceId: string, parentId: string, progress: (value: number) => void, signal?: AbortSignal): Promise<void> {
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
  let session = await mobileDriveApi.createUploadSession({ spaceId, parentId, name: resource.name, size, mimeType: resource.mimeType }, signal)
  if (session.status !== 'COMPLETED') {
    session = await mobileDriveApi.uploadDirect(session, { size, slice: () => { throw new Error('原生文件必须按块读取') } }, progress, signal, readPart)
    const received = new Set(session.received ?? [])
    for (let index = 0; index < session.chunkCount; index++) {
      if (!received.has(index)) {
        const chunk = await readPart(index * session.chunkSize, Math.min(size, (index + 1) * session.chunkSize))
        await mobileDriveApi.uploadChunk(session.id, index, chunk, resource.name, () => {}, signal)
      }
      progress(Math.min(99, Math.round((index + 1) / session.chunkCount * 100)))
    }
    const fileId = await mobileDriveApi.completeUploadSession(session.id, signal)
    if (!fileId) throw new Error('服务端未返回已完成文件')
  } else if (!session.fileId) throw new Error('服务端未返回已完成文件')
  progress(100)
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
  if (!supportsNativeLivePhoto()) throw new Error('请在支持实况的 Cloudlane iOS App 中使用')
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

/** The native picker preserves Live Photo tracks before classifying ordinary images/videos. */
export async function uploadNativeMedia(spaceId: string, parentId: string,
  progress: (message: string) => void, confirm: (bytes: number) => Promise<boolean>) {
  if (!supportsNativeLivePhoto()) throw new Error('当前设备不支持原生相册选择')
  if (uploadInProgress) throw new Error('已有照片正在上传，请稍候')
  uploadInProgress = true
  const items: MediaSelection[] = []
  try {
    const selection = await bridge.pickMedia()
    items.push(...selection.items)
    const errors = [...selection.errors]
    let total = 0
    for (const item of items) {
      const resources = item.kind === 'live' ? [item.photo, item.video, item.poster] : [item.file]
      for (const resource of resources) total += (await Filesystem.stat({ path: resource.path })).size
    }
    if (!await confirm(total)) return { uploaded: 0, errors, cancelled: true }
    let uploaded = 0
    for (const [index, item] of items.entries()) {
      const report = (message: string) => progress(`${index + 1}/${items.length} · ${message}`)
      try {
        if (item.kind === 'live') {
          await uploadSelection(item, spaceId, parentId, report, async () => true)
        } else {
          await uploadResource(item.file, spaceId, parentId, value => report(`正在上传 ${value}%`))
        }
        uploaded++
      } catch (error) { errors.push(error instanceof Error ? error.message : '上传失败') }
      finally { await bridge.cleanup({ sessionId: item.sessionId }).catch(() => {}) }
    }
    return { uploaded, errors, cancelled: false }
  } finally {
    await Promise.all(items.map(item => bridge.cleanup({ sessionId: item.sessionId }).catch(() => {})))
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
  if (!supportsNativeLivePhoto()) throw new Error('请在 Cloudlane iOS App 中保存实况照片')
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
export function listBackupAssets(albums: string[], offset: number) { return bridge.backupList({ albums, offset, limit: 500 }) }
export async function uploadBackupAsset(asset: BackupAsset, spaceId: string, parentId: string, signal: AbortSignal) {
  if (uploadInProgress) throw new Error('已有原生媒体正在上传')
  uploadInProgress = true
  let item: MediaSelection | undefined
  try {
    signal.throwIfAborted()
    item = await bridge.backupExport(asset)
    signal.throwIfAborted()
    if (item.kind === 'live') {
      if (!await uploadSelection(item, spaceId, parentId, () => {}, async () => true, signal)) throw new Error('备份未完成')
    } else await uploadResource(item.file, spaceId, parentId, () => {}, signal)
  } finally {
    if (item) await bridge.cleanup({ sessionId: item.sessionId }).catch(() => {})
    uploadInProgress = false
  }
}
