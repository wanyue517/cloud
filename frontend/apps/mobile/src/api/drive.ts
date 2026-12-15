import { request } from '@repo/session/request'
import type { ApiSchemas, ApiPaths, ResourceId } from '@repo/api-client'
import { waitForUploadCompletion } from '@repo/drive-core/upload-queue'
import { executeDirectUpload, type DirectSession } from '@repo/drive-core/direct-upload'
import { resolveServerAssetUrl } from '@/native/server-config'
import type { BackupConflict } from '@/native/photo-backup'
export type UploadBackupConflict = BackupConflict | 'LIVE'

export type LivePhotoState = { livePhoto: boolean; status: string; errorMessage?: string | null }

export type NodeListQuery = Omit<NonNullable<ApiPaths['/api/v1/spaces/{space}/nodes']['get']['parameters']['query']>, 'parentId'> & { parentId?: string | number }
export type Space = Required<ApiSchemas['DriveModels_Space']>
export type DriveNode = Omit<Required<ApiSchemas['DriveModels_Node']>, 'nodeType' | 'currentVersionId'> & {
  nodeType: 'FILE' | 'FOLDER'
  currentVersionId: ResourceId | null
  hasContent?: boolean
  livePhoto?: boolean
}
export type NodePage = Omit<Required<ApiSchemas['DriveModels_Page']>, 'items'> & { items: DriveNode[] }
export type FileVersion = Required<ApiSchemas['DriveModels_Version']>
export type DirectoryStats = { folders: number; files: number; categories: Record<string, number> }

export interface SearchHit {
  id: string
  spaceId: string
  spaceName: string
  parentId: string
  name: string
  nodeType: 'FILE' | 'FOLDER'
  category: string
  size: number
  mimeType: string
  updatedAt: string
  matchSource: 'NAME' | 'CONTENT' | 'BOTH'
  snippet: string
  livePhoto?: boolean
}

export interface SearchResponse {
  items: SearchHit[]
  total: number
  page: number
  pageSize: number
  hasMore: boolean
}

export interface QuickAccessItem {
  id: string
  spaceId: string
  spaceName: string
  nodeId: string
  name: string
  nodeType: 'FILE' | 'FOLDER'
  size: number
  updatedAt: string
  parentId?: string
  currentVersionId?: string | null
  revision?: number
  mimeType?: string
}

export interface RecentAccessItem {
  id: string
  spaceId: string
  spaceName: string
  parentId: string
  name: string
  nodeType: 'FILE' | 'FOLDER'
  size: number
  mimeType: string
  accessedAt: string
}

export interface UndoTokenReceipt {
  tokenId: string
  actionType: string
  summary: string
  expiresAt: string
}

export interface BatchExecuteResult {
  id: string
  jobType: string
  status: string
  totalCount: number
  successCount: number
  failedCount: number
  outcomes?: { nodeId: string; ok: boolean; message: string }[]
  errorMessage: string | null
}

export interface UnlockPrivateResult {
  privateToken: string
  expiresAt: string
  idleMinutes: number
}

export interface VaultPasswordStatus {
  configured: boolean
  failedAttempts: number
  maxAttempts: number
  locked: boolean
  lockedUntil: string | null
}

export interface PrivateSpaceItem {
  id: string
  name: string
  kind: 'PERSONAL' | 'PRIVATE'
  color: string
  icon?: string
  privateEnabled: boolean
}

export interface PrivateNodeItem {
  id: string
  spaceId: string
  spaceName: string
  parentId: string
  name: string
  nodeType: 'FILE' | 'FOLDER'
  currentVersionId: string | null
  revision: number
  size: number
  mimeType: string
  updatedAt: string
  livePhoto?: boolean
}

export interface PrivateOverview {
  spaces: PrivateSpaceItem[]
  items: PrivateNodeItem[]
}

export interface UploadSession {
  uploadMode?: string
  id: string
  spaceId: string
  parentId?: string
  name: string
  size?: number
  sizeBytes?: number
  chunkSize: number
  chunkCount: number
  received?: number[]
  receivedCount?: number
  status: string
  isStale?: boolean
  clientType?: string | null
  completionError?: string | null
  fileId?: string | null
  createdAt?: string
  lastActivityAt?: string | null
  expiresAt?: string
  errorMessage?: string | null
}

export interface UploadSessionPagedResult {
  summary: Record<string, number>
  total: number
  page: number
  pageSize: number
  items: UploadSession[]
}

export interface TextChunk {
  content: string
  offset: number
  bytesRead: number
  totalBytes: number
  hasMore: boolean
  binaryDetected: boolean
}

export interface PreviewAsset {
  id: string
  fileId: string
  versionId: string
  assetType: string
  status: 'PENDING' | 'PROCESSING' | 'READY' | 'FAILED'
  mimeType: string | null
  sizeBytes: number
  errorMessage: string | null
  attemptCount: number
  updatedAt: string
}

export interface ExcelSheetInfo {
  index: number
  name: string
  rowCount: number
  colCount: number
}

export interface ExcelMetadata {
  sheets: ExcelSheetInfo[]
}

export interface ExcelRowsPage {
  sheetIndex: number
  sheetName: string
  rowOffset: number
  rowLimit: number
  totalRows: number
  colCount: number
  hasMore: boolean
  rows: string[][]
}

export interface VideoProbe {
  container: string
  videoCodec: string
  audioCodec: string
  durationSeconds: number
  width: number
  height: number
  bitrate: number
  strategy: 'DIRECT_PLAY' | 'REMUX' | 'TRANSCODE' | 'UNKNOWN'
  status?: 'PENDING' | 'PROCESSING' | 'READY' | 'FAILED'
  reason: string
}

export interface StreamTicket {
  assetType?: 'ORIGINAL' | 'VIDEO_MP4' | 'VIDEO_HLS'
  ticket: string | null
  streamUrl: string
  expiresInSeconds: number
  mode?: 'DIRECT' | 'PROXY'
  expiresAt?: number
  proxyFallbackAllowed?: boolean
}

export interface ArchiveEntry {
  path: string
  name: string
  directory: boolean
  size: number
  compressedSize: number
  modifiedAt: string
}

export interface ArchiveListing {
  format: string
  totalEntries: number
  truncated: boolean
  entries: ArchiveEntry[]
}

export const mobileDriveApi = {
  screenImage: (node: DriveNode, versionId?: string, signal?: AbortSignal) =>
    request.download(`/v1/spaces/${node.spaceId}/nodes/${node.id}/live-photo/screen`, { versionId }, { silent: true, timeout: 60_000, signal }),
  imageCacheAllowed: (node: DriveNode, versionId?: string, signal?: AbortSignal) =>
    request.get<boolean>(`/v1/spaces/${node.spaceId}/nodes/${node.id}/live-photo/cache-allowed`, { versionId }, { silent: true, signal, headers: { 'X-Private-Token': '' } }),
  imagePreview: (node: DriveNode, versionId?: string, signal?: AbortSignal) =>
    request.download(`/v1/spaces/${node.spaceId}/nodes/${node.id}/live-photo/image`, { versionId }, { silent: true, timeout: 300_000, signal }),
  livePhotoOriginals: (node: DriveNode, versionId?: string) =>
    request.download(`/v1/spaces/${node.spaceId}/nodes/${node.id}/live-photo/originals`, { versionId }, { timeout: 300_000, silent: true }),
  motionPhoto: (node: DriveNode, versionId?: string) =>
    request.download(`/v1/spaces/${node.spaceId}/nodes/${node.id}/live-photo/motion-photo`, { versionId }, { timeout: 300_000, silent: true }),
  livePhotoPart: (node: DriveNode, kind: 'photo' | 'video' | 'poster', versionId?: string) =>
    request.download(`/v1/spaces/${node.spaceId}/nodes/${node.id}/live-photo/parts/${kind}`, { versionId }, { silent: true, timeout: 300_000 }),
  pairLivePhoto: (spaceId: string, nodeId: string, versionId: string, videoNodeId: string, posterNodeId?: string) =>
    request.post<LivePhotoState>(`/v1/spaces/${spaceId}/nodes/${nodeId}/live-photo`, { versionId, videoNodeId, posterNodeId }),
  livePhoto: (node: DriveNode, versionId?: string, retry = false) =>
    request.get<LivePhotoState>(`/v1/spaces/${node.spaceId}/nodes/${node.id}/live-photo`, { versionId, retry }, { silent: true }),
  livePhotoAddress: async (node: DriveNode, versionId?: string) => {
    const result = await request.post<{ streamUrl: string }>(`/v1/spaces/${node.spaceId}/nodes/${node.id}/preview/stream-ticket`, undefined,
      { params: { versionId, assetType: 'LIVE_PHOTO_MP4' }, silent: true })
    return resolveServerAssetUrl(result.streamUrl)
  },
  // Spaces
  spaces: () => request.get<Space[]>('/v1/spaces'),
  createSpace: (payload: {
    name: string
    kind?: 'PERSONAL' | 'SHARED' | 'PRIVATE'
    description?: string
    color?: string
    icon?: string
    sortOrder?: number
  }) => request.post<string>('/v1/spaces', payload),
  updateSpace: (
    id: string,
    payload: { name: string; sortOrder?: number; description?: string; color?: string; icon?: string },
  ) => request.put<void>(`/v1/spaces/${id}`, payload),
  deleteSpace: (id: string, confirmation: string) =>
    request.delete<void>(`/v1/spaces/${id}`, { confirmation }),
  convertToShared: (spaceId: string) => request.post<void>(`/v1/spaces/${spaceId}/convert-shared`),
  convertToPersonal: (spaceId: string, keepMembers = true) =>
    request.post<void>(`/v1/spaces/${spaceId}/convert-personal`, undefined, { params: { keepMembers } }),

  // Nodes & directory browsing
  nodes: (spaceId: string, params: NodeListQuery = {}, signal?: AbortSignal) =>
    request.get<NodePage>(`/v1/spaces/${spaceId}/nodes`, params, { signal }),
  stats: (spaceId: string, parentId = '0', hidden = false, signal?: AbortSignal) =>
    request.get<DirectoryStats>(`/v1/spaces/${spaceId}/stats`, { parentId, hidden }, { signal }),
  ancestors: (spaceId: string, nodeId: string, signal?: AbortSignal) =>
    request.get<DriveNode[]>(`/v1/spaces/${spaceId}/nodes/${nodeId}/ancestors`, undefined, { signal }),
  createFolder: (spaceId: string, parentId: string, name: string) =>
    request.post<DriveNode>(`/v1/spaces/${spaceId}/folders`, { parentId, name }),
  updateNode: (node: Pick<DriveNode, 'id' | 'spaceId' | 'parentId' | 'revision'>, name: string, parentId = node.parentId) =>
    request.patch<DriveNode>(`/v1/spaces/${node.spaceId}/nodes/${node.id}`, {
      name,
      parentId,
      revision: node.revision,
    }),
  transferNode: (
    node: Pick<DriveNode, 'id' | 'spaceId' | 'revision'>,
    targetSpaceId: string,
    targetParentId: string,
    mode: 'MOVE' | 'COPY',
    privacyMode: 'PRESERVE' | 'HIDDEN' | 'NORMAL' = 'PRESERVE',
  ) =>
    request.post<DriveNode>(`/v1/spaces/${node.spaceId}/nodes/${node.id}/transfer`, {
      targetSpaceId,
      targetParentId,
      mode,
      privacyMode,
      revision: node.revision,
    }),
  trashNode: (node: Pick<DriveNode, 'id' | 'spaceId' | 'revision'>) =>
    request.delete<void>(`/v1/spaces/${node.spaceId}/nodes/${node.id}`, { revision: node.revision }),
  restoreNode: (node: Pick<DriveNode, 'id' | 'spaceId'>) =>
    request.post<void>(`/v1/spaces/${node.spaceId}/nodes/${node.id}/restore`),
  purgeTrashNode: (spaceId: string, nodeId: string) =>
    request.delete<number>(`/v1/spaces/${spaceId}/trash/${nodeId}`),
  emptyTrash: (spaceId: string) => request.delete<number>(`/v1/spaces/${spaceId}/trash`),

  allFavorites: (params: { page?: number; pageSize?: number; query?: string; sort?: string; order?: 'asc' | 'desc' } = {}) =>
    request.get<NodePage>('/v1/favorites', params, { silent: true }),
  // Flags & quick access
  favoriteNodes: (spaceId: string, page = 1, pageSize = 200, sort: 'name' | 'updated' = 'name') =>
    request.get<NodePage>(`/v1/spaces/${spaceId}/nodes`, { favorites: true, page, pageSize, sort }, { silent: true }),
  setFavorite: (spaceId: string, nodeId: string, enabled: boolean) =>
    request.put<void>(`/v1/spaces/${spaceId}/nodes/${nodeId}/favorite`, undefined, { params: { enabled } }),
  setPin: (spaceId: string, nodeId: string, enabled: boolean) =>
    request.put<void>(`/v1/spaces/${spaceId}/nodes/${nodeId}/pin`, undefined, { params: { enabled } }),
  setHidden: (spaceId: string, nodeId: string, enabled: boolean) =>
    request.put<void>(`/v1/spaces/${spaceId}/nodes/${nodeId}/hidden`, undefined, { params: { enabled } }),
  listQuickAccess: () => request.get<QuickAccessItem[]>('/v1/quick-access'),
  listRecent: () => request.get<RecentAccessItem[]>('/v1/recent'),
  recordAccess: (spaceId: string, nodeId: string) =>
    request.post<void>(`/v1/spaces/${spaceId}/nodes/${nodeId}/access`, undefined, { silent: true }),
  getProgress: (spaceId: string, nodeId: string) =>
    request.get<{ nodeId: string; progressType: 'VIDEO' | 'PDF' | 'AUDIO'; positionValue: number; updatedAt: string } | null>(
      `/v1/spaces/${spaceId}/nodes/${nodeId}/progress`,
      undefined,
      { silent: true },
    ),
  saveProgress: (spaceId: string, nodeId: string, progressType: 'VIDEO' | 'PDF' | 'AUDIO', positionValue: number) =>
    request.put<{ nodeId: string; progressType: 'VIDEO' | 'PDF' | 'AUDIO'; positionValue: number; updatedAt: string }>(
      `/v1/spaces/${spaceId}/nodes/${nodeId}/progress`,
      { progressType, positionValue },
      { silent: true },
    ),

  // Undo & Batch
  issueUndo: (payload: {
    spaceId: string
    actionType: 'RENAME' | 'MOVE' | 'TRASH'
    summary: string
    nodeId: string
    oldName?: string
    oldParentId?: string
  }) => request.post<UndoTokenReceipt>('/v1/undo/issue', payload, { silent: true }),
  executeUndo: (tokenId: string) => request.post<void>(`/v1/undo/${tokenId}`),
  executeBatch: (
    spaceId: string,
    payload: {
      action: 'MOVE' | 'COPY' | 'DELETE'
      nodeIds: string[]
      targetSpaceId?: number
      targetParentId?: number
    },
  ) => request.post<BatchExecuteResult>(`/v1/spaces/${spaceId}/batch/execute`, payload),
  createZipBatch: (spaceId: string, nodeIds: string[]) =>
    request.post<BatchExecuteResult>(`/v1/spaces/${spaceId}/batch/zip`, { nodeIds }),
  downloadZipBatch: (jobId: string) => request.download(`/v1/batch/jobs/${jobId}/download`),

  // Content & thumbnail
  downloadContent: (
    spaceId: string,
    nodeId: string,
    versionId?: string,
    options?: {
      signal?: AbortSignal
      onDownloadProgress?: (event: { loaded: number; total?: number }) => void
    },
  ) =>
    request.download(
      `/v1/spaces/${spaceId}/nodes/${nodeId}/content`,
      versionId ? { versionId } : undefined,
      {
        timeout: 300_000,
        signal: options?.signal,
        onDownloadProgress: options?.onDownloadProgress,
      },
    ),
  textChunk: (
    spaceId: string,
    nodeId: string,
    params: { versionId?: string; offset?: number; limit?: number } = {},
    signal?: AbortSignal,
  ) => request.get<TextChunk>(`/v1/spaces/${spaceId}/nodes/${nodeId}/text`, params, { signal }),
  previewAsset: (
    spaceId: string,
    nodeId: string,
    assetType: 'OFFICE_PDF' | 'VIDEO_MP4',
    versionId?: string,
  ) =>
    request.get<PreviewAsset>(`/v1/spaces/${spaceId}/nodes/${nodeId}/preview/assets/${assetType}`, {
      versionId,
    }),
  retryPreviewAsset: (
    spaceId: string,
    nodeId: string,
    assetType: 'OFFICE_PDF' | 'VIDEO_MP4',
    versionId?: string,
  ) =>
    request.post<PreviewAsset>(
      `/v1/spaces/${spaceId}/nodes/${nodeId}/preview/assets/${assetType}/retry`,
      undefined,
      { params: { versionId } },
    ),
  previewAssetContent: (
    spaceId: string,
    nodeId: string,
    assetType: 'OFFICE_PDF' | 'VIDEO_MP4',
    versionId?: string,
  ) =>
    request.download(
      `/v1/spaces/${spaceId}/nodes/${nodeId}/preview/assets/${assetType}/content`,
      { versionId },
      { timeout: 180_000 },
    ),
  excelSheets: (spaceId: string, nodeId: string, versionId?: string) =>
    request.get<ExcelMetadata>(
      `/v1/spaces/${spaceId}/nodes/${nodeId}/preview/excel/sheets`,
      { versionId },
      { timeout: 120_000 },
    ),
  excelRows: (
    spaceId: string,
    nodeId: string,
    params: { versionId?: string; sheetIndex?: number; rowOffset?: number; rowLimit?: number } = {},
  ) =>
    request.get<ExcelRowsPage>(
      `/v1/spaces/${spaceId}/nodes/${nodeId}/preview/excel/rows`,
      params,
      { timeout: 120_000 },
    ),
  videoProbe: (spaceId: string, nodeId: string, versionId?: string) =>
    request.get<VideoProbe>(`/v1/spaces/${spaceId}/nodes/${nodeId}/preview/video/probe`, {
      versionId,
    }),
  videoSession: (spaceId: string, nodeId: string, versionId?: string, retry = false) =>
    request.post<import('@repo/drive-core/video-streaming').VideoStreamState>(
      `/v1/spaces/${spaceId}/nodes/${nodeId}/preview/video/session`, undefined, { params: { versionId, retry }, silent: true }),
  streamTicket: async (
    spaceId: string,
    nodeId: string,
    params: { versionId?: string; assetType?: 'ORIGINAL' | 'VIDEO_MP4' | 'VIDEO_HLS'; forceProxy?: boolean; quality?: 'AUTO' | 'ORIGINAL' } = {},
  ) => {
    const ticket = await request.post<StreamTicket>(
      `/v1/spaces/${spaceId}/nodes/${nodeId}/preview/stream-ticket`,
      undefined,
      { params },
    )
    return { ...ticket, streamUrl: resolveServerAssetUrl(ticket.streamUrl) }
  },
  archiveEntries: (spaceId: string, nodeId: string, versionId?: string) =>
    request.get<ArchiveListing>(
      `/v1/spaces/${spaceId}/nodes/${nodeId}/preview/archive/entries`,
      { versionId },
      { timeout: 120_000 },
    ),
  archiveExtract: (spaceId: string, nodeId: string, entryPath: string, versionId?: string) =>
    request.download(
      `/v1/spaces/${spaceId}/nodes/${nodeId}/preview/archive/extract`,
      { entryPath, versionId },
      { timeout: 120_000 },
    ),
  thumbnail: (spaceId: string, nodeId: string, width = 240, versionId?: string, signal?: AbortSignal) =>
    request.download(
      `/v1/spaces/${spaceId}/nodes/${nodeId}/preview/thumbnail`,
      { width, ...(versionId ? { versionId } : {}) },
      { silent: true, signal },
    ),
  replaceFile: (node: Pick<DriveNode, 'id' | 'spaceId' | 'parentId' | 'revision'>, file: File) =>
    request.upload(`/v1/spaces/${node.spaceId}/files`, file, {
      extraData: { parentId: node.parentId, replaceId: node.id, revision: node.revision },
    }),

  // Versions & global search
  versions: (spaceId: string, nodeId: string, ordinaryOnly = false) =>
    request.get<FileVersion[]>(`/v1/spaces/${spaceId}/nodes/${nodeId}/versions`, undefined, ordinaryOnly ? { headers: { 'X-Private-Token': '' }, silent: true } : undefined),
  restoreVersion: (spaceId: string, nodeId: string, versionId: string, revision: number) =>
    request.post<void>(
      `/v1/spaces/${spaceId}/nodes/${nodeId}/versions/${versionId}/restore`,
      undefined,
      { params: { revision } },
    ),
  search: (
    params: {
      query?: string
      spaceId?: string
      category?: string
      extension?: string
      includeContent?: boolean
      page?: number
      pageSize?: number
    },
    signal?: AbortSignal,
  ) => request.get<SearchResponse>('/v1/search', params, { signal }),

  // Private / hidden unlock & Vault
  vaultPasswordStatus: () =>
    request.get<VaultPasswordStatus>('/v1/me/private/password/status', undefined, { silent: true }),
  setupVaultPassword: (password: string) =>
    request.post<VaultPasswordStatus>('/v1/me/private/password/setup', { password }),
  changeVaultPassword: (currentPassword: string, newPassword: string) =>
    request.put<VaultPasswordStatus>('/v1/me/private/password', { currentPassword, newPassword }),
  resetVaultPassword: (loginPassword: string, newPassword: string) =>
    request.post<VaultPasswordStatus>('/v1/me/private/password/reset', { loginPassword, newPassword }),
  unlockPrivateSpace: (spaceId: string, password: string, idleMinutes = 15) =>
    request.post<UnlockPrivateResult>(`/v1/spaces/${spaceId}/private/unlock`, { password, idleMinutes }),
  lockPrivateSpace: (spaceId: string) =>
    request.post<void>(`/v1/spaces/${spaceId}/private/lock`),
  unlockVault: (password: string, idleMinutes = 15) =>
    request.post<UnlockPrivateResult>('/v1/me/private/unlock', { password, idleMinutes }),
  enrollVaultBiometric: (password: string, deviceId: string, idleMinutes: number) =>
    request.post<{ session: UnlockPrivateResult; credential: string }>('/v1/me/private/biometric/enroll', { password, deviceId, idleMinutes }, { silent: true }),
  unlockVaultBiometric: (credential: string, deviceId: string, idleMinutes: number) =>
    request.post<UnlockPrivateResult>('/v1/me/private/biometric/unlock', { credential, deviceId, idleMinutes }, { silent: true }),
  revokeVaultBiometric: (deviceId: string) =>
    request.post<void>('/v1/me/private/biometric/revoke', { deviceId }, { silent: true }),
  lockVault: () => request.post<void>('/v1/me/private/lock'),
  lockCurrentPrivateSession: (token: string) => request.post<void>('/v1/me/private/lock-current', undefined, { headers: { 'X-Private-Token': token }, silent: true }),
  privateOverview: () => request.get<PrivateOverview>('/v1/me/private/overview', undefined, { silent: true }),
  setSpacePrivate: (spaceId: string, enabled: boolean) =>
    request.put<void>(`/v1/me/private/spaces/${spaceId}`, undefined, { params: { enabled } }),

  // Super-admin read-only stats
  adminStats: () => request.get<Record<string, unknown>>('/v1/admin/stats', undefined, { silent: true }),

  backupSnapshot: (params: { spaceId: string; parentId: string; afterNodeId?: string; afterSourceId?: string; limit?: number }, signal?: AbortSignal) =>
    request.get<import('@/native/photo-backup').BackupSnapshotPage>('/v1/media/backup/snapshot', params, { signal, silent: true, timeout: 60_000 }),
  saveMediaSource: (payload: import('@/native/media-metadata').MediaSourceInput, signal?: AbortSignal) =>
    request.post<void>('/v1/media/source', payload, { signal, silent: true }),

  // Media timeline (M039 / M041)
  mediaTimeline: (params: { spaceId?: string; mediaType?: 'ALL' | 'IMAGE' | 'VIDEO'; sortBy?: 'TAKEN' | 'UPLOADED'; page?: number; pageSize?: number } = {}) =>
    request.get<{
      items: Array<{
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
      }>
      total: number
      page: number
      pageSize: number
      hasMore: boolean
    }>('/v1/media/timeline', params),

  // Server upload sessions
  uploadDirect: <T extends DirectSession>(session: T, file: Pick<File, 'size' | 'slice'>, progress?: (percent: number, message?: string) => void, signal?: AbortSignal, readPart?: (start: number, end: number) => Promise<Blob>, sendRange?: (url: string, index: number, start: number, end: number, signal: AbortSignal) => Promise<void>) =>
    executeDirectUpload({
      info: (id, sig) => request.post(`/v1/uploads/${id}/direct`, undefined, { signal: sig }),
      presign: (id, index, sig) => request.get(`/v1/uploads/${id}/direct/parts/${index}`, undefined, { signal: sig }),
      fallback: (id, sig) => request.post(`/v1/uploads/${id}/fallback`, undefined, { signal: sig }),
    }, session, file, progress, signal, undefined, readPart, sendRange),
  downloadUrl: (spaceId: string, nodeId: string, versionId?: string) =>
    request.post<{ mode: 'DIRECT' | 'PROXY'; url: string; filename: string; size: number; expiresInSeconds: number }>(
      `/v1/spaces/${spaceId}/nodes/${nodeId}/preview/download-url`,
      undefined,
      { params: versionId ? { versionId } : undefined },
    ),

  listUploads: () => request.get<UploadSession[]>('/v1/uploads'),
  listUploadsPaged: (params: { status?: string; page?: number; pageSize?: number } = {}) =>
    request.get<UploadSessionPagedResult>('/v1/uploads/paged', params),
  getUploadSession: (uploadId: string, signal?: AbortSignal) =>
    request.get<UploadSession>(`/v1/uploads/${uploadId}`, undefined, { signal, silent: true }),
  createUploadSession: (
    payload: { spaceId: string; parentId: string; name: string; size: number; mimeType: string; expectedSha256?: string },
    signal?: AbortSignal,
    requestId?: string,
    backupConflict?: UploadBackupConflict,
  ) => request.post<UploadSession>('/v1/uploads', payload, {
    signal,
    privateSpaceId: payload.spaceId,
    params: { ...(requestId ? { requestId } : {}), ...(backupConflict ? { backupConflict } : {}) },
  }),
  uploadChunk: (
    uploadId: string,
    chunkIndex: number,
    chunkBlob: Blob,
    filename: string,
    onChunkProgress: (loaded: number, total: number) => void,
    signal?: AbortSignal,
  ) => {
    const form = new FormData()
    form.append('file', chunkBlob, filename)
    return request.put<void>(`/v1/uploads/${uploadId}/chunks/${chunkIndex}`, form, {
      signal,
      timeout: 300_000,
      onUploadProgress: evt => onChunkProgress(evt.loaded ?? 0, evt.total || chunkBlob.size || 1),
    })
  },
  completeUploadSession: (uploadId: string, signal?: AbortSignal, expectedSha256?: string, backupConflict?: UploadBackupConflict) =>
    waitForUploadCompletion({
      signal,
      allowSkipped: Boolean(backupConflict && backupConflict !== 'LIVE'),
      requestCompletion: () => request.post<UploadSession>(`/v1/uploads/${uploadId}/finalize`, undefined, { signal, silent: true, params: { ...(expectedSha256 ? { expectedSha256 } : {}), ...(backupConflict ? { backupConflict } : {}) } }),
      getSession: () => request.get<UploadSession>(`/v1/uploads/${uploadId}`, undefined, { signal, silent: true }),
    }),
  cancelUploadSession: (uploadId: string) => request.delete<void>(`/v1/uploads/${uploadId}`),
}

export async function uploadFileDirect(
  spaceId: string,
  parentId: string,
  file: File,
  onProgress?: (percent: number, message?: string) => void,
  signal?: AbortSignal,
): Promise<string> {
  let upload = await request.post<UploadSession>(
    '/v1/uploads',
    { spaceId, parentId, name: file.name, size: file.size, mimeType: file.type || 'application/octet-stream' },
    { signal },
  )
  try {
    let fileId = upload.fileId || ''
    if (upload.status !== 'COMPLETED') {
      upload = await mobileDriveApi.uploadDirect(upload, file, onProgress, signal)
      const received = new Set(upload.received ?? [])
      for (let index = 0; index < upload.chunkCount; index++) {
        if (!received.has(index)) {
          const chunkBlob = file.slice(index * upload.chunkSize, Math.min(file.size, (index + 1) * upload.chunkSize))
          const form = new FormData()
          form.append('file', chunkBlob, file.name)
          await request.put(`/v1/uploads/${upload.id}/chunks/${index}`, form, {
            signal,
            timeout: 300_000,
            onUploadProgress: evt => {
              if (!onProgress) return
              const loaded = evt.loaded ?? 0
              const total = evt.total || chunkBlob.size || 1
              const fraction = Math.min(1, loaded / total)
              onProgress(Math.min(99, Math.round(((index + fraction) / upload.chunkCount) * 100)))
            },
          })
        }
        onProgress?.(Math.min(99, Math.round(((index + 1) / upload.chunkCount) * 100)))
      }
      onProgress?.(99, '正在合并与校验')
      fileId = await mobileDriveApi.completeUploadSession(upload.id, signal)
    }
    onProgress?.(100, '')
    return fileId
  } catch (error) {
    if (signal?.aborted && signal.reason === 'cancelled') await mobileDriveApi.cancelUploadSession(upload.id)
    throw error
  }
}
