<script setup lang="ts">
import { computed, onBeforeUnmount, onMounted, ref } from 'vue'
import { ChevronDown, Film, HardDrive, Image as ImageIcon, Layers, Trash2 } from '@lucide/vue'
import { formatBytes } from '@repo/drive-core/format'
import { MobileShell } from '@/components/common'
import IosButton from '@/components/ios/IosButton.vue'
import { showConfirmDialog, showToast } from '@/lib/feedback'
import { imagePreviewCache, originalImageCache } from '@/lib/image-preview-cache'
import {
  MEDIA_CACHE_LIMIT_OPTIONS_MB,
  mobileMediaCache,
  type MediaCacheCategory,
  type MediaCacheStats,
} from '@/lib/media-cache'
import { mobileThumbCache } from '@/lib/thumb-cache'

const loading = ref(true)
const clearing = ref(false)
const clearingCategory = ref<MediaCacheCategory | ''>('')
const stats = ref<MediaCacheStats>({
  thumbBytes: 0,
  thumbCount: 0,
  imageBytes: 0,
  imageCount: 0,
  liveBytes: 0,
  liveCount: 0,
  totalBytes: 0,
  totalCount: 0,
  limitBytes: mobileMediaCache.getLimitBytes(),
  limitMb: mobileMediaCache.getLimitMb(),
})
const selectedLimitMb = ref(mobileMediaCache.getLimitMb())

let unsubChange: (() => void) | undefined

async function refreshStats() {
  try {
    const next = await mobileMediaCache.getStats()
    stats.value = next
    selectedLimitMb.value = next.limitMb
  } finally {
    loading.value = false
  }
}

const usagePercent = computed(() => {
  if (stats.value.limitBytes <= 0) return 0
  return Math.min(100, Math.round((stats.value.totalBytes / stats.value.limitBytes) * 100))
})

const thumbPercent = computed(() =>
  stats.value.limitBytes > 0 ? Math.min(100, (stats.value.thumbBytes / stats.value.limitBytes) * 100) : 0,
)
const imagePercent = computed(() =>
  stats.value.limitBytes > 0 ? Math.min(100, (stats.value.imageBytes / stats.value.limitBytes) * 100) : 0,
)
const livePercent = computed(() =>
  stats.value.limitBytes > 0 ? Math.min(100, (stats.value.liveBytes / stats.value.limitBytes) * 100) : 0,
)

function formatLimitLabel(mb: number) {
  return mb >= 1024 ? `${mb / 1024} GB` : `${mb} MB`
}

async function onLimitChange(nextMb: number) {
  selectedLimitMb.value = nextMb
  await mobileMediaCache.setLimitMb(nextMb)
  await refreshStats()
  showToast(`缓存上限已设为 ${formatLimitLabel(nextMb)}`)
}

async function clearSingleCategory(category: MediaCacheCategory, label: string) {
  if (clearing.value || clearingCategory.value) return
  clearingCategory.value = category
  try {
    await mobileMediaCache.clearCategory(category)
    if (category === 'thumb') mobileThumbCache.clear()
    if (category === 'image') {
      imagePreviewCache.clear()
      originalImageCache.clear()
    }
    await refreshStats()
    showToast(`已清理${label}`)
  } finally {
    clearingCategory.value = ''
  }
}

async function handleClearAll() {
  if (clearing.value || stats.value.totalBytes === 0) return
  try {
    await showConfirmDialog({
      title: '清理全部本地缓存',
      message: `将清理 ${formatBytes(stats.value.totalBytes)} 的缩略图、图片与实况视频缓存（不影响云端文件）。`,
      confirmButtonText: '立即清理',
      confirmButtonColor: 'var(--destructive)',
    })
  } catch {
    return
  }
  clearing.value = true
  try {
    await mobileMediaCache.clearAll()
    mobileThumbCache.clear()
    imagePreviewCache.clear()
    originalImageCache.clear()
    await refreshStats()
    showToast('本地缓存已全部清理')
  } finally {
    clearing.value = false
  }
}

const categoryRows = computed(() => [
  {
    key: 'thumb' as const,
    label: '缩略图缓存',
    desc: '文件列表与云端相册缩略图',
    bytes: stats.value.thumbBytes,
    count: stats.value.thumbCount,
    colorClass: 'bg-sky-500',
    iconClass: 'text-sky-500 bg-sky-500/12',
    icon: Layers,
  },
  {
    key: 'image' as const,
    label: '图片缓存',
    desc: '已浏览过的高清预览图与原图',
    bytes: stats.value.imageBytes,
    count: stats.value.imageCount,
    colorClass: 'bg-emerald-500',
    iconClass: 'text-emerald-500 bg-emerald-500/12',
    icon: ImageIcon,
  },
  {
    key: 'live' as const,
    label: '实况视频缓存',
    desc: '已加载的实况照片动态视频',
    bytes: stats.value.liveBytes,
    count: stats.value.liveCount,
    colorClass: 'bg-violet-500',
    iconClass: 'text-violet-500 bg-violet-500/12',
    icon: Film,
  },
])

onMounted(() => {
  void refreshStats()
  unsubChange = mobileMediaCache.onChange(() => {
    void refreshStats()
  })
})

onBeforeUnmount(() => {
  unsubChange?.()
  unsubChange = undefined
})
</script>

<template>
  <MobileShell title="存储与缓存" back-to="/me">
    <div class="flex-1 overflow-y-auto px-4 py-4 pb-16 space-y-4">
      <!-- 顶部总览卡片（Telegram 风格分段占用条） -->
      <section class="rounded-3xl border border-border bg-card p-5 space-y-4 shadow-xs">
        <div class="flex items-center justify-between gap-3">
          <div class="flex items-center gap-3">
            <span class="flex h-11 w-11 items-center justify-center rounded-2xl bg-primary/12 text-primary">
              <HardDrive :size="22" />
            </span>
            <div>
              <p class="text-xs text-muted-foreground">本地媒体缓存占用</p>
              <p class="text-xl font-bold tracking-tight text-foreground tabular-nums">
                {{ loading ? '计算中…' : formatBytes(stats.totalBytes) }}
              </p>
            </div>
          </div>
          <span class="rounded-full bg-muted px-2.5 py-1 text-xs font-medium text-muted-foreground tabular-nums">
            上限 {{ formatLimitLabel(stats.limitMb) }}
          </span>
        </div>

        <!-- 分段彩色进度条 -->
        <div class="space-y-2">
          <div class="flex h-2.5 w-full overflow-hidden rounded-full bg-muted">
            <div
              v-if="thumbPercent > 0"
              class="h-full bg-sky-500 transition-[width] duration-300"
              :style="{ width: `${thumbPercent}%` }"
            />
            <div
              v-if="imagePercent > 0"
              class="h-full bg-emerald-500 transition-[width] duration-300"
              :style="{ width: `${imagePercent}%` }"
            />
            <div
              v-if="livePercent > 0"
              class="h-full bg-violet-500 transition-[width] duration-300"
              :style="{ width: `${livePercent}%` }"
            />
          </div>
          <div class="flex flex-wrap items-center justify-between gap-2 text-[11px] text-muted-foreground">
            <div class="flex items-center gap-3">
              <span class="inline-flex items-center gap-1"><i class="h-2 w-2 rounded-full bg-sky-500" />缩略图</span>
              <span class="inline-flex items-center gap-1"><i class="h-2 w-2 rounded-full bg-emerald-500" />图片</span>
              <span class="inline-flex items-center gap-1"><i class="h-2 w-2 rounded-full bg-violet-500" />实况</span>
            </div>
            <span class="tabular-nums">已用 {{ usagePercent }}% · 共 {{ stats.totalCount }} 项</span>
          </div>
        </div>

        <IosButton
          block
          round
          type="danger"
          plain
          :loading="clearing"
          :disabled="stats.totalBytes === 0"
          @click="handleClearAll"
        >
          <span class="inline-flex items-center gap-1.5">
            <Trash2 :size="15" />
            <span>{{ stats.totalBytes > 0 ? `一键清理全部缓存 (${formatBytes(stats.totalBytes)})` : '暂无可清理缓存' }}</span>
          </span>
        </IosButton>
      </section>

      <!-- 分类明细 -->
      <section class="space-y-2">
        <p class="px-1 text-xs font-medium text-muted-foreground">缓存分类明细</p>
        <div class="m-record-group divide-y divide-border rounded-2xl border border-border bg-card overflow-hidden">
          <div
            v-for="row in categoryRows"
            :key="row.key"
            class="flex items-center justify-between gap-3 px-4 py-3"
          >
            <div class="flex items-center gap-3 min-w-0">
              <span class="flex h-9 w-9 shrink-0 items-center justify-center rounded-xl" :class="row.iconClass">
                <component :is="row.icon" :size="18" />
              </span>
              <div class="min-w-0">
                <p class="text-sm font-medium text-foreground truncate">{{ row.label }}</p>
                <p class="text-xs text-muted-foreground truncate">
                  {{ row.desc }} · {{ row.count }} 项
                </p>
              </div>
            </div>
            <div class="flex items-center gap-2 shrink-0">
              <span class="text-xs font-medium text-foreground tabular-nums">{{ formatBytes(row.bytes) }}</span>
              <button
                type="button"
                class="rounded-full bg-muted px-2.5 py-1 text-[11px] font-medium text-muted-foreground active:bg-accent disabled:opacity-40"
                :disabled="row.bytes === 0 || clearingCategory === row.key || clearing"
                @click="clearSingleCategory(row.key, row.label)"
              >
                {{ clearingCategory === row.key ? '清理中' : '清理' }}
              </button>
            </div>
          </div>
        </div>
      </section>

      <!-- 缓存上限设置（原生 iOS 下拉 + 快捷选项） -->
      <section class="space-y-2">
        <p class="px-1 text-xs font-medium text-muted-foreground">缓存上限设置</p>
        <div class="rounded-2xl border border-border bg-card p-4 space-y-3">
          <div class="flex items-center justify-between gap-3">
            <div>
              <p class="text-sm font-medium text-foreground">最大本地缓存空间</p>
              <p class="text-xs text-muted-foreground mt-0.5">超出上限时自动删除最久未访问的缓存</p>
            </div>
            <div class="relative inline-flex items-center shrink-0">
              <select
                :value="selectedLimitMb"
                aria-label="最大本地缓存空间"
                class="appearance-none rounded-xl border border-border bg-background pl-3 pr-7 py-1.5 text-xs font-medium text-foreground focus:outline-none"
                @change="onLimitChange(Number(($event.target as HTMLSelectElement).value))"
              >
                <option v-for="mb in MEDIA_CACHE_LIMIT_OPTIONS_MB" :key="mb" :value="mb">
                  {{ formatLimitLabel(mb) }}
                </option>
              </select>
              <ChevronDown :size="14" class="pointer-events-none absolute right-2 text-muted-foreground" />
            </div>
          </div>

          <div class="flex flex-wrap gap-1.5 pt-1">
            <button
              v-for="mb in MEDIA_CACHE_LIMIT_OPTIONS_MB"
              :key="mb"
              type="button"
              class="rounded-full px-3 py-1 text-xs font-medium transition-colors"
              :class="
                selectedLimitMb === mb
                  ? 'bg-primary text-primary-foreground'
                  : 'bg-muted text-muted-foreground active:bg-accent'
              "
              @click="onLimitChange(mb)"
            >
              {{ formatLimitLabel(mb) }}
            </button>
          </div>
        </div>
        <p class="px-1 text-[11px] text-muted-foreground leading-relaxed">
          私密空间与隐藏文件绝不写入本地持久化缓存；退出登录时会自动清空全部缓存。
        </p>
      </section>
    </div>
  </MobileShell>
</template>
