<script setup lang="ts">
import { computed, onBeforeUnmount, ref, watch } from 'vue'
import { drive, type DriveNode, type Version } from '@/api/drive'
import { downloadNode } from '@/lib/download-node'
import { previewKindLabel, resolvePreviewKind } from '@/lib/preview-registry'
import { getOrFetchPreviewBlob } from '@/lib/thumb-cache'
import PreviewModalShell from './preview/PreviewModalShell.vue'
import { getPreviewComponent } from './preview/registry'

const props = defineProps<{
  node: DriveNode
  version?: Version
  siblings?: DriveNode[]
}>()

const emit = defineEmits<{
  close: []
  select: [node: DriveNode]
}>()

const downloading = ref(false)
const shellError = ref('')

const mime = computed(() => props.version?.mimeType || props.node.mimeType || '')
const size = computed(() => props.version?.size ?? props.node.size)
const kind = computed(() => resolvePreviewKind(props.node.name, mime.value))
const activeComponent = computed(() => getPreviewComponent(kind.value))

const fileSiblings = computed(() => (props.siblings ?? []).filter(n => n.nodeType === 'FILE'))
const currentIndex = computed(() => fileSiblings.value.findIndex(n => n.id === props.node.id))
const canPrev = computed(() => !props.version && currentIndex.value > 0)
const canNext = computed(() => !props.version && currentIndex.value >= 0 && currentIndex.value < fileSiblings.value.length - 1)

function formatSize(bytes: number) {
  if (!bytes) return '0 B'
  const units = ['B', 'KB', 'MB', 'GB']
  const i = Math.min(3, Math.floor(Math.log(bytes) / Math.log(1024)))
  return `${(bytes / 1024 ** i).toFixed(i ? 1 : 0)} ${units[i]}`
}

function goPrev() {
  if (!canPrev.value) return
  const target = fileSiblings.value[currentIndex.value - 1]
  if (target) emit('select', target)
}

function goNext() {
  if (!canNext.value) return
  const target = fileSiblings.value[currentIndex.value + 1]
  if (target) emit('select', target)
}

async function download() {
  downloading.value = true
  shellError.value = ''
  try {
    await downloadNode(props.node, props.version?.id)
  } catch (e) {
    shellError.value = e instanceof Error ? e.message : '下载失败'
  } finally {
    downloading.value = false
  }
}

let preloadTimer: ReturnType<typeof setTimeout> | undefined
function scheduleAdjacentPreload() {
  if (preloadTimer) clearTimeout(preloadTimer)
  if (props.version || currentIndex.value < 0) return
  preloadTimer = setTimeout(() => {
    const candidates = [fileSiblings.value[currentIndex.value + 1], fileSiblings.value[currentIndex.value - 1]]
    for (const sibling of candidates) {
      if (!sibling || sibling.hidden || sibling.size > 16 * 1024 * 1024) continue
      if (resolvePreviewKind(sibling.name, sibling.mimeType || '') !== 'image') continue
      const ver = sibling.currentVersionId || ''
      const cacheKey = `img:${sibling.id}:${ver}`
      void getOrFetchPreviewBlob(cacheKey, () => drive.imagePreview(sibling, ver || undefined)).catch(() => {})
    }
  }, 250)
}

watch(() => [props.node.id, props.version?.id], scheduleAdjacentPreload, { immediate: true })

onBeforeUnmount(() => {
  if (preloadTimer) clearTimeout(preloadTimer)
})
</script>

<template>
  <PreviewModalShell
    :open="true"
    :title="node.name"
    :subtitle="version ? `· 版本 ${version.number}` : ''"
    :kind-label="previewKindLabel(kind)"
    :size-text="formatSize(size)"
    :dark-canvas="kind === 'video'"
    :floating-header="kind === 'video' || kind === 'image'"
    :can-prev="canPrev"
    :can-next="canNext"
    :allow-download="true"
    :downloading="downloading"
    :error="shellError"
    @close="emit('close')"
    @prev="goPrev"
    @next="goNext"
    @download="download"
  >
    <component
      :is="activeComponent"
      :key="`${node.id}-${version?.id ?? 'cur'}`"
      :node="node"
      :version="version"
      :can-prev="canPrev"
      :can-next="canNext"
      @prev="goPrev"
      @next="goNext"
      @download="download"
    />
  </PreviewModalShell>
</template>
