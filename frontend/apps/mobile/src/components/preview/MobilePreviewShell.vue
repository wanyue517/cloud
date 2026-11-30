<script setup lang="ts">
import { computed, defineAsyncComponent, onBeforeUnmount, ref, watch } from 'vue'
import { showToast } from '@/lib/feedback'
import {
  ArrowLeft,
  Download,
  Info,
  Loader2,
  MoreHorizontal,
  RotateCcw,
  RotateCw,
  Share2,
  Star,
  ZoomIn,
} from '@lucide/vue'
import { normalizeErrorMessage } from '@repo/drive-core/errors'
import { previewKindLabel, resolvePreviewKind } from '@repo/drive-core/preview-registry'
import { mobileDriveApi, type DriveNode } from '@/api/drive'
import { downloadNode } from '@/lib/download-node'
import PreviewLoading from '@/components/ios/PreviewLoading.vue'
import PreviewLoadError from '@/components/ios/PreviewLoadError.vue'
import { useOverlayLock } from '@/lib/overlay'
import { syncNativeStatusBar } from '@/native/lifecycle'
import { isDarkTheme } from '@/lib/theme-sync'
import MobileImagePreviewer from './MobileImagePreviewer.vue'
import MobileUnsupportedPreviewer from './MobileUnsupportedPreviewer.vue'

// 重型渲染依赖（markdown-it / KaTeX / highlight.js / mermaid / pdfjs / xgplayer）按需懒加载
const MobileMarkdownPreviewer = defineAsyncComponent({
  loader: () => import('./MobileMarkdownPreviewer.vue'),
  loadingComponent: PreviewLoading,
  errorComponent: PreviewLoadError,
  delay: 0,
  timeout: 30000,
})
const MobileTextCodePreviewer = defineAsyncComponent({
  loader: () => import('./MobileTextCodePreviewer.vue'),
  loadingComponent: PreviewLoading,
  errorComponent: PreviewLoadError,
  delay: 0,
  timeout: 30000,
})
const MobilePdfPreviewer = defineAsyncComponent({
  loader: () => import('./MobilePdfPreviewer.vue'),
  loadingComponent: PreviewLoading,
  errorComponent: PreviewLoadError,
  delay: 0,
  timeout: 30000,
})
const MobileOfficePreviewer = defineAsyncComponent({
  loader: () => import('./MobileOfficePreviewer.vue'),
  loadingComponent: PreviewLoading,
  errorComponent: PreviewLoadError,
  delay: 0,
  timeout: 30000,
})
const MobileExcelPreviewer = defineAsyncComponent({
  loader: () => import('./MobileExcelPreviewer.vue'),
  loadingComponent: PreviewLoading,
  errorComponent: PreviewLoadError,
  delay: 0,
  timeout: 30000,
})
const MobileVideoPreviewer = defineAsyncComponent({
  loader: () => import('./MobileVideoPreviewer.vue'),
  loadingComponent: PreviewLoading,
  errorComponent: PreviewLoadError,
  delay: 0,
  timeout: 30000,
})
const MobileAudioPreviewer = defineAsyncComponent({
  loader: () => import('./MobileAudioPreviewer.vue'),
  loadingComponent: PreviewLoading,
  errorComponent: PreviewLoadError,
  delay: 0,
  timeout: 30000,
})
const MobileArchivePreviewer = defineAsyncComponent({
  loader: () => import('./MobileArchivePreviewer.vue'),
  loadingComponent: PreviewLoading,
  errorComponent: PreviewLoadError,
  delay: 0,
  timeout: 30000,
})

const props = withDefaults(
  defineProps<{
    open: boolean
    node: DriveNode | null
    siblings?: DriveNode[]
    versionId?: string
    favorite?: boolean
    favoriteBusy?: boolean
    privateMode?: boolean
  }>(),
  {
    siblings: () => [],
    versionId: undefined,
    favorite: false,
  },
)

const emit = defineEmits<{
  close: []
  select: [node: DriveNode]
  share: [node: DriveNode]
  'toggle-favorite': [node: DriveNode]
  detail: [node: DriveNode]
  more: [node: DriveNode]
}>()

useOverlayLock(computed(() => props.open))
const chromeVisible = ref(true)
const downloading = ref(false)
const imagePreviewer = ref<InstanceType<typeof MobileImagePreviewer> | null>(null)

const previewKind = computed(() =>
  props.node ? resolvePreviewKind(props.node.name, props.node.mimeType) : 'unsupported',
)

const imageSiblings = computed(() =>
  props.siblings.filter((n) => n.nodeType === 'FILE' && resolvePreviewKind(n.name, n.mimeType) === 'image'),
)

const currentImageIndex = computed(() => {
  if (!props.node || previewKind.value !== 'image') return -1
  return imageSiblings.value.findIndex((n) => n.id === props.node!.id)
})

const hasPrevImage = computed(() => currentImageIndex.value > 0)
const hasNextImage = computed(
  () => currentImageIndex.value >= 0 && currentImageIndex.value < imageSiblings.value.length - 1,
)

const counterText = computed(() => {
  if (previewKind.value === 'image' && currentImageIndex.value >= 0 && imageSiblings.value.length > 1) {
    return `${currentImageIndex.value + 1} / ${imageSiblings.value.length}`
  }
  return previewKindLabel(previewKind.value)
})

const isDarkBackdrop = computed(() => previewKind.value === 'image' || previewKind.value === 'video')

watch(
  () => [props.open, props.node?.spaceId, props.node?.id] as const,
  ([opened, spaceId, nodeId]) => {
    if (opened && spaceId && nodeId) {
      chromeVisible.value = true
      void mobileDriveApi.recordAccess(spaceId, nodeId).catch(() => undefined)
    }
  },
  { immediate: true },
)

watch(
  () => [props.open, isDarkBackdrop.value, isDarkTheme.value],
  () => {
    void syncNativeStatusBar(props.open && isDarkBackdrop.value ? true : isDarkTheme.value)
  },
  { immediate: true },
)
onBeforeUnmount(() => {
  void syncNativeStatusBar(isDarkTheme.value)
})

function goPrevImage() {
  if (!hasPrevImage.value) return
  const target = imageSiblings.value[currentImageIndex.value - 1]
  if (target) emit('select', target)
}

function goNextImage() {
  if (!hasNextImage.value) return
  const target = imageSiblings.value[currentImageIndex.value + 1]
  if (target) emit('select', target)
}

async function handleDownload() {
  if (!props.node || downloading.value) return
  downloading.value = true
  try {
    showToast('正在准备下载…')
    await downloadNode(props.node, props.versionId)
    showToast('下载已交付保存')
  } catch (err) {
    showToast(normalizeErrorMessage(err, '下载失败'))
  } finally {
    downloading.value = false
  }
}
</script>

<template>
  <Teleport to="body">
    <Transition name="m-fade">
      <div
        v-if="props.open && props.node"
        class="media-preview fixed inset-0 z-50 flex flex-col overflow-hidden"
        :class="[
          isDarkBackdrop ? 'bg-black text-white' : 'bg-background text-foreground',
          { 'media-preview-image': previewKind === 'image', 'media-preview-video': previewKind === 'video' },
        ]"
        role="dialog"
        aria-modal="true"
        :aria-label="props.node.name"
      >
        <!-- 图片工具栏悬浮；视频工具栏参与布局，避免遮挡画面和播放器控件。 -->
        <header
            :inert="!chromeVisible" :aria-hidden="!chromeVisible"
          class="viewer-header z-20 flex items-center gap-2 px-3 safe-top border-b shrink-0"
          :class="[
            !chromeVisible ? 'viewer-chrome-hidden' : '',
            previewKind === 'image'
              ? 'absolute inset-x-0 top-0 bg-black/75 border-white/10 text-white backdrop-blur'
              : isDarkBackdrop
                ? 'bg-black border-white/10 text-white'
                : 'bg-background/95 border-border text-foreground backdrop-blur',
          ]"
        >
          <button type="button" class="viewer-icon-button" aria-label="关闭预览" @click="emit('close')">
            <ArrowLeft :size="24" />
          </button>

          <div class="min-w-0 flex-1">
            <p class="text-sm font-medium truncate">{{ props.node.name }}</p>
            <p class="text-xs opacity-70 truncate">{{ counterText }}</p>
          </div>

          <button
            type="button"
            class="viewer-icon-button"
            aria-label="更多操作"
            @click="emit('more', props.node)"
          >
            <MoreHorizontal :size="24" />
          </button>
        </header>

        <!-- 主预览体 -->
        <MobileImagePreviewer
          v-if="previewKind === 'image'"
          ref="imagePreviewer"
          :node="props.node"
          :version-id="props.versionId"
          :private-mode="privateMode"
          :neighbors="imageSiblings.slice(Math.max(0, currentImageIndex - 1), currentImageIndex + 2).filter(n => n.id !== props.node?.id)"
          :has-prev="hasPrevImage"
          :has-next="hasNextImage"
          :chrome-visible="chromeVisible"
          @toggle-chrome="chromeVisible = !chromeVisible"
          @prev="goPrevImage"
          @next="goNextImage"
        />

        <MobileMarkdownPreviewer
          v-else-if="previewKind === 'markdown'"
          :node="props.node"
          :version-id="props.versionId"
          @toggle-chrome="chromeVisible = !chromeVisible"
          @download="handleDownload"
        />

        <MobileTextCodePreviewer
          v-else-if="previewKind === 'code' || previewKind === 'text'"
          :node="props.node"
          :version-id="props.versionId"
          :is-code="previewKind === 'code'"
          @toggle-chrome="chromeVisible = !chromeVisible"
          @download="handleDownload"
        />

        <MobilePdfPreviewer
          v-else-if="previewKind === 'pdf'"
          :node="props.node"
          :version-id="props.versionId"
          @toggle-chrome="chromeVisible = !chromeVisible"
        />

        <MobileOfficePreviewer
          v-else-if="previewKind === 'word' || previewKind === 'ppt'"
          :node="props.node"
          :version-id="props.versionId"
          :slide-mode="previewKind === 'ppt'"
          @toggle-chrome="chromeVisible = !chromeVisible"
          @download="handleDownload"
        />

        <MobileExcelPreviewer
          v-else-if="previewKind === 'excel'"
          :node="props.node"
          :version-id="props.versionId"
          @toggle-chrome="chromeVisible = !chromeVisible"
          @download="handleDownload"
        />

        <MobileVideoPreviewer
          v-else-if="previewKind === 'video'"
          :private-mode="privateMode"
          :node="props.node"
          :version-id="props.versionId"
          @toggle-chrome="chromeVisible = !chromeVisible"
          @download="handleDownload"
        />

        <MobileAudioPreviewer
          v-else-if="previewKind === 'audio'"
          :private-mode="privateMode"
          :node="props.node"
          :version-id="props.versionId"
          @toggle-chrome="chromeVisible = !chromeVisible"
        />

        <MobileArchivePreviewer
          v-else-if="previewKind === 'archive'"
          :node="props.node"
          :version-id="props.versionId"
          @toggle-chrome="chromeVisible = !chromeVisible"
        />

        <MobileUnsupportedPreviewer
          v-else
          :node="props.node"
          :downloading="downloading"
          @toggle-chrome="chromeVisible = !chromeVisible"
          @download="handleDownload"
        />

        <!-- 底部高频操作栏 -->
        <footer
          :inert="!chromeVisible" :aria-hidden="!chromeVisible"
          class="viewer-footer z-20 border-t px-3 safe-bottom shrink-0"
          :class="[
            !chromeVisible ? 'viewer-chrome-hidden' : '',
            previewKind === 'image'
              ? 'absolute inset-x-0 bottom-0 bg-black/75 border-white/10 text-white backdrop-blur'
              : isDarkBackdrop
                ? 'bg-black border-white/10 text-white'
                : 'bg-card/95 border-border text-foreground backdrop-blur',
          ]"
        >
          <div
            v-if="previewKind === 'image'"
            class="viewer-image-tools flex justify-center gap-4 border-b border-white/10 pb-2 mb-2"
            role="toolbar"
            aria-label="图片调整"
          >
            <button
              type="button"
              class="viewer-icon-button"
              aria-label="左旋 90 度"
              @click="imagePreviewer?.rotateLeft()"
            >
              <RotateCcw :size="22" />
            </button>
            <button
              type="button"
              class="viewer-icon-button"
              aria-label="右旋 90 度"
              @click="imagePreviewer?.rotateRight()"
            >
              <RotateCw :size="22" />
            </button>
            <button
              type="button"
              class="viewer-icon-button"
              aria-label="缩放"
              @click="imagePreviewer?.toggleZoom()"
            >
              <ZoomIn :size="22" />
            </button>
          </div>
          <div class="viewer-actions grid gap-1" :class="privateMode ? 'grid-cols-2' : 'grid-cols-4'" role="toolbar" aria-label="文件操作">
            <button
              type="button"
              class="viewer-action-button"
              :disabled="downloading"
              :aria-label="previewKind === 'image' ? '下载原图' : '下载'"
              :aria-busy="downloading"
              @click="handleDownload"
            >
              <Loader2 v-if="downloading" :size="22" class="animate-spin" />
              <Download v-else :size="22" />
              <span class="text-xs">
                {{ downloading ? '下载中' : previewKind === 'image' ? '原图' : '下载' }}
              </span>
            </button>

            <button v-if="!privateMode" type="button" class="viewer-action-button" @click="emit('share', props.node)">
              <Share2 :size="22" />
              <span class="text-xs">分享</span>
            </button>

            <button v-if="!privateMode" type="button" class="viewer-action-button" :disabled="favoriteBusy" :aria-busy="favoriteBusy" @click="emit('toggle-favorite', props.node)">
              <Loader2 v-if="favoriteBusy" :size="22" class="animate-spin" /><Star v-else :size="22" :class="props.favorite ? 'text-amber-500 fill-amber-500' : ''" />
              <span class="text-xs">{{ props.favorite ? '已收藏' : '收藏' }}</span>
            </button>

            <button type="button" class="viewer-action-button" @click="emit('detail', props.node)">
              <Info :size="22" />
              <span class="text-xs">详情</span>
            </button>
          </div>
        </footer>
      </div>
    </Transition>
  </Teleport>
</template>
