<script setup lang="ts">
import { computed, onMounted, ref, watch } from 'vue'
import {
  ArrowUpDown,
  CheckCircle2,
  Columns2,
  PauseCircle,
  RefreshCw,
  RotateCcw,
  Trash2,
  UploadCloud,
  XCircle,
} from '@lucide/vue'
import { Button } from '@repo/ui/button'
import { DataPagination } from '@repo/ui/pagination'
import { Separator } from '@repo/ui/separator'
import { statusLabel, type UploadQueueItem } from '@/lib/upload-queue'
import { formatTransferEta, formatTransferSpeed } from '@repo/drive-core/format'
import { request } from '@/utils/request'
import UploadConflictDialog, { type PcConflictDecision } from './UploadConflictDialog.vue'

interface ServerUploadSession {
  id: string
  spaceId: string
  name: string
  sizeBytes: number
  chunkSize: number
  chunkCount: number
  receivedCount: number
  status: string
  isStale?: boolean
  uploadMode?: string | null
  clientType?: string | null
  completionError?: string | null
  fileId: string | null
  createdAt: string
  lastActivityAt?: string | null
  expiresAt: string
}

interface ServerUploadPagedResponse {
  summary: Record<string, number>
  total: number
  page: number
  pageSize: number
  items: ServerUploadSession[]
}

const props = defineProps<{
  tasks: UploadQueueItem[]
  uploading: boolean
}>()

const emit = defineEmits<{
  pause: [id: string]
  resume: [id: string]
  cancel: [id: string]
  'pause-all': []
  'retry-all': []
  'clear-finished': []
  'resolve-conflict': [payload: { id: string; decision: PcConflictDecision; applyToAll: boolean }]
}>()

type TaskTab = 'all' | 'active' | 'completed' | 'failed' | 'server'
type ServerStatusFilter = 'ALL' | 'ACTIVE' | 'STALE' | 'COMPLETED' | 'FAILED'
const activeTab = ref<TaskTab>('all')
const serverSessions = ref<ServerUploadSession[]>([])
const serverSummary = ref<Record<string, number>>({ ALL: 0, ACTIVE: 0, STALE: 0, COMPLETED: 0, FAILED: 0 })
const serverTotal = ref(0)
const serverStatusFilter = ref<ServerStatusFilter>('ALL')
const serverLoading = ref(false)
const error = ref('')
const notice = ref('')

// 分页状态（本地客户端分页 + 服务端真分页）
const localPage = ref(1)
const localPageSize = ref(10)
const serverPage = ref(1)
const serverPageSize = ref(10)

const activeCount = computed(() => props.tasks.filter(t => t.status === 'uploading' || t.status === 'queued').length)
const pausedCount = computed(() => props.tasks.filter(t => t.status === 'paused').length)
const completedCount = computed(() => props.tasks.filter(t => t.status === 'completed').length)
const errorCount = computed(() => props.tasks.filter(t => t.status === 'error' || t.status === 'cancelled').length)
const retryableCount = computed(() => props.tasks.filter(t => t.status === 'paused' || t.status === 'error').length)

function isConflictTask(task: UploadQueueItem): boolean {
  return task.status === 'error' && Boolean(task.message && task.message.includes('同名'))
}

const conflictCount = computed(() => props.tasks.filter(isConflictTask).length)
const compareOpen = ref(false)
const compareTarget = ref<UploadQueueItem | null>(null)

function openCompare(task: UploadQueueItem) {
  compareTarget.value = task
  compareOpen.value = true
}

function onCompareDecide(payload: { decision: PcConflictDecision; applyToAll: boolean }) {
  if (!compareTarget.value) return
  emit('resolve-conflict', { id: compareTarget.value.id, ...payload })
}

const filteredLocalTasks = computed(() => {
  switch (activeTab.value) {
    case 'active': return props.tasks.filter(t => t.status === 'uploading' || t.status === 'queued')
    case 'completed': return props.tasks.filter(t => t.status === 'completed')
    case 'failed': return props.tasks.filter(t => t.status === 'error' || t.status === 'paused' || t.status === 'cancelled')
    default: return props.tasks
  }
})

const pagedLocalTasks = computed(() => {
  const start = (localPage.value - 1) * localPageSize.value
  return filteredLocalTasks.value.slice(start, start + localPageSize.value)
})

watch(activeTab, () => {
  localPage.value = 1
})

watch(
  () => filteredLocalTasks.value.length,
  (len) => {
    const maxPage = Math.max(1, Math.ceil(len / localPageSize.value))
    if (localPage.value > maxPage) localPage.value = maxPage
  },
)

const serverStatusLabels: Record<string, string> = {
  UPLOADING: '断点续传中',
  QUEUED: '等待合并',
  PROCESSING: '合并校验中',
  FAILED: '处理失败',
  COMPLETED: '已完成',
  CANCELLED: '已取消',
  EXPIRED: '已过期',
}

function serverStatusBadgeClass(status: string, isStale?: boolean): string {
  if (isStale && status === 'UPLOADING') {
    return 'bg-orange-500/15 text-orange-700 dark:text-orange-300'
  }
  switch (status) {
    case 'COMPLETED':
      return 'bg-emerald-500/15 text-emerald-700 dark:text-emerald-300'
    case 'UPLOADING':
      return 'bg-sky-500/15 text-sky-700 dark:text-sky-300'
    case 'QUEUED':
    case 'PROCESSING':
      return 'bg-amber-500/15 text-amber-700 dark:text-amber-300'
    case 'FAILED':
      return 'bg-destructive/15 text-destructive'
    default:
      return 'bg-muted text-muted-foreground'
  }
}

function serverStatusText(item: ServerUploadSession): string {
  if (item.isStale && item.status === 'UPLOADING') return '已中断'
  return serverStatusLabels[item.status] || item.status
}

function localStatusBadgeClass(status: UploadQueueItem['status']): string {
  switch (status) {
    case 'completed':
      return 'bg-emerald-500/15 text-emerald-700 dark:text-emerald-300'
    case 'uploading':
      return 'bg-sky-500/15 text-sky-700 dark:text-sky-300'
    case 'queued':
      return 'bg-primary/15 text-primary'
    case 'paused':
      return 'bg-amber-500/15 text-amber-700 dark:text-amber-300'
    case 'error':
      return 'bg-destructive/15 text-destructive'
    default:
      return 'bg-muted text-muted-foreground'
  }
}

function localProgressBarClass(status: UploadQueueItem['status']): string {
  switch (status) {
    case 'completed':
      return 'bg-emerald-500'
    case 'paused':
      return 'bg-amber-500'
    case 'error':
      return 'bg-destructive'
    case 'cancelled':
      return 'bg-muted-foreground/40'
    default:
      return 'bg-primary'
  }
}

function formatBytes(bytes: number) {
  if (!bytes) return '0 B'
  const units = ['B', 'KB', 'MB', 'GB', 'TB']
  const index = Math.min(units.length - 1, Math.floor(Math.log(bytes) / Math.log(1024)))
  return `${(bytes / 1024 ** index).toFixed(index ? 1 : 0)} ${units[index]}`
}

function chunkPercent(item: ServerUploadSession): number {
  if (!item.chunkCount) return item.status === 'COMPLETED' ? 100 : 0
  return Math.min(100, Math.round((item.receivedCount / item.chunkCount) * 100))
}

function formatDateTime(raw?: string | null) {
  if (!raw) return '—'
  const date = new Date(raw)
  return Number.isNaN(date.getTime()) ? raw : date.toLocaleString('zh-CN')
}

async function loadServerSessions() {
  serverLoading.value = true
  error.value = ''
  try {
    const res = await request.get<ServerUploadPagedResponse>('/v1/uploads/paged', {
      status: serverStatusFilter.value,
      page: serverPage.value,
      pageSize: serverPageSize.value,
    })
    serverSessions.value = res.items || []
    serverSummary.value = res.summary || { ALL: 0, ACTIVE: 0, STALE: 0, COMPLETED: 0, FAILED: 0 }
    serverTotal.value = Number(res.total ?? serverSessions.value.length)
  } catch (e) {
    error.value = e instanceof Error ? e.message : '加载服务端上传记录失败'
  } finally {
    serverLoading.value = false
  }
}

function switchServerStatus(next: ServerStatusFilter) {
  serverStatusFilter.value = next
  serverPage.value = 1
  void loadServerSessions()
}

async function cancelServerSession(id: string) {
  error.value = ''
  notice.value = ''
  try {
    await request.delete(`/v1/uploads/${id}`)
    notice.value = '已取消该上传会话并清理临时分片'
    await loadServerSessions()
  } catch (e) {
    error.value = e instanceof Error ? e.message : '取消会话失败'
  }
}

onMounted(() => { void loadServerSessions() })
</script>

<template>
  <div class="flex h-full min-h-0 flex-1 flex-col gap-4 overflow-y-auto pr-0.5">
    <header class="flex flex-wrap items-center justify-between gap-3">
      <div>
        <h1 class="text-xl font-semibold">传输与任务中心</h1>
        <p class="mt-0.5 text-xs text-muted-foreground">统一管理当前上传队列、实时速率与服务端持久化上传会话。</p>
      </div>
      <div class="flex flex-wrap items-center gap-2">
        <Button v-if="uploading" variant="outline" size="sm" @click="emit('pause-all')">
          <PauseCircle :size="15" /> 全部暂停
        </Button>
        <Button v-if="retryableCount > 0" variant="outline" size="sm" @click="emit('retry-all')">
          <RotateCcw :size="15" /> 一键全部重试
        </Button>
        <Button v-if="completedCount > 0" variant="outline" size="sm" @click="emit('clear-finished')">
          <Trash2 :size="15" /> 清理已完成
        </Button>
        <Button variant="outline" size="sm" :disabled="serverLoading" @click="loadServerSessions">
          <RefreshCw :size="15" :class="{ 'animate-spin': serverLoading }" /> 刷新记录
        </Button>
      </div>
    </header>

    <p v-if="error" class="drive-error" role="alert">{{ error }}</p>
    <p v-if="notice" class="drive-notice" role="status">{{ notice }}</p>

    <!-- 汇总状态卡片（点击可快速筛选） -->
    <div class="grid grid-cols-2 gap-3 lg:grid-cols-4">
      <button
        type="button"
        class="rounded-xl border border-border bg-card p-4 text-left transition-colors hover:border-primary/40 hover:bg-accent/30"
        :class="activeTab === 'active' ? 'border-primary/50 ring-1 ring-primary/25' : ''"
        @click="activeTab = 'active'"
      >
        <div class="flex items-center justify-between text-xs text-muted-foreground">
          <span>传输中</span>
          <UploadCloud :size="16" class="text-sky-500" />
        </div>
        <p class="mt-2 text-2xl font-semibold tabular-nums">{{ activeCount }}</p>
      </button>

      <button
        type="button"
        class="rounded-xl border border-border bg-card p-4 text-left transition-colors hover:border-primary/40 hover:bg-accent/30"
        :class="activeTab === 'failed' && pausedCount > 0 ? 'border-primary/50 ring-1 ring-primary/25' : ''"
        @click="activeTab = 'failed'"
      >
        <div class="flex items-center justify-between text-xs text-muted-foreground">
          <span>已暂停</span>
          <PauseCircle :size="16" class="text-amber-500" />
        </div>
        <p class="mt-2 text-2xl font-semibold tabular-nums">{{ pausedCount }}</p>
      </button>

      <button
        type="button"
        class="rounded-xl border border-border bg-card p-4 text-left transition-colors hover:border-primary/40 hover:bg-accent/30"
        :class="activeTab === 'completed' ? 'border-primary/50 ring-1 ring-primary/25' : ''"
        @click="activeTab = 'completed'"
      >
        <div class="flex items-center justify-between text-xs text-muted-foreground">
          <span>已完成</span>
          <CheckCircle2 :size="16" class="text-emerald-500" />
        </div>
        <p class="mt-2 text-2xl font-semibold tabular-nums">{{ completedCount }}</p>
      </button>

      <button
        type="button"
        class="rounded-xl border border-border bg-card p-4 text-left transition-colors hover:border-primary/40 hover:bg-accent/30"
        :class="activeTab === 'failed' && errorCount > 0 ? 'border-primary/50 ring-1 ring-primary/25' : ''"
        @click="activeTab = 'failed'"
      >
        <div class="flex items-center justify-between text-xs text-muted-foreground">
          <span>失败 / 取消</span>
          <XCircle :size="16" class="text-destructive" />
        </div>
        <p class="mt-2 text-2xl font-semibold tabular-nums">{{ errorCount }}</p>
      </button>
    </div>

    <!-- 分类切换栏 -->
    <div class="flex flex-wrap items-center gap-2" role="tablist" aria-label="任务筛选">
      <Button size="sm" :variant="activeTab === 'all' ? 'default' : 'outline'" @click="activeTab = 'all'">
        全部队列 ({{ tasks.length }})
      </Button>
      <Button size="sm" :variant="activeTab === 'active' ? 'default' : 'outline'" @click="activeTab = 'active'">
        进行中 ({{ activeCount }})
      </Button>
      <Button size="sm" :variant="activeTab === 'completed' ? 'default' : 'outline'" @click="activeTab = 'completed'">
        已完成 ({{ completedCount }})
      </Button>
      <Button size="sm" :variant="activeTab === 'failed' ? 'default' : 'outline'" @click="activeTab = 'failed'">
        暂停与异常 ({{ pausedCount + errorCount }})
      </Button>
      <Button
        size="sm"
        :variant="activeTab === 'server' ? 'default' : 'outline'"
        @click="activeTab = 'server'; loadServerSessions()"
      >
        <ArrowUpDown :size="14" /> 服务端会话记录 ({{ serverSummary.ALL ?? serverTotal }})
        <span
          v-if="(serverSummary.STALE || 0) > 0"
          class="ml-1 rounded-full bg-orange-500/20 px-1.5 py-0.2 text-[11px] font-medium text-orange-700 dark:text-orange-300"
        >
          {{ serverSummary.STALE }} 中断
        </span>
      </Button>
    </div>

    <!-- 本地实时传输队列 -->
    <section v-if="activeTab !== 'server'" class="flex flex-col overflow-hidden rounded-xl border border-border bg-card">
      <div v-if="!filteredLocalTasks.length" class="flex flex-col items-center justify-center gap-2 px-6 py-14 text-center">
        <UploadCloud :size="28" class="text-muted-foreground/60" />
        <p class="text-sm font-medium text-foreground">当前分类下暂无本地传输任务</p>
        <p class="text-xs text-muted-foreground">在文件工作台上传文件后，可在此集中查看速率、进度与断点续传控制。</p>
      </div>

      <template v-else>
        <div class="divide-y divide-border">
          <div v-for="task in pagedLocalTasks" :key="task.id" class="flex flex-col gap-2.5 px-4 py-3.5 transition-colors hover:bg-muted/20">
            <div class="flex flex-wrap items-start justify-between gap-3">
              <div class="min-w-0 flex-1 space-y-1">
                <div class="flex items-center gap-2">
                  <strong class="truncate text-sm font-medium" :title="task.name">{{ task.name }}</strong>
                  <span
                    class="inline-flex shrink-0 items-center rounded-full px-2 py-0.5 text-[11px] font-medium"
                    :class="localStatusBadgeClass(task.status)"
                  >
                    {{ statusLabel(task.status) }}
                  </span>
                </div>
                <div class="flex flex-wrap items-center gap-x-2 gap-y-0.5 text-xs text-muted-foreground tabular-nums">
                  <span>{{ formatBytes(task.file.size) }}</span>
                  <span>·</span>
                  <span>{{ task.percent }}%</span>
                  <template v-if="task.status === 'uploading' && formatTransferSpeed(task.speedBps)">
                    <span>·</span>
                    <span class="font-medium text-foreground/85">{{ formatTransferSpeed(task.speedBps) }}</span>
                    <template v-if="formatTransferEta(task.etaSeconds)">
                      <span>·</span>
                      <span>剩余 {{ formatTransferEta(task.etaSeconds) }}</span>
                    </template>
                  </template>
                  <template v-if="task.message">
                    <span>·</span>
                    <span :class="task.status === 'error' ? 'text-destructive' : 'text-amber-600 dark:text-amber-400'">
                      {{ task.message }}
                    </span>
                  </template>
                </div>
              </div>

              <div class="flex shrink-0 flex-wrap items-center gap-1.5">
                <Button v-if="isConflictTask(task)" variant="secondary" size="sm" class="h-7 px-2.5 text-xs" @click="openCompare(task)">
                  <Columns2 :size="13" /> 比对
                </Button>
                <Button
                  v-if="task.status === 'uploading' || task.status === 'queued'"
                  variant="outline"
                  size="sm"
                  class="h-7 px-2.5 text-xs"
                  @click="emit('pause', task.id)"
                >
                  暂停
                </Button>
                <Button
                  v-if="task.status === 'paused' || task.status === 'error'"
                  variant="outline"
                  size="sm"
                  class="h-7 px-2.5 text-xs"
                  @click="emit('resume', task.id)"
                >
                  {{ task.status === 'error' ? '重试' : '继续' }}
                </Button>
                <Button
                  v-if="task.status !== 'completed' && task.status !== 'cancelled'"
                  variant="outline"
                  size="sm"
                  class="h-7 px-2.5 text-xs text-destructive"
                  @click="emit('cancel', task.id)"
                >
                  取消
                </Button>
              </div>
            </div>

            <div
              role="progressbar"
              :aria-valuenow="task.percent"
              aria-valuemin="0"
              aria-valuemax="100"
              class="h-1.5 w-full overflow-hidden rounded-full bg-muted"
            >
              <div
                class="h-full rounded-full transition-[width] duration-200"
                :class="localProgressBarClass(task.status)"
                :style="{ width: `${Math.min(100, Math.max(0, task.percent))}%` }"
              />
            </div>
          </div>
        </div>

        <DataPagination
          :page="localPage"
          :page-size="localPageSize"
          :total="filteredLocalTasks.length"
          @update:page="p => { localPage = p }"
          @update:page-size="s => { localPageSize = s; localPage = 1 }"
        />
      </template>
    </section>

    <!-- 服务端持久化的上传会话历史 -->
    <section v-else class="flex flex-col overflow-hidden rounded-xl border border-border bg-card">
      <header class="flex flex-wrap items-center justify-between gap-2 px-4 py-3">
        <div class="flex flex-wrap items-center gap-1.5">
          <Button
            size="sm"
            class="h-7 px-2.5 text-xs"
            :variant="serverStatusFilter === 'ALL' ? 'default' : 'outline'"
            @click="switchServerStatus('ALL')"
          >
            全部 ({{ serverSummary.ALL || 0 }})
          </Button>
          <Button
            size="sm"
            class="h-7 px-2.5 text-xs"
            :variant="serverStatusFilter === 'ACTIVE' ? 'default' : 'outline'"
            @click="switchServerStatus('ACTIVE')"
          >
            进行中 ({{ serverSummary.ACTIVE || 0 }})
          </Button>
          <Button
            size="sm"
            class="h-7 px-2.5 text-xs"
            :variant="serverStatusFilter === 'STALE' ? 'default' : 'outline'"
            @click="switchServerStatus('STALE')"
          >
            已中断 ({{ serverSummary.STALE || 0 }})
          </Button>
          <Button
            size="sm"
            class="h-7 px-2.5 text-xs"
            :variant="serverStatusFilter === 'COMPLETED' ? 'default' : 'outline'"
            @click="switchServerStatus('COMPLETED')"
          >
            已完成 ({{ serverSummary.COMPLETED || 0 }})
          </Button>
          <Button
            size="sm"
            class="h-7 px-2.5 text-xs"
            :variant="serverStatusFilter === 'FAILED' ? 'default' : 'outline'"
            @click="switchServerStatus('FAILED')"
          >
            失败 / 取消 / 过期 ({{ serverSummary.FAILED || 0 }})
          </Button>
        </div>
        <span class="text-xs text-muted-foreground">超过 15 分钟无活动标记为已中断，超过 2 小时自动过期清理</span>
      </header>
      <Separator />

      <div class="overflow-x-auto">
        <table class="w-full min-w-[860px] text-left text-sm">
          <thead class="bg-muted/50 text-xs text-muted-foreground">
            <tr>
              <th class="min-w-[220px] px-4 py-2.5 font-medium">文件名</th>
              <th class="w-28 min-w-28 whitespace-nowrap px-4 py-2.5 font-medium">大小 / 模式</th>
              <th class="w-36 min-w-36 whitespace-nowrap px-4 py-2.5 font-medium">分片进度</th>
              <th class="w-32 min-w-32 whitespace-nowrap px-4 py-2.5 font-medium">状态</th>
              <th class="w-48 min-w-48 whitespace-nowrap px-4 py-2.5 font-medium">创建 / 最后活跃</th>
              <th class="w-32 min-w-32 whitespace-nowrap px-4 py-2.5 text-right font-medium">操作</th>
            </tr>
          </thead>
          <tbody>
            <tr v-if="serverLoading" class="border-t border-border">
              <td colspan="6" class="px-4 py-10 text-center text-xs text-muted-foreground">加载中…</td>
            </tr>
            <tr v-else-if="!serverSessions.length" class="border-t border-border">
              <td colspan="6" class="px-4 py-10 text-center text-xs text-muted-foreground">当前筛选条件下暂无服务端上传会话记录</td>
            </tr>
            <tr
              v-for="item in serverSessions"
              v-else
              :key="item.id"
              class="border-t border-border transition-colors hover:bg-muted/20"
            >
              <td class="max-w-[320px] px-4 py-3 font-medium">
                <span class="block truncate" :title="item.name">{{ item.name }}</span>
                <span
                  v-if="item.completionError"
                  class="mt-0.5 block truncate text-[11px] font-normal text-muted-foreground"
                  :title="item.completionError"
                >
                  {{ item.completionError }}
                </span>
              </td>
              <td class="whitespace-nowrap px-4 py-3 text-xs text-muted-foreground tabular-nums">
                <div>{{ formatBytes(item.sizeBytes) }}</div>
                <div class="mt-0.5 text-[11px] text-muted-foreground/80">
                  {{ item.uploadMode === 'DIRECT' ? '对象直传' : '中转' }}
                  <template v-if="item.clientType"> · {{ item.clientType }}</template>
                </div>
              </td>
              <td class="whitespace-nowrap px-4 py-3 text-xs text-muted-foreground tabular-nums">
                <template v-if="item.uploadMode === 'DIRECT' && item.status !== 'COMPLETED'">
                  <span>共 {{ item.chunkCount }} 片 (直传)</span>
                </template>
                <div v-else class="flex items-center gap-2">
                  <span>{{ item.receivedCount }} / {{ item.chunkCount }} 片</span>
                  <span class="text-[11px] text-muted-foreground/80">({{ chunkPercent(item) }}%)</span>
                </div>
              </td>
              <td class="whitespace-nowrap px-4 py-3">
                <span
                  class="inline-flex items-center rounded-full px-2 py-0.5 text-xs font-medium"
                  :class="serverStatusBadgeClass(item.status, item.isStale)"
                >
                  {{ serverStatusText(item) }}
                </span>
              </td>
              <td class="whitespace-nowrap px-4 py-3 text-xs text-muted-foreground tabular-nums">
                <div>{{ formatDateTime(item.createdAt) }}</div>
                <div v-if="item.lastActivityAt" class="mt-0.5 text-[11px] text-muted-foreground/75">
                  活跃 {{ formatDateTime(item.lastActivityAt) }}
                </div>
              </td>
              <td class="whitespace-nowrap px-4 py-3 text-right">
                <Button
                  v-if="item.status === 'UPLOADING' || item.status === 'FAILED'"
                  variant="outline"
                  size="sm"
                  class="h-7 px-2.5 text-xs text-destructive"
                  @click="cancelServerSession(item.id)"
                >
                  取消并清理
                </Button>
                <span v-else class="text-xs text-muted-foreground">—</span>
              </td>
            </tr>
          </tbody>
        </table>
      </div>

      <DataPagination
        :page="serverPage"
        :page-size="serverPageSize"
        :total="serverTotal"
        :loading="serverLoading"
        @update:page="p => { serverPage = p; void loadServerSessions() }"
        @update:page-size="s => { serverPageSize = s; serverPage = 1; void loadServerSessions() }"
      />
    </section>

    <UploadConflictDialog
      v-model:open="compareOpen"
      :task="compareTarget"
      :total-conflicts="conflictCount"
      @decide="onCompareDecide"
    />
  </div>
</template>
