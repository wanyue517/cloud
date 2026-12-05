<script setup lang="ts">
import { computed, onBeforeUnmount, onMounted, ref, watch } from 'vue'
import { ChevronLeft, ChevronRight, Download, Maximize2, Minimize2, X } from '@lucide/vue'
import { Button } from '@repo/ui/button'
import { Dialog, DialogContent, DialogDescription, DialogTitle } from '@repo/ui/dialog'
import { drive, type DriveNode, type Version } from '@/api/drive'
import { downloadNode } from '@/lib/download-node'
import { previewKindLabel, resolvePreviewKind } from '@/lib/preview-registry'
import { getOrFetchPreviewBlob } from '@/lib/thumb-cache'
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

const shellRef = ref<HTMLElement | null>(null)
const fullscreen = ref(false)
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

async function toggleFullscreen() {
  const el = shellRef.value
  if (typeof document !== 'undefined' && document.fullscreenElement) {
    try { await document.exitFullscreen() } catch { /* ignore */ }
    fullscreen.value = false
    return
  }
  if (el && typeof el.requestFullscreen === 'function') {
    try {
      await el.requestFullscreen()
      fullscreen.value = true
      return
    } catch { /* fallback to CSS fullscreen */ }
  }
  fullscreen.value = !fullscreen.value
}

function onFullscreenChange() {
  if (typeof document !== 'undefined') {
    fullscreen.value = Boolean(document.fullscreenElement)
  }
}

function onKeydown(event: KeyboardEvent) {
  const tag = (event.target as HTMLElement | null)?.tagName
  if (tag === 'INPUT' || tag === 'TEXTAREA') return
  if (event.key === 'Escape') {
    if (fullscreen.value) {
      event.preventDefault()
      event.stopPropagation()
      void toggleFullscreen()
      return
    }
    emit('close')
  } else if (event.key === 'ArrowLeft' && canPrev.value) {
    goPrev()
  } else if (event.key === 'ArrowRight' && canNext.value) {
    goNext()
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

onMounted(() => {
  document.addEventListener('keydown', onKeydown)
  document.addEventListener('fullscreenchange', onFullscreenChange)
})

onBeforeUnmount(() => {
  if (preloadTimer) clearTimeout(preloadTimer)
  document.removeEventListener('keydown', onKeydown)
  document.removeEventListener('fullscreenchange', onFullscreenChange)
})
</script>

<template>
  <Dialog :open="true" @update:open="value => { if (!value) emit('close') }">
    <DialogContent
      class="preview-dialog !flex !flex-col !gap-0 !p-0 overflow-hidden"
      :class="[
        kind === 'video' ? 'luminous-preview-glass-dark text-white' : 'luminous-preview-glass',
        fullscreen ? '!h-screen !max-h-screen !w-screen !max-w-none !rounded-none' : '!h-[min(88vh,860px)] !w-[min(1200px,96vw)] !max-w-[min(1200px,96vw)]',
      ]"
      :show-close-button="false"
    >
      <div ref="shellRef" class="relative flex h-full min-h-0 flex-1 flex-col bg-transparent">
        <DialogDescription class="sr-only">文件只读预览外框，支持全屏、切换相邻文件与下载原文件。</DialogDescription>
        <header
          class="flex shrink-0 items-center justify-between gap-2 px-4 py-2.5 transition-opacity"
          :class="[
            kind === 'video' || kind === 'image'
              ? 'pointer-events-none absolute inset-x-0 top-0 z-20'
              : 'bg-transparent',
            kind === 'video'
              ? 'bg-gradient-to-b from-black/45 via-black/15 to-transparent text-white'
              : '',
          ]"
        >
          <div class="pointer-events-auto flex min-w-0 flex-1 items-center gap-2.5">
            <DialogTitle class="truncate text-sm font-semibold" :class="kind === 'video' ? 'drop-shadow-xs' : ''">
              {{ node.name }}<small v-if="version" class="ml-1.5 font-normal opacity-75">· 版本 {{ version.number }}</small>
            </DialogTitle>
            <span
              class="hidden shrink-0 rounded-full px-2 py-0.5 text-[11px] sm:inline"
              :class="kind === 'video' ? 'bg-white/14 text-white/85 backdrop-blur-sm' : 'bg-foreground/6 text-muted-foreground'"
            >
              {{ previewKindLabel(kind) }}
            </span>
            <span class="hidden shrink-0 text-xs md:inline" :class="kind === 'video' ? 'text-white/75 drop-shadow-xs' : 'text-muted-foreground'">{{ formatSize(size) }}</span>
          </div>

          <div
            class="pointer-events-auto flex shrink-0 items-center gap-1"
            :class="kind === 'video' ? '[&_button]:text-white/90 [&_button:hover]:bg-white/15 [&_button:hover]:text-white' : ''"
          >
            <template v-if="canPrev || canNext">
              <Button variant="ghost" size="icon-sm" :disabled="!canPrev" title="上一个文件 (←)" aria-label="上一个文件" @click="goPrev">
                <ChevronLeft :size="16" />
              </Button>
              <Button variant="ghost" size="icon-sm" :disabled="!canNext" title="下一个文件 (→)" aria-label="下一个文件" @click="goNext">
                <ChevronRight :size="16" />
              </Button>
            </template>
            <Button variant="ghost" size="icon-sm" :disabled="downloading" :title="downloading ? '下载中…' : '下载原文件'" :aria-label="downloading ? '下载中…' : '下载原文件'" :aria-busy="downloading" @click="download">
              <Download :size="16" />
            </Button>
            <Button variant="ghost" size="icon-sm" :title="fullscreen ? '退出全屏' : '全屏预览'" :aria-label="fullscreen ? '退出全屏' : '全屏预览'" @click="toggleFullscreen">
              <Minimize2 v-if="fullscreen" :size="16" />
              <Maximize2 v-else :size="16" />
            </Button>
            <Button variant="ghost" size="icon-sm" title="关闭预览" aria-label="关闭预览" @click="emit('close')">
              <X :size="17" />
            </Button>
          </div>
        </header>

        <p v-if="shellError" role="alert" class="border-b border-destructive/30 bg-destructive/10 px-4 py-1.5 text-xs text-destructive">
          {{ shellError }}
        </p>

        <div class="flex min-h-0 flex-1 flex-col overflow-hidden">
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
        </div>
      </div>
    </DialogContent>
  </Dialog>
</template>
