<script setup lang="ts">
import { computed, nextTick, onBeforeUnmount, onMounted, ref, watch } from 'vue'
import Viewer from 'viewerjs'
import 'viewerjs/dist/viewer.css'
import { FlipHorizontal2, FlipVertical2, Loader2, RotateCcw, RotateCw, ZoomIn, ZoomOut, Maximize } from '@lucide/vue'
import { Button } from '@repo/ui/button'
import LivePhotoOverlay from '@repo/ui/LivePhotoOverlay.vue'
import { drive, type DriveNode, type Version } from '@/api/drive'
import { getOrFetchPreviewBlob, getOrFetchThumbnail, matchPreviewBlob, matchThumbnailBlob } from '@/lib/thumb-cache'

export interface ImagePreviewSource {
  cacheKey?: string
  thumbKey?: string
  initialThumbUrl?: string
  fetchThumbnail?: () => Promise<Blob>
  fetchFullImage: () => Promise<Blob>
  livePhotoIdentity?: string
  inspectLivePhoto?: (retry?: boolean) => Promise<{ livePhoto: boolean; status: string; errorMessage?: string | null }>
  livePhotoAddress?: () => Promise<string>
}

const props = defineProps<{
  node: DriveNode
  version?: Version
  canPrev?: boolean
  canNext?: boolean
  source?: ImagePreviewSource
}>()

defineEmits<{
  prev: []
  next: []
}>()

const loading = ref(true)
const upgrading = ref(false)
const error = ref('')
const thumbUrl = ref('')
const objectUrl = ref('')
const imgRef = ref<HTMLImageElement | null>(null)
const zoomPercent = ref(100)
let viewer: Viewer | null = null
let scaleX = 1
let scaleY = 1
let loadSeq = 0

const canBeLivePhoto = computed(() => /\.(heic|heif|jpe?g)$/i.test(props.node.name))

function destroyViewer() {
  if (viewer) {
    viewer.destroy()
    viewer = null
  }
}

function revokeUrls() {
  if (objectUrl.value) {
    if (objectUrl.value.startsWith('blob:')) URL.revokeObjectURL(objectUrl.value)
    objectUrl.value = ''
  }
  if (thumbUrl.value) {
    if (thumbUrl.value.startsWith('blob:')) URL.revokeObjectURL(thumbUrl.value)
    thumbUrl.value = ''
  }
}

async function initViewer() {
  await nextTick()
  destroyViewer()
  if (!imgRef.value) return
  scaleX = 1
  scaleY = 1
  viewer = new Viewer(imgRef.value, {
    inline: true,
    navbar: false,
    title: false,
    toolbar: false,
    tooltip: false,
    movable: true,
    zoomable: true,
    rotatable: true,
    scalable: true,
    transition: false,
    backdrop: false,
    button: false,
    zoom(event: CustomEvent<{ ratio: number }>) {
      zoomPercent.value = Math.round((event.detail?.ratio ?? 1) * 100)
    },
    viewed() {
      zoomPercent.value = 100
    },
  })
}

async function loadImage() {
  const seq = ++loadSeq
  error.value = ''
  upgrading.value = false
  destroyViewer()
  revokeUrls()
  const versionId = props.version?.id || props.node.currentVersionId || ''
  const src = props.source
  const cacheKey = src?.cacheKey ?? `img:${props.node.id}:${versionId}`
  const thumbKey = src?.thumbKey ?? `${props.node.id}:${versionId}:320`
  const sensitive = Boolean(props.node.hidden)

  try {
    // 1. Check in-memory full-res cache first (instant when preloaded or revisiting)
    const cachedFull = sensitive ? null : await matchPreviewBlob(cacheKey)
    if (seq !== loadSeq) return
    if (cachedFull) {
      objectUrl.value = URL.createObjectURL(cachedFull)
      loading.value = false
      await initViewer()
      return
    }

    // 2. Show already-cached thumbnail or direct initialThumbUrl immediately (0ms), otherwise fetch thumbnail in parallel
    const cachedThumb = sensitive ? null : matchThumbnailBlob(thumbKey)
    if (cachedThumb && cachedThumb.size > 0) {
      thumbUrl.value = URL.createObjectURL(cachedThumb)
      loading.value = false
      upgrading.value = true
    } else if (src?.initialThumbUrl) {
      thumbUrl.value = src.initialThumbUrl
      loading.value = false
      upgrading.value = true
    } else {
      loading.value = true
      const fetchThumb = src?.fetchThumbnail ?? (() => drive.thumbnail(props.node, 320, versionId || undefined))
      void (sensitive
        ? fetchThumb()
        : getOrFetchThumbnail(thumbKey, fetchThumb)
      )
        .then(blob => {
          if (seq !== loadSeq || objectUrl.value || !blob || blob.size === 0) return
          thumbUrl.value = URL.createObjectURL(blob)
          loading.value = false
          upgrading.value = true
        })
        .catch(() => {})
    }

    // 3. Fetch full-res image and seamlessly upgrade
    const fetchFull = src?.fetchFullImage ?? (() => drive.imagePreview(props.node, versionId || undefined))
    const blob = sensitive ? await fetchFull() : await getOrFetchPreviewBlob(cacheKey, fetchFull)
    if (seq !== loadSeq) return
    objectUrl.value = URL.createObjectURL(blob)
    loading.value = false
    upgrading.value = false
    await initViewer()
    if (thumbUrl.value) {
      if (thumbUrl.value.startsWith('blob:')) URL.revokeObjectURL(thumbUrl.value)
      thumbUrl.value = ''
    }
  } catch (e) {
    if (seq !== loadSeq) return
    upgrading.value = false
    if (!thumbUrl.value) {
      error.value = e instanceof Error ? e.message : '图片加载失败'
    }
  } finally {
    if (seq === loadSeq) {
      loading.value = false
      upgrading.value = false
    }
  }
}

function zoomIn() { viewer?.zoom(0.2) }
function zoomOut() { viewer?.zoom(-0.2) }
function resetView() { scaleX = 1; scaleY = 1; viewer?.reset() }
function rotateLeft() { viewer?.rotate(-90) }
function rotateRight() { viewer?.rotate(90) }
function flipHorizontal() { scaleX = -scaleX; viewer?.scaleX(scaleX) }
function flipVertical() { scaleY = -scaleY; viewer?.scaleY(scaleY) }

watch(() => [props.node.id, props.version?.id], () => { void loadImage() })
onMounted(() => { void loadImage() })
onBeforeUnmount(() => {
  loadSeq++
  destroyViewer()
  revokeUrls()
})
</script>

<template>
  <div class="relative flex h-full min-h-0 flex-1 items-center justify-center overflow-hidden bg-transparent">
    <p v-if="loading && !thumbUrl" role="status" class="text-sm text-muted-foreground">正在加载图片…</p>
    <p v-else-if="error && !thumbUrl" role="alert" class="text-sm text-destructive">{{ error }}</p>

    <!-- 缩略图瞬时占位层：高清原图就绪前立即可见，杜绝白屏等待 -->
    <img
      v-if="thumbUrl && !objectUrl"
      :src="thumbUrl"
      :alt="node.name"
      decoding="async"
      class="max-h-full max-w-full object-contain select-none transition-opacity duration-200"
    />
    <div
      v-if="upgrading"
      class="pointer-events-none absolute right-4 top-14 z-10 inline-flex items-center gap-1.5 rounded-full bg-background/85 px-3 py-1 text-xs text-muted-foreground shadow-sm border border-border/60"
    >
      <Loader2 :size="13" class="animate-spin text-primary" />
      <span>正在加载高清原图…</span>
    </div>

    <img v-show="!loading && !error && objectUrl" ref="imgRef" :src="objectUrl" :alt="node.name" decoding="async" class="hidden" />
    <LivePhotoOverlay
      v-if="canBeLivePhoto && (!source || (source.inspectLivePhoto && source.livePhotoAddress))"
      :identity="source?.livePhotoIdentity ?? `${node.spaceId}:${node.id}:${version?.id ?? node.currentVersionId}`"
      :inspect="retry => (source?.inspectLivePhoto ? source.inspectLivePhoto(retry) : drive.livePhoto(node, version?.id, retry))"
      :address="() => (source?.livePhotoAddress ? source.livePhotoAddress() : drive.livePhotoAddress(node, version?.id))"
    />
    <div v-if="!loading && !error && objectUrl" class="pointer-events-none absolute inset-x-3 bottom-5 z-10 flex justify-center">
      <div class="pointer-events-auto flex max-w-full items-center gap-1 overflow-x-auto rounded-full bg-background/90 px-3 py-2 shadow-lg backdrop-blur" role="toolbar" aria-label="图片操作">
        <Button variant="ghost" size="icon-sm" class="rounded-full" title="缩小" aria-label="缩小" @click="zoomOut"><ZoomOut :size="15" /></Button>
        <span class="min-w-[3.2rem] text-center text-xs tabular-nums text-muted-foreground">{{ zoomPercent }}%</span>
        <Button variant="ghost" size="icon-sm" class="rounded-full" title="放大" aria-label="放大" @click="zoomIn"><ZoomIn :size="15" /></Button>
        <Button variant="ghost" size="icon-sm" class="rounded-full" title="重置视图" aria-label="重置视图" @click="resetView"><Maximize :size="15" /></Button>
        <Button variant="ghost" size="icon-sm" class="rounded-full" title="向左旋转 90°" aria-label="向左旋转" @click="rotateLeft"><RotateCcw :size="15" /></Button>
        <Button variant="ghost" size="icon-sm" class="rounded-full" title="向右旋转 90°" aria-label="向右旋转" @click="rotateRight"><RotateCw :size="15" /></Button>
        <Button variant="ghost" size="icon-sm" class="rounded-full" title="左右翻转" aria-label="左右翻转" @click="flipHorizontal"><FlipVertical2 :size="15" /></Button>
        <Button variant="ghost" size="icon-sm" class="rounded-full" title="上下翻转" aria-label="上下翻转" @click="flipVertical"><FlipHorizontal2 :size="15" /></Button>
      </div>
    </div>
  </div>
</template>
