<script setup lang="ts">
import { Copy, Download, EyeOff, FolderInput, FolderPlus, MoreVertical, Star, Trash2, Upload } from '@lucide/vue'
import { formatBytes, formatRelativeTime } from '@repo/drive-core/format'
import type { DriveNode } from '@/api/drive'
import type { FileViewMode } from '@/lib/file-actions'
import { EmptyState, ErrorState, InfiniteList, PullRefresh } from '@/components/common'
import DirectoryLoading from '@/components/common/DirectoryLoading.vue'
import NodeThumb from '@/components/drive/NodeThumb.vue'
import ParentFolderIcon from '@/components/drive/ParentFolderIcon.vue'
import IosCheckbox from '@/components/ios/IosCheckbox.vue'

const props = withDefaults(
  defineProps<{
    nodes: DriveNode[]
    viewMode: FileViewMode
    selecting: boolean
    selectedNodeIds: Set<string>
    batchBusy?: boolean
    /** Show "返回上一级" entry when not at root folder */
    canGoParent?: boolean
    /** Force ephemeral memory-only thumbnails (Private Space) */
    ephemeral?: boolean
    /** Show favorite star indicators (normal Files) */
    favoriteNodeIds?: Set<string>
    /** Show hidden eye-off indicator on hidden items in normal Files */
    showHiddenBadge?: boolean
    /** Allow write actions (move, delete, quick create) */
    writable?: boolean
    /** Show batch zip download button in batch bar */
    allowBatchZip?: boolean
    /** Loading / refresh / error states */
    initialLoading?: boolean
    switchingDirectory?: boolean
    directoryLoading?: boolean
    refreshing?: boolean
    loadingMore?: boolean
    loadMoreError?: boolean
    finished?: boolean
    finishedText?: string
    error?: string
    /** Empty state customization */
    emptyTitle?: string
    emptyDescription?: string
    showEmptyQuickActions?: boolean
    /** Scroll container class */
    scrollClass?: string
    /** Whether to mark PullRefresh with data-page-scroll */
    pageScroll?: boolean
  }>(),
  {
    batchBusy: false,
    canGoParent: false,
    ephemeral: false,
    showHiddenBadge: false,
    writable: true,
    allowBatchZip: false,
    initialLoading: false,
    switchingDirectory: false,
    directoryLoading: false,
    refreshing: false,
    loadingMore: false,
    loadMoreError: false,
    finished: true,
    finishedText: '',
    error: '',
    emptyTitle: '当前目录为空',
    emptyDescription: '点击右下角按钮快速新建文件夹或上传文件',
    showEmptyQuickActions: true,
    scrollClass: 'tab-body-scroll',
    pageScroll: true,
  },
)

const emit = defineEmits<{
  'update:refreshing': [value: boolean]
  'update:loadingMore': [value: boolean]
  'update:loadMoreError': [value: boolean]
  refresh: []
  loadMore: []
  retry: []
  goParent: []
  openNode: [node: DriveNode]
  openMenu: [node: DriveNode]
  toggleSelect: [nodeId: string]
  createFolder: []
  uploadFiles: []
  batchMove: []
  batchCopy: []
  batchZip: []
  batchDelete: []
}>()

// Unified long-press handling (450ms) for both list and grid items
let pressTimer: ReturnType<typeof setTimeout> | undefined
let pressOrigin: { x: number; y: number } | undefined
let suppressClickUntil = 0

function clearPress() {
  if (pressTimer) clearTimeout(pressTimer)
  pressTimer = undefined
  pressOrigin = undefined
}

function onPointerDown(e: PointerEvent, node: DriveNode) {
  clearPress()
  suppressClickUntil = 0
  if (props.selecting || !e.isPrimary || e.button !== 0 || (e.target as Element).closest('button')) return
  pressOrigin = { x: e.clientX, y: e.clientY }
  pressTimer = setTimeout(() => {
    suppressClickUntil = Date.now() + 900
    clearPress()
    emit('openMenu', node)
  }, 450)
}

function onPointerMove(e: PointerEvent) {
  if (pressOrigin && Math.hypot(e.clientX - pressOrigin.x, e.clientY - pressOrigin.y) > 8) {
    clearPress()
  }
}

function onContextMenu(node: DriveNode) {
  if (props.selecting) return
  clearPress()
  suppressClickUntil = Date.now() + 900
  emit('openMenu', node)
}

function onItemClick(node: DriveNode) {
  if (Date.now() < suppressClickUntil) return
  if (props.selecting) {
    emit('toggleSelect', node.id)
    return
  }
  emit('openNode', node)
}

function isMediaGridNode(node: DriveNode): boolean {
  if (node.nodeType !== 'FILE') return false
  const mime = (node.mimeType || '').toLowerCase()
  const ext = node.name.includes('.') ? node.name.split('.').pop()?.toLowerCase() || '' : ''
  return (
    mime.startsWith('image/') ||
    mime.startsWith('video/') ||
    /^(png|jpe?g|gif|webp|heic|heif|avif|bmp|mp4|mov|mkv|avi|webm|m4v|flv|wmv|ogv)$/.test(ext)
  )
}

function formatGridDate(iso?: string): string {
  if (!iso) return ''
  const d = new Date(iso)
  if (Number.isNaN(d.getTime())) return ''
  const y = d.getFullYear()
  const m = String(d.getMonth() + 1).padStart(2, '0')
  const day = String(d.getDate()).padStart(2, '0')
  return `${y}-${m}-${day}`
}
</script>

<template>
  <PullRefresh
    :data-page-scroll="pageScroll ? '' : undefined"
    :class="scrollClass"
    :model-value="refreshing"
    @update:model-value="emit('update:refreshing', $event)"
    @refresh="emit('refresh')"
  >
    <DirectoryLoading v-if="initialLoading" />
    <ErrorState v-else-if="error" :message="error" @retry="emit('retry')" />
    <slot v-else-if="$slots.emptyOverride" name="emptyOverride" />
    <div v-else-if="!directoryLoading && nodes.length === 0 && !canGoParent" class="px-6 pt-4 pb-4 text-center">
      <EmptyState
        class="!py-6"
        :title="emptyTitle"
        :description="emptyDescription"
      />
      <div v-if="showEmptyQuickActions && writable" class="mt-2 flex items-center justify-center gap-3">
        <button
          type="button"
          class="inline-flex items-center gap-1.5 rounded-full border border-border bg-card px-4 py-2 text-xs font-medium text-foreground active:bg-accent"
          @click="emit('createFolder')"
        >
          <FolderPlus :size="15" />
          <span>新建文件夹</span>
        </button>
        <button
          type="button"
          class="inline-flex items-center gap-1.5 rounded-full bg-primary px-4 py-2 text-xs font-medium text-primary-foreground active:opacity-90"
          @click="emit('uploadFiles')"
        >
          <Upload :size="15" />
          <span>上传文件</span>
        </button>
      </div>
    </div>

    <InfiniteList
      v-else
      :loading="loadingMore"
      :error="loadMoreError"
      :class="{ 'm-dir-switching': switchingDirectory }"
      :finished="finished"
      :finished-text="finishedText"
      @update:loading="emit('update:loadingMore', $event)"
      @update:error="emit('update:loadMoreError', $event)"
      @load="emit('loadMore')"
    >
      <!-- 列表视图 -->
      <div
        v-if="viewMode === 'list'"
        class="ios-file-list m-record-group divide-y divide-border mx-5 mt-3"
        :class="selecting ? 'mb-24' : 'mb-16'"
      >
        <div
          v-if="canGoParent && !selecting"
          role="button"
          tabindex="0"
          class="file-node-row m-record-row flex items-center gap-3 select-none active:bg-accent/50"
          aria-label="返回上一级"
          @click="emit('goParent')"
          @keydown.enter.self.prevent="emit('goParent')"
          @keydown.space.self.prevent="emit('goParent')"
        >
          <ParentFolderIcon variant="list" />
          <div class="flex-1 min-w-0">
            <p class="text-sm font-medium truncate text-foreground">返回上一级</p>
            <p class="text-xs text-muted-foreground mt-0.5 truncate">回到上一层目录</p>
          </div>
        </div>
        <div
          v-for="node in nodes"
          :key="node.id"
          class="file-node-row m-record-row flex items-center gap-3 select-none active:bg-accent/50"
          role="button"
          tabindex="0"
          :aria-label="node.name"
          draggable="false"
          @click="onItemClick(node)"
          @pointerdown="onPointerDown($event, node)"
          @pointermove="onPointerMove"
          @pointerup="clearPress"
          @pointercancel="clearPress"
          @lostpointercapture="clearPress"
          @contextmenu.prevent="onContextMenu(node)"
          @dragstart.prevent
          @keydown.enter.self.prevent="onItemClick(node)"
          @keydown.space.self.prevent="onItemClick(node)"
          @keydown.shift.f10.self.prevent="onContextMenu(node)"
        >
          <IosCheckbox
            v-if="selecting"
            :model-value="selectedNodeIds.has(node.id)"
            @click.stop
            @update:model-value="emit('toggleSelect', node.id)"
          />

          <NodeThumb :node="node" variant="list" :ephemeral="ephemeral || node.hidden" />

          <div class="flex-1 min-w-0">
            <div class="flex items-center gap-1.5">
              <p class="text-sm font-medium truncate text-foreground">{{ node.name }}</p>
              <Star
                v-if="favoriteNodeIds?.has(node.id)"
                :size="12"
                class="shrink-0 text-amber-500 fill-amber-500"
              />
              <EyeOff
                v-if="showHiddenBadge && node.hidden"
                :size="12"
                class="shrink-0 text-muted-foreground"
              />
            </div>
            <p class="text-xs text-muted-foreground mt-0.5 truncate">
              {{ node.nodeType === 'FOLDER' ? '文件夹' : formatBytes(node.size) }} · {{ formatRelativeTime(node.updatedAt) }}
            </p>
          </div>

          <button
            v-if="!selecting"
            type="button"
            class="m-icon-action m-icon-action-plain text-muted-foreground"
            aria-label="更多操作"
            @click.stop="emit('openMenu', node)"
            @pointerdown.stop
          >
            <MoreVertical :size="20" />
          </button>
        </div>
      </div>

      <!-- 网格缩略图视图 -->
      <div
        v-else
        class="m-file-grid grid grid-cols-3 m-page pt-3"
        :class="nodes.length > 0 ? 'pb-24' : 'pb-2'"
      >
        <div
          v-if="canGoParent && !selecting"
          role="button"
          tabindex="0"
          class="file-grid-card file-folder-card flex flex-col select-none"
          aria-label="返回上一级"
          @click="emit('goParent')"
          @keydown.enter.self.prevent="emit('goParent')"
          @keydown.space.self.prevent="emit('goParent')"
        >
          <div class="relative flex w-full items-end justify-center pb-1" style="aspect-ratio: 4/3">
            <ParentFolderIcon variant="grid" />
          </div>
          <div class="flex items-center gap-1 px-2 pb-2 pt-0 text-center">
            <div class="min-w-0 flex-1">
              <p class="truncate text-xs font-medium leading-snug text-foreground">返回上一级</p>
            </div>
          </div>
        </div>
        <div
          v-for="node in nodes"
          :key="node.id"
          class="file-grid-card flex flex-col overflow-hidden rounded-2xl border select-none"
          :class="node.nodeType === 'FOLDER' ? 'file-folder-card border-transparent bg-transparent' : 'border-border/60 bg-card'"
          role="button"
          tabindex="0"
          :aria-label="node.name"
          draggable="false"
          @click="onItemClick(node)"
          @pointerdown="onPointerDown($event, node)"
          @pointermove="onPointerMove"
          @pointerup="clearPress"
          @pointercancel="clearPress"
          @lostpointercapture="clearPress"
          @contextmenu.prevent="onContextMenu(node)"
          @dragstart.prevent
          @keydown.enter.self.prevent="onItemClick(node)"
          @keydown.space.self.prevent="onItemClick(node)"
          @keydown.shift.f10.self.prevent="onContextMenu(node)"
        >
          <div class="relative">
            <NodeThumb
              :node="node"
              variant="grid"
              :aspect-ratio="node.nodeType === 'FOLDER' ? '4:3' : '1:1'"
              :ephemeral="ephemeral || node.hidden"
            />
            <span
              v-if="isMediaGridNode(node)"
              class="pointer-events-none absolute bottom-1.5 right-1.5 rounded-md bg-black/55 px-1.5 py-0.5 text-[10px] font-medium leading-tight text-white"
            >
              {{ formatBytes(node.size) }}
            </span>
            <div
              v-if="selecting"
              class="absolute top-1.5 left-1.5 flex h-5 w-5 items-center justify-center"
              @click.stop
            >
              <IosCheckbox
                class="file-thumbnail-selection"
                :class="{ 'file-thumbnail-selection-checked': selectedNodeIds.has(node.id) }"
                :model-value="selectedNodeIds.has(node.id)"
                @update:model-value="emit('toggleSelect', node.id)"
              />
            </div>
            <Star
              v-if="favoriteNodeIds?.has(node.id)"
              :size="13"
              class="absolute top-1.5 right-1.5 text-amber-500 fill-amber-500 drop-shadow"
            />
          </div>
          <div
            class="flex items-center gap-1 px-2 pb-2"
            :class="node.nodeType === 'FOLDER' ? 'pt-0 text-center' : 'pt-1.5'"
          >
            <div class="min-w-0 flex-1">
              <p class="truncate text-xs font-medium leading-snug text-foreground" :title="node.name">
                {{ node.name }}
              </p>
              <p v-if="node.nodeType !== 'FOLDER'" class="mt-0.5 truncate text-[10px] leading-tight text-muted-foreground">
                {{ isMediaGridNode(node) ? formatGridDate(node.updatedAt) : `${formatGridDate(node.updatedAt)} · ${formatBytes(node.size)}` }}
              </p>
            </div>
          </div>
        </div>
      </div>

      <!-- 子目录空态 -->
      <div v-if="!directoryLoading && nodes.length === 0 && canGoParent" class="px-6 pt-2 pb-4 text-center">
        <EmptyState
          class="!py-4"
          :title="emptyTitle"
          :description="emptyDescription"
        />
        <div v-if="showEmptyQuickActions && writable" class="mt-2 flex items-center justify-center gap-3">
          <button
            type="button"
            class="inline-flex items-center gap-1.5 rounded-full border border-border bg-card px-4 py-2 text-xs font-medium text-foreground active:bg-accent"
            @click="emit('createFolder')"
          >
            <FolderPlus :size="15" />
            <span>新建文件夹</span>
          </button>
          <button
            type="button"
            class="inline-flex items-center gap-1.5 rounded-full bg-primary px-4 py-2 text-xs font-medium text-primary-foreground active:opacity-90"
            @click="emit('uploadFiles')"
          >
            <Upload :size="15" />
            <span>上传文件</span>
          </button>
        </div>
      </div>
    </InfiniteList>
  </PullRefresh>

  <!-- 统一底部批量操作栏 -->
  <Transition name="m-slide-up">
    <div
      v-if="selecting"
      class="fixed inset-x-0 bottom-0 z-30 border-t border-border bg-card/95 backdrop-blur safe-bottom px-2 py-2"
    >
      <div
        class="grid gap-1"
        :class="writable ? (allowBatchZip ? 'grid-cols-4' : 'grid-cols-3') : (allowBatchZip ? 'grid-cols-2' : 'grid-cols-1')"
      >
        <button
          v-if="writable"
          type="button"
          class="flex flex-col items-center gap-1 rounded-xl py-1.5 text-foreground active:bg-accent disabled:opacity-40"
          :disabled="selectedNodeIds.size === 0 || batchBusy"
          @click="emit('batchMove')"
        >
          <FolderInput :size="18" />
          <span class="text-xs">移动</span>
        </button>

        <button
          type="button"
          class="flex flex-col items-center gap-1 rounded-xl py-1.5 text-foreground active:bg-accent disabled:opacity-40"
          :disabled="selectedNodeIds.size === 0 || batchBusy"
          @click="emit('batchCopy')"
        >
          <Copy :size="18" />
          <span class="text-xs">复制</span>
        </button>

        <button
          v-if="allowBatchZip"
          type="button"
          class="flex flex-col items-center gap-1 rounded-xl py-1.5 text-foreground active:bg-accent disabled:opacity-40"
          :disabled="selectedNodeIds.size === 0 || batchBusy"
          @click="emit('batchZip')"
        >
          <Download :size="18" />
          <span class="text-xs">打包下载</span>
        </button>

        <button
          v-if="writable"
          type="button"
          class="flex flex-col items-center gap-1 rounded-xl py-1.5 text-destructive active:bg-destructive/10 disabled:opacity-40"
          :disabled="selectedNodeIds.size === 0 || batchBusy"
          @click="emit('batchDelete')"
        >
          <Trash2 :size="18" />
          <span class="text-xs">删除</span>
        </button>
      </div>
    </div>
  </Transition>
</template>
