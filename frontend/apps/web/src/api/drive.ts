import { request } from '@/utils/request'
import { getAccessToken } from '@repo/session/auth'
import { getPrivateSpaceToken } from '@repo/session/private-session'
import type { ApiSchemas, ApiPaths, ResourceId } from '@repo/api-client'
import { waitForUploadCompletion } from '@repo/drive-core/upload-queue'
import { executeDirectUpload } from '@repo/drive-core/direct-upload'
import type { VideoAssetType, VideoStreamState } from '@repo/drive-core/video-streaming'
export type { VideoStreamState } from '@repo/drive-core/video-streaming'

export type NodeListQuery = Omit<NonNullable<ApiPaths['/api/v1/spaces/{space}/nodes']['get']['parameters']['query']>, 'parentId'> & { parentId?: string | number }
export type Space = Required<ApiSchemas['DriveModels_Space']>
export type DriveNode = Omit<Required<ApiSchemas['DriveModels_Node']>, 'nodeType' | 'currentVersionId'> & {
  nodeType: 'FILE' | 'FOLDER'
  currentVersionId: ResourceId | null
  hasContent?: boolean
  livePhoto?: boolean
}
export type DirectoryStats = { folders: number; files: number; categories: Record<string, number> }
export type TextChunk = { content: string; offset: number; bytesRead: number; totalBytes: number; hasMore: boolean; binaryDetected: boolean }
export type PreviewAsset = {
  id: string; fileId: string; versionId: string; assetType: string
  status: 'PENDING' | 'PROCESSING' | 'READY' | 'FAILED'
  mimeType: string | null; sizeBytes: number; errorMessage: string | null; attemptCount: number; updatedAt: string
}
export type ExcelSheetInfo = { index: number; name: string; rowCount: number; colCount: number }
export type ExcelMetadata = { sheets: ExcelSheetInfo[] }
export type ExcelRowsPage = {
  sheetIndex: number; sheetName: string; rowOffset: number; rowLimit: number
  totalRows: number; colCount: number; hasMore: boolean; rows: string[][]
}
export type VideoProbe = {
  container: string; videoCodec: string; audioCodec: string; durationSeconds: number
  width: number; height: number; bitrate: number
  strategy: 'DIRECT_PLAY' | 'REMUX' | 'TRANSCODE' | 'UNKNOWN'; reason: string
  status?: 'PENDING' | 'PROCESSING' | 'READY' | 'FAILED'
}
export type StreamTicket = { ticket: string | null; streamUrl: string; expiresInSeconds: number; mode?: 'DIRECT' | 'PROXY'; expiresAt?: number; proxyFallbackAllowed?: boolean; assetType?: VideoAssetType }
export type ArchiveEntry = { path: string; name: string; directory: boolean; size: number; compressedSize: number; modifiedAt: string }
export type ArchiveListing = { format: string; totalEntries: number; truncated: boolean; entries: ArchiveEntry[] }
export type NodePage = Omit<Required<ApiSchemas['DriveModels_Page']>, 'items'> & { items: DriveNode[] }
export type Version = Required<ApiSchemas['DriveModels_Version']>
export type Upload = Omit<Required<ApiSchemas['DriveModels_Upload']>, 'fileId'> & { fileId: ResourceId | null; uploadMode?: string }
export type LivePhotoState = { livePhoto: boolean; status: string; errorMessage?: string | null }
export const drive = {
  imagePreview: (node: DriveNode, versionId?: string) =>
    request.download(`/v1/spaces/${node.spaceId}/nodes/${node.id}/live-photo/image`, { versionId }, { silent: true, timeout: 300_000 }),
  livePhotoOriginals: (node: DriveNode, versionId?: string) =>
    request.download(`/v1/spaces/${node.spaceId}/nodes/${node.id}/live-photo/originals`, { versionId }, { timeout: 300_000, silent: true }),
  motionPhoto: (node: DriveNode, versionId?: string) =>
    request.download(`/v1/spaces/${node.spaceId}/nodes/${node.id}/live-photo/motion-photo`, { versionId }, { timeout: 300_000, silent: true }),
  livePhotoPoster: (node: DriveNode, versionId?: string) =>
    request.download(`/v1/spaces/${node.spaceId}/nodes/${node.id}/live-photo/parts/poster`, { versionId }, { silent: true }),
  livePhoto: (node: DriveNode, versionId?: string, retry = false) =>
    request.get<LivePhotoState>(`/v1/spaces/${node.spaceId}/nodes/${node.id}/live-photo`, { versionId, retry }, { silent: true }),
  livePhotoAddress: async (node: DriveNode, versionId?: string) => {
    const result = await request.post<{ streamUrl: string }>(`/v1/spaces/${node.spaceId}/nodes/${node.id}/preview/stream-ticket`, undefined,
      { params: { versionId, assetType: 'LIVE_PHOTO_MP4' }, silent: true })
    return result.streamUrl
  },
  spaces: () => request.get<Space[]>('/v1/spaces'),
  createSpace: (name: string, extra: { kind?: 'PERSONAL' | 'SHARED' | 'PRIVATE'; description?: string; color?: string; icon?: string; sortOrder?: number } = {}) =>
    request.post<string>('/v1/spaces', { name, ...extra }),
  updateSpace: (id: string, name: string, sortOrder = 0, extra: { description?: string; color?: string; icon?: string } = {}) =>
    request.put(`/v1/spaces/${id}`, { name, sortOrder, ...extra }),
  deleteSpace: (id: string, confirmation: string) => request.delete(`/v1/spaces/${id}`, { confirmation }),
  stats: (space: string, parentId = '0', hidden = false, includeSubdirs = false) =>
    request.get<DirectoryStats>(`/v1/spaces/${space}/stats`, { parentId, hidden, includeSubdirs }),
  transfer: (node: DriveNode, targetSpaceId: string, targetParentId: string, mode: 'MOVE' | 'COPY', privacyMode: 'PRESERVE' | 'HIDDEN' | 'NORMAL' = 'PRESERVE') =>
    request.post<DriveNode>(`/v1/spaces/${node.spaceId}/nodes/${node.id}/transfer`, { targetSpaceId, targetParentId, mode, privacyMode, revision: node.revision }),
  allFavorites: (params: { page?: number; pageSize?: number; query?: string; sort?: string; order?: 'asc' | 'desc' } = {}) => request.get<NodePage>('/v1/favorites', params),
  nodes: (space: string, params: NodeListQuery = {}) => request.get<NodePage>(`/v1/spaces/${space}/nodes`, params),
  ancestors: (space: string, id: string) => request.get<DriveNode[]>(`/v1/spaces/${space}/nodes/${id}/ancestors`),
  folder: (space: string, parentId: string, name: string) => request.post<DriveNode>(`/v1/spaces/${space}/folders`, { parentId, name }),
  change: (node: DriveNode, name: string, parentId = node.parentId) => request.patch<DriveNode>(`/v1/spaces/${node.spaceId}/nodes/${node.id}`, { name, parentId, revision: node.revision }),
  trash: (node: DriveNode) => request.delete(`/v1/spaces/${node.spaceId}/nodes/${node.id}`, { revision: node.revision }),
  restore: (node: DriveNode) => request.post(`/v1/spaces/${node.spaceId}/nodes/${node.id}/restore`),
  purgeTrashNode: (node: DriveNode) => request.delete<number>(`/v1/spaces/${node.spaceId}/trash/${node.id}`),
  emptyTrash: (space: string) => request.delete<number>(`/v1/spaces/${space}/trash`),
  content: (node: DriveNode, versionId?: string) => request.download(`/v1/spaces/${node.spaceId}/nodes/${node.id}/content`, { versionId }),
  textChunk: (node: DriveNode, params: { versionId?: string; offset?: number; limit?: number } = {}) =>
    request.get<TextChunk>(`/v1/spaces/${node.spaceId}/nodes/${node.id}/text`, params),
  previewAsset: (node: DriveNode, assetType: 'OFFICE_PDF' | 'VIDEO_MP4', versionId?: string) =>
    request.get<PreviewAsset>(`/v1/spaces/${node.spaceId}/nodes/${node.id}/preview/assets/${assetType}`, { versionId }),
  retryPreviewAsset: (node: DriveNode, assetType: 'OFFICE_PDF' | 'VIDEO_MP4', versionId?: string) =>
    request.post<PreviewAsset>(`/v1/spaces/${node.spaceId}/nodes/${node.id}/preview/assets/${assetType}/retry`, undefined, { params: { versionId } }),
  previewAssetContent: (node: DriveNode, assetType: 'OFFICE_PDF' | 'VIDEO_MP4', versionId?: string) =>
    request.download(`/v1/spaces/${node.spaceId}/nodes/${node.id}/preview/assets/${assetType}/content`, { versionId }, { timeout: 120_000 }),
  excelSheets: (node: DriveNode, versionId?: string) =>
    request.get<ExcelMetadata>(`/v1/spaces/${node.spaceId}/nodes/${node.id}/preview/excel/sheets`, { versionId }, { timeout: 120_000 }),
  excelRows: (node: DriveNode, params: { versionId?: string; sheetIndex?: number; rowOffset?: number; rowLimit?: number } = {}) =>
    request.get<ExcelRowsPage>(`/v1/spaces/${node.spaceId}/nodes/${node.id}/preview/excel/rows`, params, { timeout: 120_000 }),
  videoProbe: (node: DriveNode, versionId?: string) =>
    request.get<VideoProbe>(`/v1/spaces/${node.spaceId}/nodes/${node.id}/preview/video/probe`, { versionId }),
  videoSession: (node: DriveNode, versionId?: string, retry = false) =>
    request.post<VideoStreamState>(`/v1/spaces/${node.spaceId}/nodes/${node.id}/preview/video/session`, undefined, { params: { versionId, retry }, silent: true }),
  streamTicket: (node: DriveNode, params: { versionId?: string; assetType?: VideoAssetType; forceProxy?: boolean; quality?: 'AUTO' | 'ORIGINAL' } = {}) =>
    request.post<StreamTicket>(`/v1/spaces/${node.spaceId}/nodes/${node.id}/preview/stream-ticket`, undefined, { params }),
  downloadUrl: (node: DriveNode, versionId?: string) =>
    request.post<{ mode: 'DIRECT' | 'PROXY'; url: string; filename: string; size: number; expiresInSeconds: number }>(
      `/v1/spaces/${node.spaceId}/nodes/${node.id}/preview/download-url`,
      undefined,
      { params: versionId ? { versionId } : undefined },
    ),
  archiveEntries: (node: DriveNode, versionId?: string) =>
    request.get<ArchiveListing>(`/v1/spaces/${node.spaceId}/nodes/${node.id}/preview/archive/entries`, { versionId }, { timeout: 120_000 }),
  archiveExtract: (node: DriveNode, entryPath: string, versionId?: string) =>
    request.download(`/v1/spaces/${node.spaceId}/nodes/${node.id}/preview/archive/extract`, { entryPath, versionId }, { timeout: 120_000 }),
  thumbnail: (node: DriveNode, width = 320, versionId?: string) =>
    request.download(`/v1/spaces/${node.spaceId}/nodes/${node.id}/preview/thumbnail`, { width, versionId }, { silent: true }),
  versions: (node: DriveNode) => request.get<Version[]>(`/v1/spaces/${node.spaceId}/nodes/${node.id}/versions`),
  restoreVersion: (node: DriveNode, version: string) => request.post(`/v1/spaces/${node.spaceId}/nodes/${node.id}/versions/${version}/restore`, undefined, { params: { revision: node.revision } }),
  favorite: (node: DriveNode, enabled: boolean) => request.put(`/v1/spaces/${node.spaceId}/nodes/${node.id}/favorite`, undefined, { params: { enabled } }),
  replace: (node: DriveNode, file: File) => request.upload(`/v1/spaces/${node.spaceId}/files`, file, { extraData: { parentId: node.parentId, replaceId: node.id, revision: node.revision } }),
  getProgress: (node: DriveNode) =>
    request.get<{ nodeId: string; progressType: 'VIDEO' | 'PDF' | 'AUDIO'; positionValue: number; updatedAt: string } | null>(
      `/v1/spaces/${node.spaceId}/nodes/${node.id}/progress`,
      undefined,
      { silent: true },
    ),
  saveProgress: (node: DriveNode, progressType: 'VIDEO' | 'PDF' | 'AUDIO', positionValue: number) =>
    request.put<{ nodeId: string; progressType: 'VIDEO' | 'PDF' | 'AUDIO'; positionValue: number; updatedAt: string }>(
      `/v1/spaces/${node.spaceId}/nodes/${node.id}/progress`,
      { progressType, positionValue },
      { silent: true },
    ),
  mediaTimeline: (params: { spaceId?: string; mediaType?: 'ALL' | 'IMAGE' | 'VIDEO'; sortBy?: 'TAKEN' | 'UPLOADED'; page?: number; pageSize?: number } = {}) =>
    request.get<TimelinePage>('/v1/media/timeline', params),
}

export interface TimelineMediaItem {
  id: string
  spaceId: string
  spaceName: string
  parentId: string
  name: string
  size: number
  mimeType: string
  mediaType: 'IMAGE' | 'VIDEO'
  takenAt: string
  dateGroup: string
  captureTimeSource?: string
  captureLocalTime?: string | null
  timezoneOffset?: number | null
  uploadedAt?: string
  width?: number | null
  height?: number | null
  durationSeconds?: number | null
  currentVersionId?: string | null
  revision: number
  livePhoto?: boolean
}

export interface TimelinePage {
  items: TimelineMediaItem[]
  total: number
  page: number
  pageSize: number
  hasMore: boolean
}

const activeBrowserUploads = new Map<string, { spaceId: string; key: string }>()
let webPagehideBound = false

function bindWebUploadPagehideCleanup() {
  if (webPagehideBound || typeof window === 'undefined') return
  webPagehideBound = true
  window.addEventListener('pagehide', () => {
    if (activeBrowserUploads.size === 0) return
    const token = getAccessToken()
    for (const [id, meta] of activeBrowserUploads.entries()) {
      try { localStorage.removeItem(meta.key) } catch { /* ignore */ }
      if (!token) continue
      const headers: Record<string, string> = { Authorization: `Bearer ${token}` }
      const privateToken = getPrivateSpaceToken(meta.spaceId)
      if (privateToken) headers['X-Private-Token'] = privateToken
      try {
        void fetch(`/api/v1/uploads/${encodeURIComponent(id)}`, {
          method: 'DELETE',
          headers,
          keepalive: true,
        })
      } catch { /* ignore */ }
    }
    activeBrowserUploads.clear()
  })
}

export async function uploadFile(
  spaceId: string,
  parentId: string,
  file: File,
  progress: (percent: number, message?: string) => void,
  signal?: AbortSignal,
  conflictPolicy?: 'KEEP_BOTH' | 'REPLACE',
): Promise<string> {
  bindWebUploadPagehideCleanup()
  const key = `cloudlane.upload.${spaceId}.${parentId}.${file.name}.${file.size}.${file.lastModified}${conflictPolicy ? `.${conflictPolicy}` : ''}`
  let upload: Upload | undefined
  try {
    const previous = localStorage.getItem(key)
    if (previous) {
      try { upload = await request.get<Upload>(`/v1/uploads/${previous}`, undefined, { signal, silent: true, privateSpaceId: spaceId }) }
      catch (error) {
        const status = (error as { httpStatus?: number })?.httpStatus
        if (signal?.aborted || (status !== 404 && status !== 410)) throw error
        localStorage.removeItem(key)
      }
    }
    if (!upload || upload.status === 'CANCELLED' || upload.status === 'EXPIRED') {
      localStorage.removeItem(key)
      upload = await request.post<Upload>(
        '/v1/uploads',
        { spaceId, parentId, name: file.name, size: file.size, mimeType: file.type },
        { signal, privateSpaceId: spaceId, params: conflictPolicy ? { backupConflict: conflictPolicy } : undefined },
      )
      localStorage.setItem(key, upload.id)
    }
    let fileId = upload.fileId || ''
    if (upload.status !== 'COMPLETED') {
      if (!['QUEUED', 'PROCESSING'].includes(upload.status)) {
        activeBrowserUploads.set(upload.id, { spaceId, key })
      }
      upload = await executeDirectUpload({
        info: (id, sig) => request.post(`/v1/uploads/${id}/direct`, undefined, { signal: sig, privateSpaceId: spaceId }),
        presign: (id, index, sig) => request.get(`/v1/uploads/${id}/direct/parts/${index}`, undefined, { signal: sig, privateSpaceId: spaceId }),
        fallback: (id, sig) => request.post(`/v1/uploads/${id}/fallback`, undefined, { signal: sig, privateSpaceId: spaceId }),
      }, upload, file, progress, signal)
      const received = new Set(upload.received ?? [])
      const totalChunks = upload.chunkCount
      for (let index = 0; !['QUEUED', 'PROCESSING'].includes(upload.status) && index < totalChunks; index++) {
        if (!received.has(index)) {
          const chunkBlob = file.slice(index * upload.chunkSize, Math.min(file.size, (index + 1) * upload.chunkSize))
          let lastErr: unknown
          for (let attempt = 0; attempt < 3; attempt++) {
            if (signal?.aborted) throw new Error('上传已暂停')
            try {
              const form = new FormData()
              form.append('file', chunkBlob, file.name)
              await request.put(`/v1/uploads/${upload.id}/chunks/${index}`, form, {
                signal,
                privateSpaceId: spaceId,
                timeout: 300_000,
                onUploadProgress: (evt) => {
                  const loaded = evt.loaded ?? 0
                  const total = evt.total || chunkBlob.size || 1
                  const chunkFraction = Math.min(1, loaded / total)
                  progress(Math.min(99, Math.round(((index + chunkFraction) / totalChunks) * 100)))
                },
              })
              lastErr = undefined
              break
            } catch (err) {
              lastErr = err
              if (signal?.aborted || attempt === 2) break
              if (typeof setTimeout === 'function') {
                await new Promise(resolve => setTimeout(resolve, 300 * 2 ** attempt))
              }
            }
          }
          if (lastErr) throw lastErr
        }
        progress(Math.min(99, Math.round((index + 1) / totalChunks * 100)))
      }
      activeBrowserUploads.delete(upload.id)
      progress(99, '正在完成处理')
      fileId = await waitForUploadCompletion({
        initial: upload,
        signal,
        requestCompletion: () => request.post<Upload>(`/v1/uploads/${upload!.id}/finalize`, undefined, { signal, silent: true, privateSpaceId: spaceId, params: conflictPolicy ? { backupConflict: conflictPolicy } : undefined }),
        getSession: () => request.get<Upload>(`/v1/uploads/${upload!.id}`, undefined, { signal, silent: true, privateSpaceId: spaceId }),
      })
    }
    activeBrowserUploads.delete(upload.id)
    progress(100, '')
    localStorage.removeItem(key)
    return fileId
  } catch (error) {
    if (upload) activeBrowserUploads.delete(upload.id)
    if (signal?.aborted && signal.reason === 'cancelled' && upload) {
      await request.delete(`/v1/uploads/${upload.id}`, undefined, { silent: true, privateSpaceId: spaceId })
      localStorage.removeItem(key)
    }
    throw error
  }
}
