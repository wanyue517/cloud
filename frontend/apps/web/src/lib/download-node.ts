import { drive, type DriveNode } from '@/api/drive'
import { resolvePreviewKind } from '@repo/drive-core/preview-registry'
import { toast } from '@repo/ui/toast'
import { saveBlob } from '@/utils/request'

export async function downloadNode(node: DriveNode, versionId?: string): Promise<void> {
  const version = versionId ?? node.currentVersionId ?? undefined
  const stem = node.name.replace(/\.[^.]+$/, '')
  toast.info(`正在下载「${node.name}」…`)
  if (resolvePreviewKind(node.name, node.mimeType) === 'image') {
    let state = await drive.livePhoto(node, version)
    if (state.livePhoto) {
      if (/Android/i.test(navigator.userAgent)) {
        for (let attempt = 0; state.status !== 'READY' && attempt < 90; attempt++) {
          if (state.status === 'FAILED') throw new Error(state.errorMessage || '实况处理失败，请稍后重试')
          await new Promise(resolve => setTimeout(resolve, 1500))
          state = await drive.livePhoto(node, version)
        }
        if (state.status !== 'READY') throw new Error('实况仍在处理中，请稍后下载')
        saveBlob(await drive.motionPhoto(node, version), `${stem}MP.jpg`)
      } else {
        saveBlob(await drive.livePhotoOriginals(node, version), `${stem}.zip`)
      }
      return
    }
  }
  saveBlob(await drive.content(node, version), node.name)
}
