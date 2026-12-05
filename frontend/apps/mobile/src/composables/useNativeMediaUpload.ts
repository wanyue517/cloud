import { ref } from 'vue'
import { formatBytes } from '@repo/drive-core/format'
import { normalizeErrorMessage } from '@repo/drive-core/errors'
import { showConfirmDialog, showToast } from '@/lib/feedback'
import { networkPrefs, networkStatus, shouldConfirmUploadOnNetwork } from '@/lib/network'
import { supportsNativeLivePhoto, uploadNativeMedia } from '@/native/live-photo'

export interface NativeMediaUploadOptions {
  spaceId: string
  parentId: string
  /** Optional guard checked before starting and before refreshing (e.g. vault token alive). */
  isActive?: () => boolean
  /** Called throttled (~800ms) after each uploaded item and once on final completion. */
  onRefresh: () => void | Promise<void>
  /** Optional error interceptor (e.g. 423 vault lock). Return true if handled. */
  onError?: (err: unknown) => boolean
}

/**
 * Shared native photo/Live Photo/video upload composable used by both
 * normal Files (`files/index.vue`) and Private Space (`private/index.vue`).
 */
export function useNativeMediaUpload() {
  const liveUploading = ref(false)
  const uploadingHint = ref('')

  async function runNativeMediaUpload(options: NativeMediaUploadOptions): Promise<void> {
    if (!supportsNativeLivePhoto()) return
    if (liveUploading.value) return
    if (options.isActive && !options.isActive()) return
    if (!networkStatus.online) {
      showToast('当前无网络连接，请联网后上传')
      return
    }

    liveUploading.value = true
    let lastRefreshAt = 0
    let pendingTimer: ReturnType<typeof setTimeout> | null = null

    const clearPending = () => {
      if (pendingTimer) {
        clearTimeout(pendingTimer)
        pendingTimer = null
      }
    }

    const scheduleRefresh = () => {
      const trigger = () => {
        pendingTimer = null
        lastRefreshAt = Date.now()
        if (!options.isActive || options.isActive()) {
          void options.onRefresh()
        }
      }
      const elapsed = Date.now() - lastRefreshAt
      if (elapsed >= 800) {
        clearPending()
        trigger()
      } else if (!pendingTimer) {
        pendingTimer = setTimeout(trigger, 800 - elapsed)
      }
    }

    try {
      const result = await uploadNativeMedia(
        options.spaceId,
        options.parentId,
        (message) => {
          uploadingHint.value = message
        },
        async (bytes) => {
          if (!shouldConfirmUploadOnNetwork(networkPrefs, networkStatus)) return true
          try {
            await showConfirmDialog({
              title: '移动网络上传提醒',
              message: `当前为移动网络，仍要上传所选照片和视频（${formatBytes(bytes)}）吗？`,
            })
            return true
          } catch {
            return false
          }
        },
        () => {
          scheduleRefresh()
        },
      )
      clearPending()
      if (options.isActive && !options.isActive()) return
      if (result.uploaded > 0) {
        await options.onRefresh()
      }
      if (!result.cancelled) {
        showToast(
          `已上传 ${result.uploaded} 项${result.errors.length ? `，${result.errors.length} 项失败：${result.errors[0]}` : ''}`,
        )
      }
    } catch (err) {
      if (options.onError?.(err)) return
      if ((err as { code?: string })?.code !== 'CANCELLED') {
        showToast(normalizeErrorMessage(err, '实况照片上传失败'))
      }
    } finally {
      clearPending()
      liveUploading.value = false
      uploadingHint.value = ''
    }
  }

  return {
    liveUploading,
    uploadingHint,
    runNativeMediaUpload,
  }
}
