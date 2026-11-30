<script setup lang="ts">
import { computed, onBeforeUnmount, onMounted, ref, watch } from 'vue'
import {
  File,
  FileArchive,
  FileAudio,
  FileCode2,
  FileImage,
  FileSpreadsheet,
  FileText,
  FileVideo,
} from '@lucide/vue'
import { mobileDriveApi } from '@/api/drive'
import folderIllustration from '@/assets/illustrations/folder.svg'
import { getMobileThumbWidth, networkPrefs, networkStatus } from '@/lib/network'
import { mobileThumbCache, supportsFileThumbnail } from '@/lib/thumb-cache'

export interface ThumbNodeLike {
  id: string
  spaceId: string
  name: string
  nodeType: 'FILE' | 'FOLDER'
  mimeType?: string
  currentVersionId?: string | null
  revision?: number
}

const props = withDefaults(
  defineProps<{
    node: ThumbNodeLike
    variant?: 'list' | 'grid'
    aspectRatio?: '1:1' | '4:3' | '16:9'
    fit?: 'cover' | 'contain'
    /** 仅内存临时缓存模式（私密空间/隐藏项专用，绝不写入持久化 Cache Storage，卸载即销毁） */
    ephemeral?: boolean
  }>(),
  {
    variant: 'list',
    aspectRatio: '1:1',
    fit: 'cover',
    ephemeral: false,
  },
)

const rootEl = ref<HTMLElement | null>(null)
const thumbUrl = ref<string | null>(null)
const imageReady = ref(false)
watch(thumbUrl, () => { imageReady.value = false })
const visible = ref(false)
let observer: IntersectionObserver | null = null
let ephemeralObjectUrl: string | null = null
let thumbnailRetry: ReturnType<typeof setTimeout> | undefined
let thumbnailAttempts = 0
let disposed = false

async function fetchThumbnail(width: number) {
  const node = props.node
  const blob = await mobileDriveApi.thumbnail(node.spaceId, node.id, width, node.currentVersionId ?? undefined)
  if (disposed || node.id !== props.node.id || node.currentVersionId !== props.node.currentVersionId) return null
  if (blob && blob.size === 0 && ++thumbnailAttempts < 10) {
    clearTimeout(thumbnailRetry)
    thumbnailRetry = setTimeout(() => { void loadThumb() }, 3000)
  }
  return blob
}

function revokeEphemeralUrl() {
  if (ephemeralObjectUrl) {
    URL.revokeObjectURL(ephemeralObjectUrl)
    ephemeralObjectUrl = null
  }
}

const canThumb = computed(() => supportsFileThumbnail(props.node))

const isVideo = computed(() => {
  if (props.node.nodeType !== 'FILE') return false
  const mime = (props.node.mimeType || '').toLowerCase()
  const ext = props.node.name.includes('.') ? props.node.name.split('.').pop()?.toLowerCase() || '' : ''
  return mime.startsWith('video/') || ['mp4', 'webm', 'mov', 'mkv', 'avi', 'm4v', 'flv', 'wmv', 'ogv'].includes(ext)
})

const iconMeta = computed(() => {
  if (props.node.nodeType === 'FOLDER') {
    return { icon: File, cls: '', badge: '' }
  }
  const mime = (props.node.mimeType || '').toLowerCase()
  const ext = props.node.name.includes('.') ? props.node.name.split('.').pop()?.toLowerCase() || '' : ''

  if (mime.startsWith('image/')) {
    return { icon: FileImage, cls: 'bg-emerald-500/10 text-emerald-600 dark:text-emerald-400', badge: '图片' }
  }
  if (mime.startsWith('video/') || isVideo.value) {
    return { icon: FileVideo, cls: 'bg-purple-500/10 text-purple-600 dark:text-purple-400', badge: '视频' }
  }
  if (mime.startsWith('audio/')) {
    return { icon: FileAudio, cls: 'bg-pink-500/10 text-pink-600 dark:text-pink-400', badge: '音频' }
  }
  if (mime === 'application/pdf' || ext === 'pdf') {
    return { icon: FileText, cls: 'bg-red-500/10 text-red-600 dark:text-red-400', badge: 'PDF' }
  }
  if (['xls', 'xlsx', 'csv'].includes(ext) || mime.includes('spreadsheet')) {
    return { icon: FileSpreadsheet, cls: 'bg-green-500/10 text-green-600 dark:text-green-400', badge: '表格' }
  }
  if (['zip', 'tar', 'gz', 'tgz', 'rar', '7z'].includes(ext) || mime.includes('zip') || mime.includes('archive')) {
    return { icon: FileArchive, cls: 'bg-amber-500/10 text-amber-600 dark:text-amber-400', badge: '压缩' }
  }
  if (
    ['ts', 'tsx', 'js', 'jsx', 'vue', 'java', 'py', 'go', 'rs', 'json', 'yml', 'yaml', 'md', 'html', 'css', 'sql', 'sh'].includes(ext) ||
    mime.startsWith('text/')
  ) {
    return { icon: FileCode2, cls: 'bg-sky-500/10 text-sky-600 dark:text-sky-400', badge: ext ? ext.toUpperCase().slice(0, 4) : '文本' }
  }
  if (['doc', 'docx'].includes(ext)) {
    return { icon: FileText, cls: 'bg-blue-500/10 text-blue-600 dark:text-blue-400', badge: 'DOC' }
  }
  if (['ppt', 'pptx'].includes(ext)) {
    return { icon: FileText, cls: 'bg-orange-500/10 text-orange-600 dark:text-orange-400', badge: 'PPT' }
  }
  return { icon: File, cls: 'bg-muted text-muted-foreground', badge: ext ? ext.toUpperCase().slice(0, 4) : '文件' }
})

async function loadThumb() {
  if (!canThumb.value || !visible.value) return
  const width = getMobileThumbWidth(networkPrefs, networkStatus)
  if (props.ephemeral) {
    try {
      const blob = await fetchThumbnail(width)
      if (blob && blob.size > 0) {
        revokeEphemeralUrl()
        ephemeralObjectUrl = URL.createObjectURL(blob)
        thumbUrl.value = ephemeralObjectUrl
      }
    } catch {
      // ignore missing thumbnail
    }
    return
  }
  const verKey = props.node.currentVersionId || String(props.node.revision ?? '')
  const key = `${props.node.spaceId}:${props.node.id}:${verKey}:${width}`
  const cached = mobileThumbCache.get(key)
  if (cached) {
    thumbUrl.value = cached
    return
  }
  const url = await mobileThumbCache.getOrFetch(key, async () => {
    try {
      return await fetchThumbnail(width)
    } catch {
      return null
    }
  })
  if (url) thumbUrl.value = url
}

onMounted(() => {
  if (!canThumb.value) return
  if (typeof IntersectionObserver !== 'undefined' && rootEl.value) {
    observer = new IntersectionObserver(
      entries => {
        if (entries.some(e => e.isIntersecting)) {
          visible.value = true
          observer?.disconnect()
          observer = null
          void loadThumb()
        }
      },
      { rootMargin: '160px' },
    )
    observer.observe(rootEl.value)
  } else {
    visible.value = true
    void loadThumb()
  }
})

watch(
  () => [props.node.id, props.node.revision, props.node.currentVersionId],
  () => {
    clearTimeout(thumbnailRetry)
    thumbnailAttempts = 0
    revokeEphemeralUrl()
    thumbUrl.value = null
    if (visible.value && canThumb.value) {
      void loadThumb()
    }
  },
)

onBeforeUnmount(() => {
  disposed = true
  clearTimeout(thumbnailRetry)
  observer?.disconnect()
  observer = null
  revokeEphemeralUrl()
})
</script>

<template>
  <div
    ref="rootEl"
    class="relative flex items-center justify-center shrink-0 select-none"
    :style="props.variant === 'grid' ? { aspectRatio: props.aspectRatio.replace(':', '/') } : undefined"
    :class="[
      props.variant === 'grid' ? 'w-full min-w-0 overflow-hidden' : 'h-10 w-10',
      props.node.nodeType === 'FOLDER' ? 'overflow-visible rounded-none' : props.variant === 'grid' ? 'overflow-hidden rounded-xl' : 'overflow-hidden rounded-md',
      props.node.nodeType === 'FOLDER' ? 'bg-transparent' : thumbUrl ? 'bg-muted' : iconMeta.cls,
    ]"
  >
    <img
      v-if="props.node.nodeType === 'FOLDER'"
      :src="folderIllustration"
      alt="" aria-hidden="true" draggable="false"
      class="absolute inset-0 m-auto object-contain pointer-events-none select-none"
      :class="props.variant === 'grid' ? 'h-[94%] w-[94%]' : 'h-full w-full'"
    />
    <img
      v-else-if="thumbUrl"
      :src="thumbUrl"
      :alt="props.node.name"
      class="absolute inset-0 h-full w-full pointer-events-none select-none transition-opacity duration-200"
      draggable="false"
      :class="[props.fit === 'contain' ? 'object-contain' : 'object-cover', { 'opacity-0': !imageReady }]"
      @load="imageReady = true"
      loading="lazy"
      @error="thumbUrl = null"
    />
    <component :is="iconMeta.icon" v-else :size="props.variant === 'grid' ? 30 : 20" />

    <span v-if="thumbUrl && !imageReady" class="ios-skeleton absolute inset-0" aria-hidden="true" />
    <!-- 视频缩略图播放角标 -->
    <span
      v-if="thumbUrl && isVideo"
      class="pointer-events-none absolute inset-0 flex items-center justify-center bg-black/20"
    >
      <span
        class="flex items-center justify-center rounded-full bg-black/60 text-white"
        :class="props.variant === 'grid' ? 'h-8 w-8' : 'h-5 w-5'"
      >
        <svg
          :width="props.variant === 'grid' ? 14 : 10"
          :height="props.variant === 'grid' ? 14 : 10"
          viewBox="0 0 16 16" fill="currentColor" class="shrink-0 text-white" aria-hidden="true"
        >
          <!-- Triangle's visual center of mass sits at (8, 8). -->
          <path d="M5 3 14 8 5 13Z" />
        </svg>
      </span>
    </span>

    <span
      v-if="props.variant === 'grid' && iconMeta.badge && !thumbUrl"
      class="absolute top-1.5 left-1.5 rounded bg-background/85 px-1.5 py-0.5 text-[12px] font-medium text-foreground shadow-xs"
    >
      {{ iconMeta.badge }}
    </span>
  </div>
</template>
