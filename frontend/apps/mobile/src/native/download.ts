import { Capacitor, registerPlugin } from '@capacitor/core'
import { Directory, Filesystem } from '@capacitor/filesystem'

interface ExportBridge {
  exportFile(options: { sessionId: string; filename: string; mimeType: string }): Promise<{ saved: boolean }>
}
const iosExport = registerPlugin<ExportBridge>('LivePhoto')
const androidExport = registerPlugin<ExportBridge>('FileExport')

export async function saveNativeDownload(blob: Blob, filename: string): Promise<void> {
  const safe = filename.replace(/[\\/\x00-\x1f\x7f]/g, '_').trim()
  const name = !safe || safe === '.' || safe === '..' ? 'download' : safe
  const sessionId = crypto.randomUUID()
  const directory = `cloudlane-export/${sessionId}`
  const path = `${directory}/${name}`
  try {
    const chunkSize = 768 * 1024
    // Stage only an explicitly requested export; never expose the application's Documents directory.
    for (let offset = 0; offset < Math.max(1, blob.size); offset += chunkSize) {
      const bytes = new Uint8Array(await blob.slice(offset, offset + chunkSize).arrayBuffer())
      let binary = ''
      for (let i = 0; i < bytes.length; i += 0x8000) binary += String.fromCharCode(...bytes.subarray(i, i + 0x8000))
      const data = btoa(binary)
      if (offset === 0) await Filesystem.writeFile({ directory: Directory.Cache, path, data, recursive: true })
      else await Filesystem.appendFile({ directory: Directory.Cache, path, data })
    }
    const bridge = Capacitor.getPlatform() === 'ios' ? iosExport : androidExport
    const result = await bridge.exportFile({ sessionId, filename: name, mimeType: blob.type || 'application/octet-stream' })
    if (!result.saved) throw new Error('已取消保存文件')
  } finally {
    await Filesystem.rmdir({ directory: Directory.Cache, path: directory, recursive: true }).catch(() => {})
  }
}
