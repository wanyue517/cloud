<script setup lang="ts">
import { onBeforeUnmount, onMounted, ref, watch } from 'vue'
import { ChevronLeft, ChevronRight, Download, Maximize2, Minimize2, X } from '@lucide/vue'
import { Button } from '@repo/ui/button'
import { Dialog, DialogContent, DialogDescription, DialogTitle } from '@repo/ui/dialog'

const props = withDefaults(
  defineProps<{
    open: boolean
    title: string
    subtitle?: string
    kindLabel?: string
    sizeText?: string
    darkCanvas?: boolean
    floatingHeader?: boolean
    canPrev?: boolean
    canNext?: boolean
    allowDownload?: boolean
    downloading?: boolean
    error?: string
  }>(),
  {
    subtitle: '',
    kindLabel: '',
    sizeText: '',
    darkCanvas: false,
    floatingHeader: false,
    canPrev: false,
    canNext: false,
    allowDownload: true,
    downloading: false,
    error: '',
  },
)

const emit = defineEmits<{
  close: []
  prev: []
  next: []
  download: []
}>()

const shellRef = ref<HTMLElement | null>(null)
const fullscreen = ref(false)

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
  if (!props.open) return
  const target = event.target as HTMLElement | null
  const tag = target?.tagName
  if (tag === 'INPUT' || tag === 'TEXTAREA' || target?.isContentEditable) return
  if (event.key === 'Escape') {
    if (fullscreen.value) {
      event.preventDefault()
      event.stopPropagation()
      void toggleFullscreen()
      return
    }
    emit('close')
  } else if (event.key === 'ArrowLeft' && props.canPrev) {
    emit('prev')
  } else if (event.key === 'ArrowRight' && props.canNext) {
    emit('next')
  }
}

watch(
  () => props.open,
  (opened) => {
    if (!opened && fullscreen.value) {
      fullscreen.value = false
      if (typeof document !== 'undefined' && document.fullscreenElement) {
        void document.exitFullscreen().catch(() => {})
      }
    }
  },
)

onMounted(() => {
  document.addEventListener('keydown', onKeydown)
  document.addEventListener('fullscreenchange', onFullscreenChange)
})

onBeforeUnmount(() => {
  document.removeEventListener('keydown', onKeydown)
  document.removeEventListener('fullscreenchange', onFullscreenChange)
})
</script>

<template>
  <Dialog :open="open" @update:open="value => { if (!value) emit('close') }">
    <DialogContent
      class="preview-dialog !flex !flex-col !gap-0 !p-0 overflow-hidden"
      :class="[
        darkCanvas ? 'luminous-preview-glass-dark text-white' : 'luminous-preview-glass',
        fullscreen ? '!h-screen !max-h-screen !w-screen !max-w-none !rounded-none' : '!h-[min(88vh,860px)] !w-[min(1200px,96vw)] !max-w-[min(1200px,96vw)]',
      ]"
      :show-close-button="false"
    >
      <div ref="shellRef" class="relative flex h-full min-h-0 flex-1 flex-col bg-transparent">
        <DialogDescription class="sr-only">文件只读预览外框，支持全屏、切换相邻文件与下载原文件。</DialogDescription>
        <header
          class="flex shrink-0 items-center justify-between gap-2 px-4 py-2.5 transition-opacity"
          :class="[
            floatingHeader
              ? 'pointer-events-none absolute inset-x-0 top-0 z-20'
              : 'border-b border-border/60 bg-transparent',
            darkCanvas
              ? 'bg-gradient-to-b from-black/45 via-black/15 to-transparent text-white border-white/10'
              : '',
          ]"
        >
          <div class="pointer-events-auto flex min-w-0 flex-1 items-center gap-2.5">
            <DialogTitle class="truncate text-sm font-semibold" :class="darkCanvas ? 'drop-shadow-xs' : ''">
              {{ title }}<small v-if="subtitle" class="ml-1.5 font-normal opacity-75">{{ subtitle }}</small>
            </DialogTitle>
            <span
              v-if="kindLabel"
              class="hidden shrink-0 rounded-full px-2 py-0.5 text-[11px] sm:inline"
              :class="darkCanvas ? 'bg-white/14 text-white/85 backdrop-blur-sm' : 'bg-foreground/6 text-muted-foreground'"
            >
              {{ kindLabel }}
            </span>
            <span
              v-if="sizeText"
              class="hidden shrink-0 text-xs tabular-nums md:inline"
              :class="darkCanvas ? 'text-white/75 drop-shadow-xs' : 'text-muted-foreground'"
            >
              {{ sizeText }}
            </span>
          </div>

          <div
            class="pointer-events-auto flex shrink-0 items-center gap-1"
            :class="darkCanvas ? '[&_button]:text-white/90 [&_button:hover]:bg-white/15 [&_button:hover]:text-white' : ''"
          >
            <slot name="header-extra" />
            <template v-if="canPrev || canNext">
              <Button variant="ghost" size="icon-sm" :disabled="!canPrev" title="上一个文件 (←)" aria-label="上一个文件" @click="emit('prev')">
                <ChevronLeft :size="16" />
              </Button>
              <Button variant="ghost" size="icon-sm" :disabled="!canNext" title="下一个文件 (→)" aria-label="下一个文件" @click="emit('next')">
                <ChevronRight :size="16" />
              </Button>
            </template>
            <Button
              v-if="allowDownload"
              variant="ghost"
              size="icon-sm"
              :disabled="downloading"
              :title="downloading ? '下载中…' : '下载原文件'"
              :aria-label="downloading ? '下载中…' : '下载原文件'"
              :aria-busy="downloading"
              @click="emit('download')"
            >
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

        <p v-if="error" role="alert" class="border-b border-destructive/30 bg-destructive/10 px-4 py-1.5 text-xs text-destructive">
          {{ error }}
        </p>

        <div class="flex min-h-0 flex-1 flex-col overflow-hidden">
          <slot />
        </div>
      </div>
    </DialogContent>
  </Dialog>
</template>
