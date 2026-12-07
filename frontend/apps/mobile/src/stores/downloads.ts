import { computed, reactive } from 'vue'
import { Capacitor } from '@capacitor/core'
import { createTransferSpeedMeter } from '@repo/drive-core/format'
import { normalizeErrorMessage } from '@repo/drive-core/errors'
import { resolvePreviewKind } from '@repo/drive-core/preview-registry'
import { getAccessToken } from '@repo/session/auth'
import { getPrivateSpaceToken } from '@repo/session/private-session'
import { mobileDriveApi, type DriveNode } from '@/api/drive'
import { getServerOrigin } from '@/native/server-config'
import { saveNativeLivePhoto, supportsNativeLivePhoto } from '@/native/live-photo'
import {
  downloadNativeStreaming,
  saveNativeDownload,
  saveNativeMediaToPhotos,
  supportsNativeStreamingDownload,
  supportsSaveToPhotos,
} from '@/native/download'
import { showToast } from '@/lib/feedback'

export type DownloadTaskStatus = 'queued' | 'downloading' | 'saving' | 'completed' | 'error' | 'cancelled'
export type DownloadTarget = 'photos' | 'file'

export interface DownloadTaskItem {
  id: string
  node: DriveNode
  versionId?: string
  name: string
  spaceId: string
  size: number
  target: DownloadTarget
  mediaKind: 'image' | 'video' | 'other'
  status: DownloadTaskStatus
  percent: number
  loadedBytes: number
  speedBps: number
  etaSeconds: number | null
  message: string
  createdAt: number
}

let seq = 0
let maxConcurrentDownloads = 3
let activeDownloadWorkers = 0
const controllers = new Map<string, AbortController>()
const pendingResolvers = new Map<string, { resolve: () => void; reject: (err: unknown) => void }>()

export function setDownloadConcurrency(n: number) {
  const safe = Math.max(1, Math.min(6, Math.round(Number(n) || 3)))
  if (safe !== maxConcurrentDownloads) {
    maxConcurrentDownloads = safe
    pumpDownloads()
  }
}

export const downloadState = reactive<{
  items: DownloadTaskItem[]
}>({
  items: [],
})

export const activeDownloadItems = computed(() =>
  downloadState.items.filter(i => i.status === 'queued' || i.status === 'downloading' || i.status === 'saving'),
)

export const completedDownloadItems = computed(() =>
  downloadState.items.filter(i => i.status === 'completed'),
)

export const failedDownloadItems = computed(() =>
  downloadState.items.filter(i => i.status === 'error' || i.status === 'cancelled'),
)

export function isNativeDownloadQueueEnabled(): boolean {
  return Capacitor.isNativePlatform()
}

export function resolveDownloadMediaKind(node: DriveNode): 'image' | 'video' | 'other' {
  const kind = resolvePreviewKind(node.name, node.mimeType)
  if (kind === 'image') return 'image'
  if (kind === 'video') return 'video'
  return 'other'
}

export async function enqueueNativeDownload(
  node: DriveNode,
  versionId?: string,
  preferredTarget: 'auto' | DownloadTarget = 'auto',
): Promise<void> {
  const mediaKind = resolveDownloadMediaKind(node)
  const target: DownloadTarget =
    preferredTarget === 'auto'
      ? mediaKind !== 'other' && supportsSaveToPhotos()
        ? 'photos'
        : 'file'
      : preferredTarget === 'photos' && mediaKind !== 'other' && supportsSaveToPhotos()
        ? 'photos'
        : 'file'

  const item: DownloadTaskItem = reactive({
    id: `dl-${++seq}-${Date.now()}`,
    node,
    versionId,
    name: node.name,
    spaceId: node.spaceId,
    size: Number(node.size || 0),
    target,
    mediaKind,
    status: 'queued',
    percent: 0,
    loadedBytes: 0,
    speedBps: 0,
    etaSeconds: null,
    message: '排队等待下载…',
    createdAt: Date.now(),
  })
  downloadState.items.unshift(item)
  return new Promise<void>((resolve, reject) => {
    pendingResolvers.set(item.id, { resolve, reject })
    pumpDownloads()
  })
}

function pumpDownloads() {
  while (activeDownloadWorkers < maxConcurrentDownloads) {
    // Pick oldest queued item (items are unshifted, so scan from the end)
    let next: DownloadTaskItem | undefined
    for (let i = downloadState.items.length - 1; i >= 0; i--) {
      if (downloadState.items[i]!.status === 'queued') {
        next = downloadState.items[i]
        break
      }
    }
    if (!next) break
    activeDownloadWorkers++
    const target = next
    void runDownloadItem(target)
      .then(() => {
        pendingResolvers.get(target.id)?.resolve()
      })
      .catch(err => {
        const resolver = pendingResolvers.get(target.id)
        if (resolver) resolver.reject(err)
        else showToast(normalizeErrorMessage(err, '下载失败'))
      })
      .finally(() => {
        pendingResolvers.delete(target.id)
        activeDownloadWorkers = Math.max(0, activeDownloadWorkers - 1)
        pumpDownloads()
      })
  }
}

async function runDownloadItem(item: DownloadTaskItem): Promise<void> {
  const ctrl = new AbortController()
  controllers.set(item.id, ctrl)
  const meter = createTransferSpeedMeter()
  item.status = 'downloading'
  item.percent = 0
  item.loadedBytes = 0
  item.speedBps = 0
  item.etaSeconds = null
  item.message = '正在下载…'

  const version = item.versionId ?? item.node.currentVersionId ?? undefined
  try {
    if (item.mediaKind === 'image' && item.target === 'photos' && supportsNativeLivePhoto()) {
      try {
        const state = await mobileDriveApi.livePhoto(item.node, version)
        if (state.livePhoto) {
          item.status = 'saving'
          item.percent = 60
          item.message = '正在保存实况照片到相册…'
          await saveNativeLivePhoto(item.node, version)
          item.percent = 100
          item.status = 'completed'
          item.speedBps = 0
          item.etaSeconds = null
          item.message = '已保存到系统相册'
          showToast('实况照片已保存到相册')
          return
        }
      } catch {
        // Non-live or inspect failed; continue with standard photo download
      }
    }

    // 大文件（>= 20MB）或视频在 iOS 上直接走原生 URLSessionDownloadTask 流式落盘，避免 WKWebView 内存溢出闪退
    if (supportsNativeStreamingDownload() && (item.mediaKind === 'video' || item.size >= 20 * 1024 * 1024)) {
      const ticket = await mobileDriveApi.downloadUrl(item.node.spaceId, item.node.id, version)
      const fullUrl = /^https?:\/\//i.test(ticket.url)
        ? ticket.url
        : `${getServerOrigin().replace(/\/$/, '')}${ticket.url.startsWith('/') ? '' : '/'}${ticket.url}`
      item.percent = 30
      item.message = item.target === 'photos' ? '正在下载并保存到相册…' : '正在高速下载…'
      const access = getAccessToken()
      const pToken = getPrivateSpaceToken(item.node.spaceId)
      await downloadNativeStreaming({
        url: fullUrl,
        filename: item.name,
        target: item.target,
        mediaKind: item.mediaKind,
        authorization: ticket.mode === 'PROXY' && access ? `Bearer ${access}` : undefined,
        privateToken: ticket.mode === 'PROXY' && pToken ? pToken : undefined,
      })
      item.percent = 100
      item.status = 'completed'
      item.speedBps = 0
      item.etaSeconds = null
      item.message = item.target === 'photos' ? '已保存到系统相册' : '已保存到文件'
      showToast(item.target === 'photos' ? (item.mediaKind === 'video' ? '视频已保存到相册' : '图片已保存到相册') : '已保存到文件')
      return
    }

    const blob = await mobileDriveApi.downloadContent(item.node.spaceId, item.node.id, version, {
      signal: ctrl.signal,
      onDownloadProgress: event => {
        const total = event.total && event.total > 0 ? event.total : item.size
        const loaded = Math.max(0, event.loaded || 0)
        item.loadedBytes = loaded
        if (total > 0) {
          item.size = total
          item.percent = Math.min(99, Math.round((loaded / total) * 100))
          const sample = meter.sample(loaded, total)
          item.speedBps = sample.speedBps
          item.etaSeconds = sample.etaSeconds
        }
        item.message = '正在下载'
      },
    })

    if (ctrl.signal.aborted) {
      item.status = 'cancelled'
      item.speedBps = 0
      item.etaSeconds = null
      item.message = '已取消'
      return
    }

    item.status = 'saving'
    item.percent = 99
    item.speedBps = 0
    item.etaSeconds = null
    item.message = item.target === 'photos' ? '正在写入系统相册…' : '正在导出到文件…'

    if (item.target === 'photos' && (item.mediaKind === 'image' || item.mediaKind === 'video')) {
      await saveNativeMediaToPhotos(blob, item.name, item.mediaKind)
      item.percent = 100
      item.status = 'completed'
      item.message = '已保存到系统相册'
      showToast(item.mediaKind === 'video' ? '视频已保存到相册' : '图片已保存到相册')
    } else {
      await saveNativeDownload(blob, item.name)
      item.percent = 100
      item.status = 'completed'
      item.message = '已保存到文件'
    }
  } catch (err) {
    item.speedBps = 0
    item.etaSeconds = null
    if (ctrl.signal.aborted || item.status === 'cancelled') {
      item.status = 'cancelled'
      item.message = '已取消'
      return
    }
    item.status = 'error'
    item.message = normalizeErrorMessage(err, '下载失败')
    throw err
  } finally {
    controllers.delete(item.id)
  }
}

export function cancelDownloadTask(id: string) {
  const item = downloadState.items.find(i => i.id === id)
  if (!item) return
  item.status = 'cancelled'
  item.speedBps = 0
  item.etaSeconds = null
  item.message = '已取消'
  controllers.get(id)?.abort('cancelled')
  pendingResolvers.get(id)?.resolve()
  pendingResolvers.delete(id)
}

export function retryDownloadTask(id: string) {
  const item = downloadState.items.find(i => i.id === id)
  if (!item || (item.status !== 'error' && item.status !== 'cancelled')) return
  item.status = 'queued'
  item.percent = 0
  item.loadedBytes = 0
  item.speedBps = 0
  item.etaSeconds = null
  item.message = '排队等待下载…'
  pumpDownloads()
}

export function clearFinishedDownloadTasks() {
  for (let i = downloadState.items.length - 1; i >= 0; i--) {
    const status = downloadState.items[i]!.status
    if (status === 'completed' || status === 'cancelled' || status === 'error') {
      downloadState.items.splice(i, 1)
    }
  }
}
