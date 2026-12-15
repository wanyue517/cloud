import { computed, ref } from 'vue'
import { normalizeErrorMessage } from '@repo/drive-core/errors'
import { showToast } from '@/lib/feedback'
import { enqueueNativeAlbumUpload, uploadState } from '@/stores/uploads'
import { supportsNativeLivePhoto } from '@/native/live-photo'

export interface NativeMediaUploadOptions {
  spaceId: string
  parentId: string
  /** Optional guard checked before starting (e.g. vault token alive). */
  isActive?: () => boolean
  /** Optional refresh callback (also automatically triggered per item via onUploadCompleted). */
  onRefresh?: () => void | Promise<void>
  /** Optional error interceptor (e.g. 423 vault lock). Return true if handled. */
  onError?: (err: unknown) => boolean
}

/**
 * Shared native photo/Live Photo/video upload composable used by both
 * normal Files (`files/index.vue`) and Private Space (`private/index.vue`).
 * Delegates all picked items directly into `uploadState` so every item is tracked
 * in 「传输任务」, supports pause/resume/retry, survives network drops & backgrounding,
 * and cleans up partial Live Photo tracks on cancel.
 */
export function useNativeMediaUpload() {
  const picking = ref(false)
  const localHint = ref('')

  const uploadingHint = computed({
    get: () => localHint.value || uploadState.albumBannerMessage,
    set: (val: string) => {
      localHint.value = val
    },
  })

  const liveUploading = computed(() => picking.value || Boolean(uploadState.albumBannerMessage))

  async function runNativeMediaUpload(options: NativeMediaUploadOptions): Promise<void> {
    if (!supportsNativeLivePhoto()) return
    if (picking.value) return
    if (options.isActive && !options.isActive()) return

    picking.value = true
    try {
      const result = await enqueueNativeAlbumUpload(
        options.spaceId,
        options.parentId,
        (message) => {
          localHint.value = message
        },
      )
      if (!result.cancelled && result.enqueued > 0) {
        showToast(
          `已加入传输任务（${result.enqueued} 项）${result.errors.length ? `，${result.errors.length} 项读取失败` : ''}`,
        )
      } else if (result.errors.length > 0) {
        showToast(`相册读取失败：${result.errors[0]}`)
      }
    } catch (err) {
      if (options.onError?.(err)) return
      if ((err as { code?: string })?.code !== 'CANCELLED') {
        showToast(normalizeErrorMessage(err, '相册选择失败'))
      }
    } finally {
      picking.value = false
      localHint.value = ''
    }
  }

  return {
    liveUploading,
    uploadingHint,
    runNativeMediaUpload,
  }
}
