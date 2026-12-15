import { Capacitor } from '@capacitor/core'
import { withExponentialBackoff } from '@repo/drive-core/upload-queue'
import { getAccessToken } from '@repo/session/auth'
import { getPrivateSpaceToken } from '@repo/session/private-session'

export interface UploadSessionLike {
  id: string
  chunkSize: number
  chunkCount: number
  received?: number[]
  status: string
  fileId?: string | null
  instantHit?: boolean
  uploadMode?: string
}

export interface ChunkedUploadStorage {
  getItem(key: string): string | null
  setItem(key: string, value: string): void
  removeItem(key: string): void
}

export interface ChunkedUploadDeps {
  getSession: (uploadId: string, signal?: AbortSignal) => Promise<UploadSessionLike>
  createSession: (
    payload: { spaceId: string; parentId: string; name: string; size: number; mimeType: string; expectedSha256?: string },
    signal?: AbortSignal,
    requestId?: string,
  ) => Promise<UploadSessionLike>
  uploadChunk: (
    uploadId: string,
    chunkIndex: number,
    chunkBlob: Blob,
    filename: string,
    onChunkProgress: (loaded: number, total: number) => void,
    signal?: AbortSignal,
  ) => Promise<void>
  completeSession: (uploadId: string, signal?: AbortSignal) => Promise<string>
  uploadDirect?: (session: UploadSessionLike, file: ChunkedUploadParams['file'], progress?: ChunkedUploadParams['onProgress'], signal?: AbortSignal) => Promise<UploadSessionLike>
  cancelSession?: (uploadId: string) => Promise<void>
  storage?: ChunkedUploadStorage | null
  sleep?: (ms: number, signal?: AbortSignal) => Promise<void>
  maxRetries?: number
  baseDelayMs?: number
}

export interface ChunkedUploadParams {
  spaceId: string
  parentId: string
  file: Pick<File, 'name' | 'size' | 'type' | 'lastModified' | 'slice'>
  name?: string
  expectedSha256?: string
  backupScope?: string
  onProgress?: (percent: number, message?: string) => void
  signal?: AbortSignal
}

/**
 * 计算文件 SHA-256 哈希（用于 M039 用户级秒传去重；仅对 <= 8MB 文件在前端计算，
 * 避免手机端大照片/视频全量读入内存导致刚入队时卡在 0% 或内存飙升）。
 */
export async function computeFileSha256(file: Blob, maxBytes = 8 * 1024 * 1024): Promise<string | undefined> {
  if (file.size <= 0 || file.size > maxBytes) return undefined
  const subtle = globalThis.crypto?.subtle
  if (!subtle) return undefined
  try {
    const buf = await file.arrayBuffer()
    const hash = await subtle.digest('SHA-256', buf)
    return Array.from(new Uint8Array(hash))
      .map(b => b.toString(16).padStart(2, '0'))
      .join('')
  } catch {
    return undefined
  }
}

export function uploadResumeKey(
  spaceId: string,
  parentId: string,
  file: Pick<File, 'name' | 'size' | 'lastModified'>,
  overrideName?: string,
): string {
  const effectiveName = overrideName || file.name
  return `cloudlane.mobile.upload.${spaceId}.${parentId}.${effectiveName}.${file.size}.${file.lastModified}`
}

export function formatBatchOutcomeMessage(
  actionLabel: string,
  result: {
    status: string
    totalCount: number
    successCount: number
    failedCount: number
    outcomes?: { nodeId: string; ok: boolean; message: string }[]
    errorMessage?: string | null
  },
): { ok: boolean; title: string; detail: string } {
  if (result.failedCount <= 0 && result.status !== 'PARTIAL' && result.status !== 'FAILED') {
    return {
      ok: true,
      title: `${actionLabel}完成（共 ${result.successCount} 项）`,
      detail: '',
    }
  }
  const failedReasons = (result.outcomes ?? [])
    .filter(o => !o.ok)
    .slice(0, 5)
    .map(o => o.message || `节点 ${o.nodeId} 失败`)
  const extra =
    (result.outcomes ?? []).filter(o => !o.ok).length > 5 ? ' 等' : ''
  const detail =
    failedReasons.length > 0
      ? failedReasons.join('；') + extra
      : result.errorMessage || '部分项目操作失败'

  return {
    ok: false,
    title: `${actionLabel}部分完成：成功 ${result.successCount} 项，失败 ${result.failedCount} 项`,
    detail,
  }
}

const pendingRequestIds = new Map<string, string>()
const activeH5UploadSessions = new Map<string, { spaceId: string; key: string; storage?: ChunkedUploadStorage | null }>()
let h5PagehideBound = false

function bindH5UploadPagehideCleanup() {
  if (h5PagehideBound || typeof window === 'undefined' || Capacitor.isNativePlatform()) return
  h5PagehideBound = true
  window.addEventListener('pagehide', () => {
    if (activeH5UploadSessions.size === 0) return
    const token = getAccessToken()
    for (const [id, meta] of activeH5UploadSessions.entries()) {
      try { meta.storage?.removeItem(meta.key) } catch { /* ignore */ }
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
    activeH5UploadSessions.clear()
  })
}

export async function executeChunkedUpload(
  deps: ChunkedUploadDeps,
  params: ChunkedUploadParams,
): Promise<string> {
  bindH5UploadPagehideCleanup()
  const { spaceId, parentId, file, onProgress, signal } = params
  const effectiveName = params.name || file.name
  const storage = deps.storage
  const key = (params.backupScope ? 'backup:' + params.backupScope + ':' : '') + uploadResumeKey(spaceId, parentId, file, effectiveName)
  const nextRequestId = () =>
    typeof globalThis.crypto?.randomUUID === 'function' ? globalThis.crypto.randomUUID() : undefined

  let session: UploadSessionLike | undefined
  try {
    const previousId = storage?.getItem(key)
    if (previousId) {
      try {
        session = await deps.getSession(previousId, signal)
      } catch (err) {
        const status = (err as { httpStatus?: number })?.httpStatus
        if (signal?.aborted || (status !== 404 && status !== 410)) throw err
        storage?.removeItem(key)
      }
    }

    if (!session || session.status === 'CANCELLED' || session.status === 'EXPIRED') {
      if (session) {
        storage?.removeItem(key)
        pendingRequestIds.delete(key)
      }
      const sha =
        params.expectedSha256 ??
        (file instanceof Blob ? await computeFileSha256(file) : undefined)
      let requestId = pendingRequestIds.get(key)
      if (!requestId) {
        requestId = nextRequestId()
        if (requestId) pendingRequestIds.set(key, requestId)
      }
      const payload = {
        spaceId,
        parentId,
        name: effectiveName,
        size: file.size,
        mimeType: file.type || 'application/octet-stream',
        ...(sha ? { expectedSha256: sha } : {}),
      }
      try {
        session = await deps.createSession(payload, signal, requestId)
      } catch (err) {
        const status = (err as { httpStatus?: number })?.httpStatus
        if (!requestId || signal?.aborted || (status !== 404 && status !== 410)) throw err
        requestId = nextRequestId()
        if (requestId) pendingRequestIds.set(key, requestId)
        session = await deps.createSession(payload, signal, requestId)
      }
      try {
        storage?.setItem(key, session.id)
      } catch {
        // ignore storage quota errors
      }
    }

    let fileId = session.fileId || ''
    if (session.status === 'SKIPPED' && params.backupScope) {
      onProgress?.(100, '已按备份策略跳过')
    } else if (session.status === 'COMPLETED') {
      onProgress?.(100)
    } else {
      if (!Capacitor.isNativePlatform() && !['QUEUED', 'PROCESSING'].includes(session.status)) {
        activeH5UploadSessions.set(session.id, { spaceId, key, storage })
      }
      if (session.uploadMode === 'DIRECT' && !deps.uploadDirect) throw new Error('此客户端暂不支持对象存储直传')
      if (deps.uploadDirect) session = await deps.uploadDirect(session, file, onProgress, signal)
      const received = new Set(session.received ?? [])
      const totalChunks = Math.max(1, session.chunkCount)
      for (let index = 0; !['QUEUED', 'PROCESSING'].includes(session.status) && index < totalChunks; index++) {
        if (signal?.aborted) throw new Error('上传已暂停')
        if (!received.has(index)) {
          const start = index * session.chunkSize
          const end = Math.min(file.size, (index + 1) * session.chunkSize)
          const chunkBlob = file.slice(start, end)
          await withExponentialBackoff(
            () =>
              deps.uploadChunk(
                session!.id,
                index,
                chunkBlob,
                effectiveName,
                (loaded, total) => {
                  const denom = total || chunkBlob.size || 1
                  const fraction = Math.min(1, loaded / denom)
                  onProgress?.(Math.min(99, Math.round(((index + fraction) / totalChunks) * 100)))
                },
                signal,
              ),
            {
              maxRetries: deps.maxRetries ?? 3,
              baseDelayMs: deps.baseDelayMs ?? 300,
              signal,
              sleep: deps.sleep,
            },
          )
        }
        onProgress?.(Math.min(99, Math.round(((index + 1) / totalChunks) * 100)))
      }

      activeH5UploadSessions.delete(session.id)
      onProgress?.(99, '正在合并与校验')
      fileId = await deps.completeSession(session.id, signal)
      onProgress?.(100, '')
    }

    activeH5UploadSessions.delete(session.id)
    try {
      storage?.removeItem(key)
      pendingRequestIds.delete(key)
    } catch {
      // ignore storage errors
    }
    return fileId
  } catch (error) {
    if (session) activeH5UploadSessions.delete(session.id)
    if (signal?.aborted && signal.reason === 'cancelled' && session && deps.cancelSession) {
      await deps.cancelSession(session.id)
      storage?.removeItem(key)
      pendingRequestIds.delete(key)
    }
    throw error
  }
}
