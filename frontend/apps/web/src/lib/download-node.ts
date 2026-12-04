import { drive, type DriveNode } from '@/api/drive'
import { resolvePreviewKind } from '@repo/drive-core/preview-registry'
import { saveBlob } from '@/utils/request'

function triggerNativeBrowserDownload(url: string, filename: string) {
  const a = document.createElement('a')
  a.href = url
  a.download = filename
  a.rel = 'noopener noreferrer'
  a.style.display = 'none'
  document.body.appendChild(a)
  a.click()
  a.remove()
}

export async function downloadNode(node: DriveNode, versionId?: string): Promise<void> {
  const version = versionId ?? node.currentVersionId ?? undefined
  const stem = node.name.replace(/\.[^.]+$/, '')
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
  if (typeof drive.downloadUrl === 'function' && typeof document !== 'undefined') {
    try {
      // 优先通过 R2 预签名直链或流式票据直连浏览器原生下载器（零内存占用、零服务器出站带宽）
      const info = await drive.downloadUrl(node, version)
      if (info?.url) {
        triggerNativeBrowserDownload(info.url, info.filename || node.name)
        return
      }
    } catch {
      // 兼容旧版后端回退到 Blob 下载
    }
  }
  saveBlob(await drive.content(node, version), node.name)
}
