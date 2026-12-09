<script setup lang="ts">
import { computed, onMounted, ref } from 'vue'
import { useRoute } from 'vue-router'
import { pageScrollMemory, resetCurrentPageScroll } from '@/lib/page-scroll'
import { triggerBlobDownload } from '@/lib/file-actions'
import { enqueueNativeDownload } from '@/stores/downloads'
import { supportsSaveToPhotos } from '@/native/download'
import { showConfirmDialog, showToast } from '@/lib/feedback'
import { ArrowUpDown, Check, CheckSquare, Download, Image as ImageIcon, Trash2, X } from '@lucide/vue'
import { normalizeErrorMessage } from '@repo/drive-core/errors'
import { mobileDriveApi, type DriveNode } from '@/api/drive'
import { formatMediaTime } from '@/lib/archive-tree'
import { groupTimelineByDate, type TimelineMediaItem } from '@/lib/timeline'
import { DirectoryLoading, EmptyState, ErrorState, InfiniteList, MobileShell } from '@/components/common'
import NodeThumb from '@/components/drive/NodeThumb.vue'
import ManagedMediaPreview from '@/components/preview/ManagedMediaPreview.vue'

type FilterKind = 'ALL' | 'IMAGE' | 'VIDEO'
type SortKind = 'TAKEN' | 'UPLOADED'

const SORT_STORAGE_KEY = 'cloudlane.mobile.photos.sortBy'
const route = useRoute()
const savedView = pageScrollMemory.view('/photos')
const savedFilter = savedView?.filter
const filter = ref<FilterKind>(savedFilter === 'IMAGE' || savedFilter === 'VIDEO' ? savedFilter : 'ALL')
let initialSort: SortKind = 'TAKEN'
try {
  const savedSort = savedView?.sortBy ?? localStorage.getItem(SORT_STORAGE_KEY)
  if (savedSort === 'UPLOADED') initialSort = 'UPLOADED'
} catch { /* storage unavailable */ }
const sortBy = ref<SortKind>(initialSort)
let timelineSeq = 0
let timelineFetchingMore = false
const items = ref<TimelineMediaItem[]>([])
const total = ref(0)
const page = ref(1)
const hasMore = ref(false)
const loading = ref(true)
const loadingMore = ref(false)
const loadMoreError = ref(false)
const errorText = ref('')

// Preview & multi-select
const previewNode = ref<DriveNode | null>(null)
const selectMode = ref(false)
const selectedIds = ref<Set<string>>(new Set())
const busyAction = ref(false)

const dateGroups = computed(() => groupTimelineByDate(items.value))

const allPreviewNodes = computed<DriveNode[]>(() => items.value.map(toDriveNode))
const driveNodeById = computed(() => {
  const map = new Map<string, DriveNode>()
  for (const node of allPreviewNodes.value) map.set(`${node.spaceId}:${node.id}`, node)
  return map
})

function nodeForItem(item: TimelineMediaItem): DriveNode {
  return driveNodeById.value.get(`${item.spaceId}:${item.id}`) ?? toDriveNode(item)
}

function toDriveNode(item: TimelineMediaItem): DriveNode {
  return {
    id: item.id,
    spaceId: item.spaceId,
    parentId: item.parentId,
    name: item.name,
    nodeType: 'FILE',
    currentVersionId: item.currentVersionId ?? null,
    revision: item.revision,
    size: item.size,
    mimeType: item.mimeType,
    hidden: false,
    updatedAt: item.takenAt,
    hasChildren: false,
    livePhoto: item.livePhoto,
  }
}

async function loadTimeline(reset = true, restoring = false) {
  if (!reset && (!hasMore.value || timelineFetchingMore || loading.value)) return
  if (!reset) timelineFetchingMore = true
  const seq = ++timelineSeq
  const kind = filter.value
  const sort = sortBy.value
  const depthKey = `photos:${kind}:${sort}`
  const depth = restoring ? pageScrollMemory.depth(depthKey) : reset && items.value.length ? Math.max(1, page.value) : 1
  if (reset) {
    loading.value = true
    errorText.value = ''
  } else {
    loadingMore.value = true
  }
  try {
    const pages = await Promise.all(Array.from({ length: reset ? depth : 1 }, (_, i) => mobileDriveApi.mediaTimeline({
      mediaType: kind, sortBy: sort, page: reset ? i + 1 : page.value + 1, pageSize: 60,
    })))
    if (seq !== timelineSeq) return
    const res = pages[pages.length - 1]!
    if (reset) {
      items.value = pages.flatMap(p => p.items)
      page.value = depth
    } else {
      items.value = [...items.value, ...res.items]
      page.value += 1
    }
    total.value = res.total
    hasMore.value = res.hasMore
    pageScrollMemory.saveDepth(depthKey, page.value)
  } catch (err) {
    if (seq !== timelineSeq) return
    const status = (err as { httpStatus?: number; code?: number } | null)?.httpStatus
      ?? (err as { code?: number } | null)?.code
    if (reset && (!items.value.length || status === 401 || status === 403)) {
      items.value = []
      page.value = 1
      hasMore.value = false
      errorText.value = normalizeErrorMessage(err, '加载云端相册失败')
    } else {
      if (!reset) loadMoreError.value = true
      showToast(normalizeErrorMessage(err, reset ? '刷新相册失败' : '加载更多照片失败'))
    }
  } finally {
    if (seq === timelineSeq) {
      loading.value = false
      loadingMore.value = false
      timelineFetchingMore = false
    }
  }
}

async function onLoadMorePhotos() {
  if (!hasMore.value || loading.value) {
    loadingMore.value = false
    return
  }
  loadMoreError.value = false
  await loadTimeline(false)
}

function setFilter(next: FilterKind) {
  if (filter.value === next) return
  resetCurrentPageScroll(route.path)
  filter.value = next
  items.value = []
  pageScrollMemory.saveView('/photos', { filter: next, sortBy: sortBy.value })
  exitSelectMode()
  void loadTimeline(true)
}

function toggleSortBy() {
  const next: SortKind = sortBy.value === 'TAKEN' ? 'UPLOADED' : 'TAKEN'
  resetCurrentPageScroll(route.path)
  sortBy.value = next
  items.value = []
  try { localStorage.setItem(SORT_STORAGE_KEY, next) } catch { /* ignore */ }
  pageScrollMemory.saveView('/photos', { filter: filter.value, sortBy: next })
  exitSelectMode()
  void loadTimeline(true)
}

function exitSelectMode() {
  selectMode.value = false
  selectedIds.value = new Set()
}

function toggleSelect(id: string) {
  const next = new Set(selectedIds.value)
  if (next.has(id)) next.delete(id)
  else next.add(id)
  selectedIds.value = next
}

function handleItemClick(item: TimelineMediaItem) {
  if (selectMode.value) {
    toggleSelect(item.id)
    return
  }
  previewNode.value = nodeForItem(item)
}

async function handleBatchSaveToPhotos() {
  if (selectedIds.value.size === 0 || busyAction.value) return
  const chosen = items.value.filter(i => selectedIds.value.has(i.id))
  if (chosen.length === 0) return
  for (const item of chosen) {
    void enqueueNativeDownload(nodeForItem(item), undefined, 'photos').catch((err) => {
      showToast(normalizeErrorMessage(err, `保存 ${item.name} 到相册失败`))
    })
  }
  showToast(`已添加 ${chosen.length} 项到下载队列并保存到相册`)
  exitSelectMode()
}

async function handleBatchDownload() {
  if (selectedIds.value.size === 0 || busyAction.value) return
  const chosen = items.value.filter(i => selectedIds.value.has(i.id))
  const bySpace = new Map<string, string[]>()
  for (const it of chosen) {
    const list = bySpace.get(it.spaceId) ?? []
    list.push(it.id)
    bySpace.set(it.spaceId, list)
  }
  busyAction.value = true
  try {
    for (const [spaceId, ids] of bySpace.entries()) {
      const job = await mobileDriveApi.createZipBatch(spaceId, ids)
      const blob = await mobileDriveApi.downloadZipBatch(job.id)
      await triggerBlobDownload(blob, `cloudlane-photos-${Date.now()}.zip`)
    }
    showToast(`已交付保存 ${chosen.length} 项媒体`)
    exitSelectMode()
  } catch (err) {
    showToast(normalizeErrorMessage(err, '批量下载失败'))
  } finally {
    busyAction.value = false
  }
}

async function handleBatchDelete() {
  if (selectedIds.value.size === 0 || busyAction.value) return
  const chosen = items.value.filter(i => selectedIds.value.has(i.id))
  try {
    await showConfirmDialog({
      title: '移入回收站',
      message: `确定将选中的 ${chosen.length} 项照片/视频移入回收站吗？`,
      confirmButtonText: '确认删除',
      confirmButtonColor: 'var(--destructive)',
    })
  } catch {
    return
  }
  busyAction.value = true
  try {
    const bySpace = new Map<string, string[]>()
    for (const it of chosen) {
      const list = bySpace.get(it.spaceId) ?? []
      list.push(it.id)
      bySpace.set(it.spaceId, list)
    }
    for (const [spaceId, ids] of bySpace.entries()) {
      await mobileDriveApi.executeBatch(spaceId, { action: 'DELETE', nodeIds: ids })
    }
    showToast(`已将 ${chosen.length} 项移入回收站`)
    exitSelectMode()
    await loadTimeline(true)
  } catch (err) {
    showToast(normalizeErrorMessage(err, '批量删除失败'))
  } finally {
    busyAction.value = false
  }
}

onMounted(() => {
  void loadTimeline(true, true)
})
</script>

<template>
  <MobileShell title="相册" fallback-path="/home">
    <template #right>
      <button
        v-if="!selectMode && items.length > 0"
        type="button"
        class="inline-flex items-center gap-1 rounded-full px-2.5 py-1 text-xs font-medium text-foreground active:bg-accent"
        @click="selectMode = true"
      >
        <CheckSquare :size="14" />
        <span>选择</span>
      </button>
      <button
        v-else-if="selectMode"
        type="button"
        class="inline-flex items-center gap-1 rounded-full px-2.5 py-1 text-xs font-medium text-muted-foreground active:bg-accent"
        @click="exitSelectMode"
      >
        <X :size="14" />
        <span>取消</span>
      </button>
    </template>

    <template #subheader>
    <div class="m-page pt-3">
      <p class="m-eyebrow">YOUR MEMORIES</p>
      <h2 class="m-page-heading">云端相册</h2>
    </div>
    <div class="m-photos-filter flex items-center justify-between gap-2 px-4 py-2">
      <div class="flex items-center gap-1.5">
        <button
          v-for="tab in ([
            { id: 'ALL', label: '全部' },
            { id: 'IMAGE', label: '照片' },
            { id: 'VIDEO', label: '视频' },
          ] as const)"
          :key="tab.id"
          :aria-pressed="filter === tab.id"
          type="button"
          class="mobile-option-control rounded-full px-3 text-xs font-medium transition-colors"
          :class="
            filter === tab.id
              ? 'bg-primary text-primary-foreground'
              : 'bg-muted text-muted-foreground active:bg-accent'
          "
          @click="setFilter(tab.id)"
        >
          {{ tab.label }}
        </button>
      </div>
      <div class="flex items-center gap-2">
        <button
          type="button"
          class="mobile-option-control inline-flex items-center gap-1 rounded-full bg-muted px-2.5 text-xs font-medium text-foreground active:bg-accent"
          :aria-label="sortBy === 'TAKEN' ? '当前按拍摄时间排序，点击切换为按上传时间' : '当前按上传时间排序，点击切换为按拍摄时间'"
          @click="toggleSortBy"
        >
          <ArrowUpDown :size="12" />
          <span>{{ sortBy === 'TAKEN' ? '按拍摄' : '按上传' }}</span>
        </button>
        <span class="text-xs text-muted-foreground tabular-nums">共 {{ total }} 项</span>
      </div>
    </div>

    </template>
    <div class="relative flex-1 min-h-0 m-page pt-3 pb-10">
      <DirectoryLoading v-if="loading && !items.length" label="正在加载相册" />
      <ErrorState v-else-if="errorText" :message="errorText" @retry="loadTimeline(true)" />
      <EmptyState
        v-else-if="items.length === 0"
        :icon="ImageIcon"
        title="暂无照片与视频"
        description="上传的照片与视频会按拍摄时间自动归档在这里（私密空间与隐藏项不会出现）"
      />

      <InfiniteList
        v-else
        v-model:loading="loadingMore"
        v-model:error="loadMoreError"
        :finished="!hasMore"
        :finished-text="total > 60 ? `已全部加载（共 ${total} 项）` : ''"
        @load="onLoadMorePhotos"
      >
      <div class="space-y-5">
        <section
          v-for="group in dateGroups"
          :id="`timeline-group-${group.date}`"
          :key="group.date"
          class="space-y-2"
        >
          <div class="flex items-center justify-between px-1.5">
            <h2 class="text-xs font-semibold text-foreground">{{ group.label }}</h2>
            <span class="text-xs text-muted-foreground tabular-nums">{{ group.items.length }} 项</span>
          </div>

          <div class="m-photos-grid grid grid-cols-3 gap-1">
            <button
              v-for="item in group.items"
              :key="item.id"
              type="button"
              class="m-photo-tile relative aspect-square overflow-hidden rounded-lg bg-muted active:opacity-85"
              :aria-label="item.name"
              :aria-pressed="selectMode ? selectedIds.has(item.id) : undefined"
              @click="handleItemClick(item)"
            >
              <NodeThumb :node="nodeForItem(item)" variant="grid" aspect-ratio="1:1" class="!w-full !h-full" />

              <!-- 实况照片标志 -->
              <span
                v-if="item.livePhoto"
                class="pointer-events-none absolute top-1.5 left-1.5 inline-flex items-center gap-1 rounded-full bg-black/60 px-1.5 py-0.5 text-[10px] font-medium leading-none text-white"
                aria-label="实况照片"
              >
                <svg class="h-3 w-3 shrink-0" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" aria-hidden="true">
                  <circle cx="12" cy="12" r="9" stroke-dasharray="2.5 2.5" />
                  <circle cx="12" cy="12" r="5" />
                  <circle cx="12" cy="12" r="1.5" fill="currentColor" stroke="none" />
                </svg>
                <span>实况</span>
              </span>

              <!-- 视频时长；播放标识统一由缩略图居中展示。 -->
              <span
                v-if="item.mediaType === 'VIDEO' && item.durationSeconds"
                class="pointer-events-none absolute bottom-1 right-1 inline-flex items-center gap-0.5 rounded bg-black/65 px-1.5 py-0.5 text-[12px] text-white tabular-nums"
              >
                {{ formatMediaTime(item.durationSeconds) }}
              </span>

              <!-- 多选复选圆点 -->
              <span
                v-if="selectMode"
                class="absolute top-1.5 right-1.5 flex h-5 w-5 items-center justify-center rounded-full border-2 transition-colors"
                :class="
                  selectedIds.has(item.id)
                    ? 'border-primary bg-primary text-primary-foreground'
                    : 'border-white bg-black/35 text-transparent'
                "
              >
                <Check :size="12" />
              </span>
            </button>
          </div>
        </section>
      </div>
      </InfiniteList>

    </div>

    <!-- 多选底部批量操作栏 -->
    <div
      v-if="selectMode"
      class="fixed inset-x-0 bottom-0 z-30 flex items-center justify-between border-t border-border bg-card/95 px-4 py-3 pb-[calc(0.75rem+env(safe-area-inset-bottom))] backdrop-blur"
    >
      <span class="text-xs font-medium text-foreground">已选 {{ selectedIds.size }} 项</span>
      <div class="flex items-center gap-2">
        <button
          v-if="supportsSaveToPhotos()"
          type="button"
          class="inline-flex items-center gap-1 rounded-full bg-primary px-3.5 py-1.5 text-xs font-medium text-primary-foreground disabled:opacity-40"
          :disabled="selectedIds.size === 0 || busyAction"
          @click="handleBatchSaveToPhotos"
        >
          <ImageIcon :size="14" />
          <span>存到相册</span>
        </button>
        <button
          type="button"
          class="inline-flex items-center gap-1 rounded-full bg-primary/10 px-3.5 py-1.5 text-xs font-medium text-primary disabled:opacity-40"
          :disabled="selectedIds.size === 0 || busyAction"
          @click="handleBatchDownload"
        >
          <Download :size="14" />
          <span>打包下载</span>
        </button>
        <button
          type="button"
          class="inline-flex items-center gap-1 rounded-full bg-destructive/10 px-3.5 py-1.5 text-xs font-medium text-destructive disabled:opacity-40"
          :disabled="selectedIds.size === 0 || busyAction"
          @click="handleBatchDelete"
        >
          <Trash2 :size="14" />
          <span>删除</span>
        </button>
      </div>
    </div>

    <!-- 沉浸式全屏媒体预览 -->
    <ManagedMediaPreview
      :open="Boolean(previewNode)"
      :node="previewNode"
      :siblings="allPreviewNodes"
      allow-cross-space-images
      @close="previewNode = null"
      @select="(n: DriveNode) => (previewNode = n)"
    />
  </MobileShell>
</template>
