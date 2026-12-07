import { withExponentialBackoff } from '@repo/drive-core/upload-queue'

export interface DirectSession {
  id: string
  uploadMode?: string
  status: string
  chunkSize: number
  chunkCount: number
  received?: number[]
}

export interface DirectUploadClient {
  info: (id: string, signal?: AbortSignal) => Promise<{ received: number[]; concurrency: number; fallbackAllowed: boolean }>
  presign: (id: string, index: number, signal?: AbortSignal) => Promise<{ uploadUrl: string }>
  fallback: (id: string, signal?: AbortSignal) => Promise<DirectSession>
}

/** No application Authorization/private-token headers or cookies are sent to the storage host. */
export function putDirectPart(url: string, part: Blob, progress: (loaded: number) => void, signal?: AbortSignal): Promise<void> {
  return new Promise((resolve, reject) => {
    if (signal?.aborted) { reject(new Error('上传已暂停')); return }
    const xhr = new XMLHttpRequest()
    const cleanup = () => signal?.removeEventListener('abort', abort)
    const abort = () => { xhr.abort(); cleanup(); reject(new Error('上传已暂停')) }
    xhr.open('PUT', url)
    xhr.withCredentials = false
    xhr.timeout = 300_000
    xhr.upload.onprogress = event => progress(event.loaded)
    xhr.onload = () => {
      cleanup()
      if (xhr.status >= 200 && xhr.status < 300) resolve()
      else reject(new Error('文件上传失败，请稍后重试'))
    }
    xhr.onerror = () => { cleanup(); reject(new Error('无法连接上传服务，请检查网络后重试')) }
    xhr.ontimeout = () => { cleanup(); reject(new Error('上传超时，请检查网络后重试')) }
    signal?.addEventListener('abort', abort, { once: true })
    try { xhr.send(part) } catch (error) { cleanup(); reject(error) }
  })
}

export async function executeDirectUpload<T extends DirectSession>(
  client: DirectUploadClient,
  session: T,
  file: Pick<File, 'size' | 'slice'>,
  progress?: (percent: number, message?: string) => void,
  signal?: AbortSignal,
  send = putDirectPart,
  readPart?: (start: number, end: number) => Promise<Blob>,
  sendRange?: (url: string, index: number, start: number, end: number, signal: AbortSignal) => Promise<void>,
): Promise<T> {
  if (session.uploadMode !== 'DIRECT' || ['COMPLETED', 'QUEUED', 'PROCESSING'].includes(session.status)) return session
  const controller = new AbortController()
  const abort = () => controller.abort(signal?.reason)
  signal?.addEventListener('abort', abort, { once: true })
  if (signal?.aborted) abort()
  let fallbackAllowed: boolean | undefined
  try {
    const info = await client.info(session.id, controller.signal)
    fallbackAllowed = info.fallbackAllowed
    const received = new Set(info.received)
    const loaded = new Map<number, number>()
    const bytes = (index: number) => Math.min(session.chunkSize, Math.max(0, file.size - index * session.chunkSize))
    for (const index of received) loaded.set(index, bytes(index))
    const notify = () => progress?.(Math.min(99, Math.floor([...loaded.values()].reduce((a, b) => a + b, 0) / Math.max(1, file.size) * 100)), '正在上传')
    let next = 0
    const worker = async () => {
      while (next < session.chunkCount) {
        const index = next++
        if (received.has(index)) continue
        const start = index * session.chunkSize
        const end = Math.min(file.size, (index + 1) * session.chunkSize)
        const part = sendRange ? undefined : readPart ? await readPart(start, end) : file.slice(start, end)
        await withExponentialBackoff(async () => {
          const signed = await client.presign(session.id, index, controller.signal)
          loaded.set(index, 0)
          if (sendRange) await sendRange(signed.uploadUrl, index, start, end, controller.signal)
          else if (part) await send(signed.uploadUrl, part, value => { loaded.set(index, Math.min(value, part.size)); notify() }, controller.signal)
        }, { signal: controller.signal })
        loaded.set(index, end - start)
        received.add(index)
        notify()
      }
    }
    const results = await Promise.allSettled(Array.from({ length: Math.max(1, Math.min(sendRange ? 1 : 6, info.concurrency)) }, () =>
      worker().catch(error => { controller.abort(); throw error })))
    const failure = results.find((result): result is PromiseRejectedResult => result.status === 'rejected')
    if (failure) throw failure.reason
    return { ...session, received: [...received] }
  } catch (error) {
    if (signal?.aborted || fallbackAllowed === false) throw error
    const status = (error as { httpStatus?: number })?.httpStatus
    if (fallbackAllowed === undefined && status && status < 500) throw error
    // Initialization may fail before the client learns the policy. The authenticated
    // fallback endpoint is the authority and refuses fallback when disabled.
    try {
      const fallback = await client.fallback(session.id, signal)
      progress?.(0, '上传通道异常，正在自动切换线路重试…')
      return { ...session, ...fallback }
    } catch { throw error }
  } finally {
    controller.abort()
    signal?.removeEventListener('abort', abort)
  }
}
