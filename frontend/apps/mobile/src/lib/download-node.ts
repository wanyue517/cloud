import { mobileDriveApi, type DriveNode } from '@/api/drive'
import { saveNativeLivePhoto, supportsNativeLivePhoto } from '@/native/live-photo'
import { resolvePreviewKind } from '@repo/drive-core/preview-registry'
import { enqueueNativeDownload, isNativeDownloadQueueEnabled, type DownloadTarget } from '@/stores/downloads'
import { triggerBlobDownload } from './file-actions'

export interface DownloadNodeOptions {
  target?: 'auto' | DownloadTarget
}

export async function downloadNode(
  node: DriveNode,
  versionId?: string,
  options?: DownloadNodeOptions,
): Promise<void> {
  if (isNativeDownloadQueueEnabled()) {
    await enqueueNativeDownload(node, versionId, options?.target ?? 'auto')
    return
  }

  const version = versionId ?? node.currentVersionId ?? undefined
  const stem = node.name.replace(/\.[^.]+$/, '')
  if (resolvePreviewKind(node.name, node.mimeType) === 'image') {
    let state = await mobileDriveApi.livePhoto(node, version)
    if (state.livePhoto) {
      if (supportsNativeLivePhoto()) {
        await saveNativeLivePhoto(node, version)
      } else if (/Android/i.test(navigator.userAgent)) {
        for (let attempt = 0; state.status !== 'READY' && attempt < 90; attempt++) {
          if (state.status === 'FAILED') throw new Error(state.errorMessage || '实况处理失败，请稍后重试')
          await new Promise(resolve => setTimeout(resolve, 1500))
          state = await mobileDriveApi.livePhoto(node, version)
        }
        if (state.status !== 'READY') throw new Error('实况仍在处理中，请稍后下载')
        await triggerBlobDownload(await mobileDriveApi.motionPhoto(node, version), `${stem}MP.jpg`)
      } else {
        await triggerBlobDownload(await mobileDriveApi.livePhotoOriginals(node, version), `${stem}.zip`)
      }
      return
    }
  }
  await triggerBlobDownload(await mobileDriveApi.downloadContent(node.spaceId, node.id, version), node.name)
}
