<script setup lang="ts">
import { computed, nextTick, onBeforeUnmount, onMounted, reactive, ref, watch } from 'vue'
import { FolderOpen, Image as ImageIcon, Loader2, Play, RefreshCw, Sparkles } from '@lucide/vue'
import { Button } from '@repo/ui/button'
import CloudIllustration from '@repo/ui/CloudIllustration.vue'
import { drive, type DriveNode, type TimelineMediaItem } from '@/api/drive'
import { getOrFetchThumbnail } from '@/lib/thumb-cache'

type FilterKind = 'ALL' | 'IMAGE' | 'VIDEO'
type SortKind = 'TAKEN' | 'UPLOADED'

const SORT_STORAGE_KEY = 'cloudlane.web.photos.sortBy'
const emit = defineEmits<{
  preview: [node: DriveNode, siblings: DriveNode[]]
  locate: [spaceId: string, parentId: string]
}>()

const filter = ref<FilterKind>('ALL')
let initialSort: SortKind = 'TAKEN'
try {
  if (localStorage.getItem(SORT_STORAGE_KEY) === 'UPLOADED') initialSort = 'UPLOADED'
} catch { /* ignore */ }
const sortBy = ref<SortKind>(initialSort)
const items = ref<TimelineMediaItem[]>([])
const total = ref(0)
const page = ref(1)
const hasMore = ref(false)
const loading = ref(true)
const loadingMore = ref(false)
const errorText = ref('')
let requestSeq = 0

function localDay(value: Date) {
  return `${value.getFullYear()}-${String(value.getMonth() + 1).padStart(2, '0')}-${String(value.getDate()).padStart(2, '0')}`
}

function formatDateLabel(dateStr: string): string {
  const now = new Date()
  const today = localDay(now)
  const yesterdayDate = new Date(now)
  yesterdayDate.setDate(now.getDate() - 1)
  const yesterday = localDay(yesterdayDate)
  if (dateStr === today) return '今天'
  if (dateStr === yesterday) return '昨天'
  const parts = dateStr.split('-')
  if (parts.length === 3) {
    const [y, m, d] = parts
    return y === String(now.getFullYear()) ? `${Number(m)}月${Number(d)}日` : `${y}年${Number(m)}月${Number(d)}日`
  }
  return dateStr
}

function formatDuration(seconds?: number | null): string {
  if (!seconds || !Number.isFinite(seconds) || seconds <= 0) return ''
  const totalSec = Math.round(seconds)
  const hrs = Math.floor(totalSec / 3600)
  const mins = Math.floor((totalSec % 3600) / 60)
  const secs = totalSec % 60
  if (hrs > 0) return `${hrs}:${String(mins).padStart(2, '0')}:${String(secs).padStart(2, '0')}`
  return `${mins}:${String(secs).padStart(2, '0')}`
}

const dateGroups = computed(() => {
  const map = new Map<string, TimelineMediaItem[]>()
  for (const item of items.value) {
    const date = new Date(item.takenAt)
    const local = (item.captureTimeSource === 'NATIVE' || item.captureTimeSource === 'UPLOAD') && Number.isFinite(date.getTime())
      ? localDay(date)
      : ''
    const key = local || item.dateGroup || (item.takenAt ? item.takenAt.slice(0, 10) : '未知日期')
    const list = map.get(key)
    if (list) list.push(item)
    else map.set(key, [item])
  }
  return Array.from(map.entries())
    .sort(([a], [b]) => {
      if (a === b) return 0
      if (a === '未知日期') return 1
      if (b === '未知日期') return -1
      return b.localeCompare(a)
    })
    .map(([date, list]) => ({
      date,
      label: formatDateLabel(date),
      items: list,
    }))
})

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

const allPreviewNodes = computed<DriveNode[]>(() => items.value.map(toDriveNode))
const nodeByKey = computed(() => {
  const map = new Map<string, DriveNode>()
  for (const node of allPreviewNodes.value) map.set(`${node.spaceId}:${node.id}`, node)
  return map
})

function openPreview(item: TimelineMediaItem) {
  const node = nodeByKey.value.get(`${item.spaceId}:${item.id}`) ?? toDriveNode(item)
  emit('preview', node, allPreviewNodes.value)
}

// Viewport-driven lazy thumbnail loading
const MAX_THUMB_URLS = 240
const thumbUrls = reactive<Record<string, string>>({})
const thumbLru = new Set<string>()
const thumbLoading = new Set<string>()
const visibleKeys = new Set<string>()
const elToItem = new WeakMap<Element, TimelineMediaItem>()
const keyToEl = new Map<string, Element>()
let disposed = false
let thumbScheduled = false

function itemKey(item: TimelineMediaItem) {
  return `${item.id}:${item.currentVersionId || ''}`
}

function setThumbUrl(key: string, url: string) {
  if (thumbUrls[key]) {
    URL.revokeObjectURL(thumbUrls[key]!)
    thumbLru.delete(key)
  }
  thumbUrls[key] = url
  thumbLru.add(key)
  while (thumbLru.size > MAX_THUMB_URLS) {
    const oldest = thumbLru.values().next().value as string | undefined
    if (!oldest) break
    thumbLru.delete(oldest)
    if (thumbUrls[oldest]) {
      URL.revokeObjectURL(thumbUrls[oldest]!)
      delete thumbUrls[oldest]
    }
    visibleKeys.delete(oldest)
    const evictedEl = keyToEl.get(oldest)
    if (evictedEl && thumbObserver) thumbObserver.observe(evictedEl)
  }
}

const pendingQueue: TimelineMediaItem[] = []
let activeWorkers = 0
const MAX_CONCURRENCY = 4

function pumpThumbQueue() {
  if (disposed) return
  while (activeWorkers < MAX_CONCURRENCY && pendingQueue.length > 0) {
    const item = pendingQueue.shift()!
    const key = itemKey(item)
    if (thumbUrls[key] || thumbLoading.has(key)) continue
    thumbLoading.add(key)
    activeWorkers++
    const node = toDriveNode(item)
    getOrFetchThumbnail(`${key}:320`, () => drive.thumbnail(node, 320, node.currentVersionId || undefined))
      .then(blob => {
        if (!disposed && blob && blob.size > 0) {
          setThumbUrl(key, URL.createObjectURL(blob))
        }
      })
      .catch(() => { /* fallback placeholder */ })
      .finally(() => {
        thumbLoading.delete(key)
        activeWorkers--
        pumpThumbQueue()
      })
  }
}

function scheduleThumbLoad() {
  if (thumbScheduled || disposed) return
  thumbScheduled = true
  queueMicrotask(() => {
    thumbScheduled = false
    pumpThumbQueue()
  })
}

const thumbObserver = typeof IntersectionObserver !== 'undefined'
  ? new IntersectionObserver(entries => {
      let added = false
      for (const entry of entries) {
        if (!entry.isIntersecting) continue
        const item = elToItem.get(entry.target)
        if (!item) continue
        const key = itemKey(item)
        if (!visibleKeys.has(key)) {
          visibleKeys.add(key)
          if (!thumbUrls[key] && !thumbLoading.has(key)) {
            pendingQueue.push(item)
            added = true
          }
        }
        thumbObserver?.unobserve(entry.target)
      }
      if (added) scheduleThumbLoad()
    }, { rootMargin: '300px 0px', threshold: 0.01 })
  : null

function registerTileEl(el: unknown, item: TimelineMediaItem) {
  const key = itemKey(item)
  if (!thumbObserver) {
    if (!visibleKeys.has(key) && !thumbUrls[key]) {
      visibleKeys.add(key)
      pendingQueue.push(item)
      scheduleThumbLoad()
    }
    return
  }
  const prev = keyToEl.get(key)
  if (el instanceof HTMLElement) {
    if (prev === el) return
    if (prev) thumbObserver.unobserve(prev)
    keyToEl.set(key, el)
    elToItem.set(el, item)
    if (!visibleKeys.has(key)) thumbObserver.observe(el)
  } else if (prev) {
    thumbObserver.unobserve(prev)
    keyToEl.delete(key)
  }
}

const sentinelRef = ref<HTMLElement | null>(null)
const sentinelObserver = typeof IntersectionObserver !== 'undefined'
  ? new IntersectionObserver(entries => {
      if (entries.some(e => e.isIntersecting) && hasMore.value && !loading.value && !loadingMore.value) {
        void loadTimeline(false)
      }
    }, { rootMargin: '400px 0px' })
  : null

watch(sentinelRef, (el, prev) => {
  if (prev) sentinelObserver?.unobserve(prev)
  if (el) sentinelObserver?.observe(el)
})

async function loadTimeline(reset = true) {
  if (!reset && (!hasMore.value || loadingMore.value || loading.value)) return
  const seq = ++requestSeq
  if (reset) {
    loading.value = true
    errorText.value = ''
  } else {
    loadingMore.value = true
  }
  try {
    const nextPage = reset ? 1 : page.value + 1
    const res = await drive.mediaTimeline({
      mediaType: filter.value,
      sortBy: sortBy.value,
      page: nextPage,
      pageSize: 60,
    })
    if (seq !== requestSeq) return
    if (reset) {
      items.value = res.items
      page.value = 1
    } else {
      const seen = new Set(items.value.map(i => `${i.spaceId}:${i.id}`))
      items.value = [...items.value, ...res.items.filter(i => !seen.has(`${i.spaceId}:${i.id}`))]
      page.value = nextPage
    }
    total.value = res.total
    hasMore.value = res.hasMore
  } catch (err) {
    if (seq !== requestSeq) return
    errorText.value = err instanceof Error ? err.message : '加载云端相册失败'
  } finally {
    if (seq === requestSeq) {
      loading.value = false
      loadingMore.value = false
      if (hasMore.value && sentinelRef.value && sentinelObserver) {
        await nextTick()
        sentinelObserver.unobserve(sentinelRef.value)
        sentinelObserver.observe(sentinelRef.value)
      }
    }
  }
}

function setFilter(next: FilterKind) {
  if (filter.value === next) return
  filter.value = next
  items.value = []
  void loadTimeline(true)
}

function setSortBy(next: SortKind) {
  if (sortBy.value === next) return
  sortBy.value = next
  items.value = []
  try { localStorage.setItem(SORT_STORAGE_KEY, next) } catch { /* ignore */ }
  void loadTimeline(true)
}

onMounted(() => {
  void loadTimeline(true)
})

onBeforeUnmount(() => {
  disposed = true
  thumbObserver?.disconnect()
  sentinelObserver?.disconnect()
  pendingQueue.length = 0
  keyToEl.clear()
  visibleKeys.clear()
  for (const key of Object.keys(thumbUrls)) {
    URL.revokeObjectURL(thumbUrls[key]!)
    delete thumbUrls[key]
  }
  thumbLru.clear()
})
</script>

<template>
  <div class="space-y-6">
    <div class="flex flex-wrap items-center justify-between gap-3">
      <div class="flex items-center gap-3">
        <div>
          <h1 class="text-lg font-semibold text-foreground">云端相册</h1>
          <p class="text-xs text-muted-foreground">
            {{ sortBy === 'TAKEN' ? '按原相册与拍摄时间自动聚合所有个人与共享空间中的照片与视频' : '按云端上传时间倒序聚合所有个人与共享空间中的照片与视频' }}
          </p>
        </div>
      </div>
      <div class="flex flex-wrap items-center gap-2">
        <div class="inline-flex rounded-lg border border-border bg-muted/40 p-0.5" role="tablist" aria-label="排序方式">
          <Button
            v-for="opt in ([
              { id: 'TAKEN', label: '按拍摄时间' },
              { id: 'UPLOADED', label: '按上传时间' },
            ] as const)"
            :key="opt.id"
            type="button"
            size="sm"
            :variant="sortBy === opt.id ? 'default' : 'ghost'"
            class="h-7 px-2.5 text-xs"
            role="tab"
            :aria-selected="sortBy === opt.id"
            @click="setSortBy(opt.id)"
          >
            {{ opt.label }}
          </Button>
        </div>
        <div class="inline-flex rounded-lg border border-border bg-muted/40 p-0.5" role="tablist" aria-label="媒体类型筛选">
          <Button
            v-for="tab in ([
              { id: 'ALL', label: '全部' },
              { id: 'IMAGE', label: '照片' },
              { id: 'VIDEO', label: '视频' },
            ] as const)"
            :key="tab.id"
            type="button"
            size="sm"
            :variant="filter === tab.id ? 'default' : 'ghost'"
            class="h-7 px-3 text-xs"
            role="tab"
            :aria-selected="filter === tab.id"
            @click="setFilter(tab.id)"
          >
            {{ tab.label }}
          </Button>
        </div>
        <span v-if="!loading" class="text-xs text-muted-foreground tabular-nums">共 {{ total }} 项</span>
        <Button variant="outline" size="sm" :disabled="loading" @click="loadTimeline(true)">
          <RefreshCw :size="14" :class="{ 'animate-spin': loading }" /> 刷新
        </Button>
      </div>
    </div>

    <div v-if="errorText" class="rounded-xl border border-destructive/30 bg-destructive/5 px-4 py-3 text-sm text-destructive flex items-center justify-between gap-3">
      <span>{{ errorText }}</span>
      <Button variant="outline" size="sm" @click="loadTimeline(true)">重试</Button>
    </div>

    <div v-if="loading && !items.length" class="grid grid-cols-3 sm:grid-cols-4 md:grid-cols-5 lg:grid-cols-6 xl:grid-cols-7 gap-2">
      <div v-for="n in 18" :key="n" class="aspect-square rounded-lg bg-muted/60 animate-pulse" />
    </div>

    <div v-else-if="!items.length" class="flex flex-col items-center justify-center gap-2 rounded-xl border border-dashed border-border py-20 text-center">
      <ImageIcon :size="36" class="text-muted-foreground/60" />
      <p class="text-sm font-medium text-foreground">暂无云端照片或视频</p>
      <p class="text-xs text-muted-foreground">上传图片或视频后会自动出现在时间线中</p>
    </div>

    <div v-else class="space-y-6">
      <section v-for="group in dateGroups" :key="group.date" class="space-y-2.5">
        <header class="flex items-center justify-between">
          <h2 class="text-sm font-semibold text-foreground">{{ group.label }}</h2>
          <span class="text-xs text-muted-foreground tabular-nums">{{ group.items.length }} 项</span>
        </header>
        <div class="grid grid-cols-3 sm:grid-cols-4 md:grid-cols-5 lg:grid-cols-6 xl:grid-cols-7 gap-2">
          <button
            v-for="item in group.items"
            :key="`${item.spaceId}:${item.id}`"
            :ref="el => registerTileEl(el, item)"
            type="button"
            class="group relative aspect-square overflow-hidden rounded-lg border border-border/60 bg-muted/40 text-left transition hover:ring-2 hover:ring-primary/60 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-primary"
            :title="`${item.name} · ${item.spaceName}`"
            @click="openPreview(item)"
          >
            <img
              v-if="thumbUrls[itemKey(item)]"
              :src="thumbUrls[itemKey(item)]"
              :alt="item.name"
              decoding="async"
              class="h-full w-full object-cover transition duration-300 group-hover:scale-[1.03]"
            />
            <CloudIllustration
              v-else
              :name="item.name"
              :mime-type="item.mimeType"
              :live-photo="item.livePhoto"
              variant="card"
              class="h-full w-full"
            />

            <span
              v-if="item.livePhoto && thumbUrls[itemKey(item)]"
              class="absolute left-1.5 top-1.5 inline-flex items-center gap-0.5 rounded bg-black/60 px-1.5 py-0.5 text-[10px] font-medium text-white backdrop-blur-sm"
            >
              <Sparkles :size="10" /> 实况
            </span>

            <span
              v-if="item.mediaType === 'VIDEO' && !item.livePhoto"
              class="absolute bottom-1.5 right-1.5 inline-flex items-center gap-1 rounded bg-black/65 px-1.5 py-0.5 text-[10px] font-medium text-white tabular-nums backdrop-blur-sm"
            >
              <Play :size="9" class="fill-current" />
              {{ formatDuration(item.durationSeconds) || '视频' }}
            </span>

            <span
              role="button"
              tabindex="-1"
              title="定位到所在目录"
              aria-label="定位到所在目录"
              class="absolute right-1.5 top-1.5 inline-flex size-6 items-center justify-center rounded-md bg-black/60 text-white opacity-0 transition group-hover:opacity-100 hover:bg-black/80"
              @click.stop="emit('locate', item.spaceId, item.parentId)"
            >
              <FolderOpen :size="13" />
            </span>
          </button>
        </div>
      </section>

      <div ref="sentinelRef" class="flex items-center justify-center py-4">
        <div v-if="loadingMore" class="inline-flex items-center gap-2 text-xs text-muted-foreground">
          <Loader2 :size="14" class="animate-spin" /> 正在加载更多…
        </div>
        <Button v-else-if="hasMore" variant="outline" size="sm" @click="loadTimeline(false)">
          加载更多
        </Button>
        <span v-else class="text-xs text-muted-foreground">已加载全部 {{ total }} 项媒体</span>
      </div>
    </div>
  </div>
</template>
