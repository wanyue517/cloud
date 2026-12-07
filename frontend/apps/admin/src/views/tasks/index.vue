<script setup lang="ts">
import { onMounted, ref, watch } from 'vue'
import { useRouter } from 'vue-router'
import { AlertTriangle, Ban, ChevronDown, ChevronUp, Eye, GitCommitHorizontal, Layers, Lock, RefreshCw, RotateCcw, Search, Trash2 } from '@lucide/vue'
import { Button } from '@repo/ui/button'
import { confirm } from '@repo/ui/confirm-dialog'
import { Dialog, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle } from '@repo/ui/dialog'
import { Input } from '@repo/ui/input'
import { toast } from '@repo/ui/toast'
import { request } from '@repo/session/request'
import { DataPagination } from '@repo/ui/pagination'

interface ChildUploadSession {
  id: string
  status: string
  isStale?: boolean
  chunkCount: number
  uploadMode?: string | null
  clientType?: string | null
  traceId?: string | null
  completionError?: string | null
  createdAt: string
  lastActivityAt?: string | null
  expiresAt?: string | null
}

interface AdminTaskItem {
  id: string
  name: string
  isPrivate?: boolean
  sizeBytes: number
  chunkCount: number
  status: string
  isStale?: boolean
  uploadMode?: string | null
  clientType?: string | null
  traceId?: string | null
  completionError?: string | null
  createdAt: string
  lastActivityAt?: string | null
  expiresAt: string
  ownerName: string
  spaceName: string
  sessionCount?: number
  completedCount?: number
  activeCount?: number
  staleCount?: number
  failedCount?: number
  sessions?: ChildUploadSession[]
}

interface AdminTasksPayload {
  summary: Record<string, number>
  total: number
  page: number
  pageSize: number
  items: AdminTaskItem[]
}

interface AsyncJobItem {
  id: string
  consumerGroup: string
  jobType: string
  payload?: string | null
  status: string
  retryCount: number
  maxRetries: number
  lastError?: string | null
  createdAt: string
}

interface AsyncJobsPayload {
  summary: Record<string, number>
  total: number
  page: number
  pageSize: number
  items: AsyncJobItem[]
}

const activeTab = ref<'uploads' | 'jobs'>('uploads')
const statusFilter = ref('ALL')
const jobStatusFilter = ref('ALL')
const aggregate = ref(true)
const keyword = ref('')
const page = ref(1)
const pageSize = ref(20)
const total = ref(0)
const expandedId = ref<string | null>(null)

const router = useRouter()
const summary = ref<Record<string, number>>({ UPLOADING: 0, STALE: 0, QUEUED: 0, PROCESSING: 0, FAILED: 0, COMPLETED: 0, CANCELLED: 0, EXPIRED: 0 })
const items = ref<AdminTaskItem[]>([])
const jobSummary = ref<Record<string, number>>({ PENDING: 0, RUNNING: 0, SUCCEEDED: 0, DEAD_LETTER: 0 })
const jobs = ref<AsyncJobItem[]>([])
const loading = ref(false)
const cleaning = ref(false)
const cleaningStale = ref(false)
const cancellingId = ref('')
const retryingId = ref('')
const batchRetrying = ref(false)
const discardingId = ref('')
const detailJob = ref<AsyncJobItem | null>(null)
const error = ref('')
const notice = ref('')
let searchTimer: ReturnType<typeof setTimeout> | undefined

const statusLabels: Record<string, string> = {
  ALL: '全部',
  UPLOADING: '上传中',
  STALE: '已中断(僵尸)',
  QUEUED: '等待合并',
  PROCESSING: '合并校验中',
  FAILED: '处理失败',
  COMPLETED: '已完成',
  CANCELLED: '已取消',
  EXPIRED: '已过期',
}

const jobStatusLabels: Record<string, string> = {
  ALL: '全部',
  PENDING: '待执行',
  RUNNING: '执行中',
  SUCCEEDED: '已成功',
  DEAD_LETTER: '死信队列',
}

function statusBadgeClass(status: string, isStale?: boolean) {
  if (isStale && status === 'UPLOADING') {
    return 'bg-orange-500/15 text-orange-700 dark:text-orange-300'
  }
  switch (status) {
    case 'COMPLETED':
    case 'SUCCEEDED':
      return 'bg-emerald-500/15 text-emerald-700 dark:text-emerald-300'
    case 'FAILED':
    case 'DEAD_LETTER':
      return 'bg-destructive/15 text-destructive'
    case 'STALE':
      return 'bg-orange-500/15 text-orange-700 dark:text-orange-300'
    case 'UPLOADING':
    case 'QUEUED':
    case 'PROCESSING':
    case 'RUNNING':
      return 'bg-primary/15 text-primary'
    case 'EXPIRED':
    case 'CANCELLED':
      return 'bg-amber-500/15 text-amber-700 dark:text-amber-300'
    default:
      return 'bg-muted text-muted-foreground'
  }
}

function displayStatusLabel(status: string, isStale?: boolean) {
  if (isStale && status === 'UPLOADING') return '已中断(僵尸)'
  return statusLabels[status] || status
}

function openTrace(traceId?: string | null) {
  if (!traceId) return
  void router.push({ path: '/logs', query: { traceId } })
}

function formatBytes(bytes: number) {
  if (!bytes) return '0 B'
  const units = ['B', 'KB', 'MB', 'GB', 'TB']
  const index = Math.min(units.length - 1, Math.floor(Math.log(bytes) / Math.log(1024)))
  return `${(bytes / 1024 ** index).toFixed(index ? 1 : 0)} ${units[index]}`
}

function formatTime(raw?: string | null) {
  if (!raw) return '—'
  const date = new Date(raw)
  return Number.isNaN(date.getTime()) ? raw : date.toLocaleString('zh-CN')
}

async function load() {
  loading.value = true
  error.value = ''
  try {
    if (activeTab.value === 'uploads') {
      const params: Record<string, unknown> = {
        aggregate: aggregate.value,
        page: page.value,
        pageSize: pageSize.value,
      }
      if (statusFilter.value !== 'ALL') params.status = statusFilter.value
      if (keyword.value.trim()) params.keyword = keyword.value.trim()
      const res = await request.get<AdminTasksPayload>('/v1/admin/tasks', params)
      summary.value = res.summary || {}
      items.value = res.items || []
      total.value = Number(res.total ?? items.value.length)
    } else {
      const params: Record<string, unknown> = {
        page: page.value,
        pageSize: pageSize.value,
      }
      if (jobStatusFilter.value !== 'ALL') params.status = jobStatusFilter.value
      if (keyword.value.trim()) params.keyword = keyword.value.trim()
      const res = await request.get<AsyncJobsPayload>('/v1/admin/jobs', params)
      jobSummary.value = res.summary || {}
      jobs.value = res.items || []
      total.value = Number(res.total ?? jobs.value.length)
    }
  } catch (e) {
    error.value = e instanceof Error ? e.message : '加载后台任务失败'
  } finally {
    loading.value = false
  }
}

async function cleanupExpired() {
  const ok = await confirm({
    title: '清理过期分片会话',
    description: '将清理所有已超过有效期或超过 2 小时无活跃的未完成上传会话及临时分片（不会影响已完成/已取消历史记录）。确定执行吗？',
    confirmText: '确认清理',
    variant: 'destructive',
  })
  if (!ok) return
  cleaning.value = true
  error.value = ''
  notice.value = ''
  try {
    const res = await request.post<{ cleaned: number }>('/v1/admin/tasks/cleanup-expired')
    toast.success(`已完成过期分片清理，共回收 ${res.cleaned} 个上传会话`)
    await load()
  } catch (e) {
    const msg = e instanceof Error ? e.message : '清理失败'
    error.value = msg
    toast.error(msg)
  } finally {
    cleaning.value = false
  }
}

async function cleanupStale() {
  const ok = await confirm({
    title: '一键清理僵尸上传任务',
    description: '将清理所有处于“上传中”且超过 15 分钟无任何分片活动的异常中断会话，并释放临时分片/对象存储碎片。确定执行吗？',
    confirmText: '确认清理僵尸任务',
    variant: 'destructive',
  })
  if (!ok) return
  cleaningStale.value = true
  error.value = ''
  notice.value = ''
  try {
    const res = await request.post<{ cleaned: number }>('/v1/admin/tasks/cleanup-stale?staleMinutes=15')
    toast.success(`已清理 ${res.cleaned} 个僵尸上传会话`)
    await load()
  } catch (e) {
    const msg = e instanceof Error ? e.message : '清理僵尸任务失败'
    error.value = msg
    toast.error(msg)
  } finally {
    cleaningStale.value = false
  }
}

async function forceCancelTask(id: string) {
  const ok = await confirm({
    title: '强制终止上传会话',
    description: `将终止上传会话 #${id} 并清理其临时分片/对象存储未完成分段，状态将标记为已取消。确定执行吗？`,
    confirmText: '确认终止',
    variant: 'destructive',
  })
  if (!ok) return
  cancellingId.value = id
  error.value = ''
  notice.value = ''
  try {
    await request.post(`/v1/admin/tasks/${id}/cancel`)
    toast.success(`会话 #${id.slice(-6)} 已强制终止并清理`)
    await load()
  } catch (e) {
    const msg = e instanceof Error ? e.message : '终止任务失败'
    error.value = msg
    toast.error(msg)
  } finally {
    cancellingId.value = ''
  }
}

async function retryJob(id: string) {
  retryingId.value = id
  error.value = ''
  notice.value = ''
  try {
    await request.post(`/v1/admin/jobs/${id}/retry`)
    toast.success(`任务 #${id.slice(-6)} 已重新放回待执行队列`)
    await load()
  } catch (e) {
    toast.error(e instanceof Error ? e.message : '重试失败')
  } finally {
    retryingId.value = ''
  }
}

async function retryAllDeadLetter() {
  const ok = await confirm({
    title: '批量重试所有死信任务',
    description: `将把全部 ${jobSummary.value.DEAD_LETTER || 0} 条死信作业重置为待执行并重新调度。确定继续吗？`,
    confirmText: '确认批量重试',
  })
  if (!ok) return
  batchRetrying.value = true
  try {
    const res = await request.post<{ retried: number }>('/v1/admin/jobs/retry-dead-letter')
    toast.success(`已重新入队 ${res.retried} 条死信作业`)
    await load()
  } catch (e) {
    toast.error(e instanceof Error ? e.message : '批量重试失败')
  } finally {
    batchRetrying.value = false
  }
}

async function discardJob(id: string) {
  const ok = await confirm({
    title: '丢弃死信作业',
    description: `确定永久删除死信作业 #${id} 吗？删除后不可恢复。`,
    confirmText: '确认丢弃',
    variant: 'destructive',
  })
  if (!ok) return
  discardingId.value = id
  try {
    await request.delete(`/v1/admin/jobs/${id}`)
    toast.success(`已丢弃死信作业 #${id.slice(-6)}`)
    if (detailJob.value?.id === id) detailJob.value = null
    await load()
  } catch (e) {
    toast.error(e instanceof Error ? e.message : '丢弃失败')
  } finally {
    discardingId.value = ''
  }
}

function switchTab(next: 'uploads' | 'jobs') {
  activeTab.value = next
  page.value = 1
  expandedId.value = null
  void load()
}

function switchFilter(next: string) {
  if (activeTab.value === 'uploads') statusFilter.value = next
  else jobStatusFilter.value = next
  page.value = 1
  expandedId.value = null
  void load()
}

function toggleAggregate() {
  aggregate.value = !aggregate.value
  page.value = 1
  expandedId.value = null
  void load()
}

watch(keyword, () => {
  if (searchTimer) clearTimeout(searchTimer)
  searchTimer = setTimeout(() => {
    page.value = 1
    void load()
  }, 250)
})

onMounted(() => { void load() })
</script>

<template>
  <div class="space-y-6">
    <div class="flex flex-wrap items-center justify-between gap-3">
      <div>
        <h2 class="text-xl font-semibold">后台任务中心</h2>
        <p class="text-sm text-muted-foreground mt-1">统一管理全站分片上传会话与 Worker 异步作业；同一文件的多次分片上传自动聚合，私密空间任务自动隐藏文件名。</p>
      </div>
      <div class="flex flex-wrap items-center gap-2 shrink-0">
        <Button variant="outline" size="sm" :disabled="loading" @click="load">
          <RefreshCw class="size-4" :class="{ 'animate-spin': loading }" /> 刷新
        </Button>
        <Button v-if="activeTab === 'uploads'" variant="outline" size="sm" :disabled="cleaningStale" @click="cleanupStale">
          <AlertTriangle class="size-4 text-orange-500" /> {{ cleaningStale ? '清理中…' : '清理僵尸任务' }}
        </Button>
        <Button v-if="activeTab === 'uploads'" variant="outline" size="sm" :disabled="cleaning" @click="cleanupExpired">
          <Trash2 class="size-4" /> {{ cleaning ? '正在清理…' : '清理过期分片' }}
        </Button>
        <Button
          v-if="activeTab === 'jobs' && (jobSummary.DEAD_LETTER || 0) > 0"
          variant="outline"
          size="sm"
          :disabled="batchRetrying"
          @click="retryAllDeadLetter"
        >
          <RotateCcw class="size-4" /> {{ batchRetrying ? '提交中…' : `批量重试死信 (${jobSummary.DEAD_LETTER})` }}
        </Button>
      </div>
    </div>

    <div class="flex flex-wrap items-center justify-between gap-2 border-b border-border pb-2">
      <div class="flex items-center gap-2">
        <Button size="sm" :variant="activeTab === 'uploads' ? 'default' : 'ghost'" @click="switchTab('uploads')">
          分片上传会话
        </Button>
        <Button size="sm" :variant="activeTab === 'jobs' ? 'default' : 'ghost'" @click="switchTab('jobs')">
          Worker 异步作业与死信
        </Button>
      </div>
      <div class="relative min-w-[220px] max-w-xs flex-1">
        <Search :size="14" class="pointer-events-none absolute left-3 top-1/2 -translate-y-1/2 text-muted-foreground" />
        <Input
          v-model="keyword"
          class="h-8 pl-8 text-xs"
          :placeholder="activeTab === 'uploads' ? '搜索文件名、用户或空间…' : '搜索消费者组、类型或错误…'"
        />
      </div>
    </div>

    <p v-if="error" role="alert" class="rounded-lg border border-destructive/30 bg-destructive/10 px-4 py-3 text-sm text-destructive">{{ error }}</p>
    <p v-if="notice" role="status" class="rounded-lg border border-emerald-500/30 bg-emerald-500/10 px-4 py-3 text-sm text-emerald-700 dark:text-emerald-300">{{ notice }}</p>

    <template v-if="activeTab === 'uploads'">
      <div class="grid grid-cols-2 sm:grid-cols-4 lg:grid-cols-8 gap-3">
        <button
          v-for="key in ['UPLOADING', 'STALE', 'QUEUED', 'PROCESSING', 'FAILED', 'COMPLETED', 'CANCELLED', 'EXPIRED']"
          :key="key"
          type="button"
          class="rounded-xl border bg-card p-4 text-left transition-colors hover:bg-muted/40"
          :class="statusFilter === key ? 'border-primary ring-1 ring-primary/30' : 'border-border'"
          @click="switchFilter(statusFilter === key ? 'ALL' : key)"
        >
          <p class="text-xs text-muted-foreground whitespace-nowrap">{{ statusLabels[key] }}</p>
          <p class="text-2xl font-semibold mt-1.5 tabular-nums" :class="key === 'STALE' && (summary[key] || 0) > 0 ? 'text-orange-600 dark:text-orange-400' : ''">
            {{ (summary[key] || 0).toLocaleString() }}
          </p>
        </button>
      </div>

      <div class="flex flex-wrap items-center justify-between gap-2">
        <div class="flex flex-wrap items-center gap-1.5">
          <Button
            v-for="key in ['ALL', 'UPLOADING', 'STALE', 'QUEUED', 'PROCESSING', 'FAILED', 'COMPLETED', 'CANCELLED', 'EXPIRED']"
            :key="key"
            size="sm"
            class="h-8 px-2.5 text-xs"
            :variant="statusFilter === key ? 'default' : 'outline'"
            @click="switchFilter(key)"
          >
            {{ statusLabels[key] }}
          </Button>
        </div>
        <Button size="sm" class="h-8 px-3 text-xs" :variant="aggregate ? 'secondary' : 'outline'" @click="toggleAggregate">
          <Layers class="size-3.5" /> {{ aggregate ? '已按文件聚合' : '展开全部会话' }}
        </Button>
      </div>

      <section class="rounded-xl border border-border bg-card overflow-hidden">
        <div class="overflow-x-auto">
          <table class="w-full min-w-[1040px] text-sm text-left">
            <thead class="text-muted-foreground bg-muted/50">
              <tr>
                <th class="px-4 py-3 font-medium whitespace-nowrap w-[260px]">文件</th>
                <th class="px-4 py-3 font-medium whitespace-nowrap w-[160px]">所属用户 / 空间</th>
                <th class="px-4 py-3 font-medium whitespace-nowrap w-[150px]">大小 / 模式</th>
                <th class="px-4 py-3 font-medium whitespace-nowrap w-[150px]">状态</th>
                <th class="px-4 py-3 font-medium whitespace-nowrap w-[190px]">创建 / 最后活跃</th>
                <th class="px-4 py-3 font-medium text-right whitespace-nowrap w-[140px]">追踪 / 操作</th>
              </tr>
            </thead>
            <tbody>
              <tr v-if="!loading && items.length === 0" class="border-t border-border">
                <td colspan="6" class="px-4 py-10 text-center text-muted-foreground">当前筛选条件下暂无任务记录</td>
              </tr>
              <template v-for="task in items" :key="task.id">
                <tr class="border-t border-border hover:bg-muted/20">
                  <td class="px-4 py-3 max-w-[280px]">
                    <div class="flex items-center gap-2 min-w-0">
                      <Lock v-if="task.isPrivate" class="size-3.5 shrink-0 text-amber-500" />
                      <span
                        class="font-medium truncate"
                        :class="task.isPrivate ? 'text-muted-foreground italic' : ''"
                        :title="task.isPrivate ? '私密空间文件已隐藏文件名' : task.name"
                      >
                        {{ task.isPrivate ? '私密文件' : task.name }}
                      </span>
                      <span
                        v-if="(task.sessionCount || 1) > 1"
                        class="shrink-0 rounded-full bg-primary/10 px-2 py-0.5 text-[11px] font-medium text-primary whitespace-nowrap"
                      >
                        {{ task.sessionCount }} 次会话
                      </span>
                    </div>
                    <p v-if="task.completionError" class="mt-0.5 text-xs text-destructive truncate" :title="task.completionError">
                      {{ task.completionError }}
                    </p>
                  </td>
                  <td class="px-4 py-3 whitespace-nowrap">
                    <div class="text-sm text-foreground truncate max-w-[160px]" :title="task.ownerName || '—'">
                      {{ task.ownerName || '—' }}
                    </div>
                    <div class="text-xs text-muted-foreground truncate max-w-[160px]" :title="task.spaceName || '—'">
                      {{ task.spaceName || '—' }}
                    </div>
                  </td>
                  <td class="px-4 py-3 text-muted-foreground whitespace-nowrap tabular-nums">
                    <div>{{ formatBytes(task.sizeBytes) }} · {{ task.chunkCount }} 片</div>
                    <div class="mt-0.5 flex items-center gap-1.5 text-[11px] font-mono text-muted-foreground/80">
                      <span v-if="task.uploadMode">{{ task.uploadMode === 'DIRECT' ? '对象直传' : '服务端中转' }}</span>
                      <span v-if="task.clientType" class="rounded bg-muted px-1.5 py-0.2 text-[10px]">{{ task.clientType }}</span>
                    </div>
                  </td>
                  <td class="px-4 py-3 whitespace-nowrap">
                    <span
                      class="inline-flex items-center px-2 py-0.5 rounded-full text-xs font-medium whitespace-nowrap"
                      :class="statusBadgeClass(task.status, task.isStale)"
                    >
                      {{ displayStatusLabel(task.status, task.isStale) }}
                    </span>
                    <div v-if="(task.sessionCount || 1) > 1" class="mt-1 text-[11px] text-muted-foreground tabular-nums">
                      成功 {{ task.completedCount || 0 }} · 进行 {{ task.activeCount || 0 }}
                      <template v-if="task.staleCount"> · 中断 {{ task.staleCount }}</template>
                      <template v-if="task.failedCount"> · 失败 {{ task.failedCount }}</template>
                    </div>
                  </td>
                  <td class="px-4 py-3 text-xs text-muted-foreground whitespace-nowrap tabular-nums">
                    <div>{{ formatTime(task.createdAt) }}</div>
                    <div v-if="task.lastActivityAt" class="mt-0.5 text-[11px] text-muted-foreground/75">
                      活跃 {{ formatTime(task.lastActivityAt) }}
                    </div>
                  </td>
                  <td class="px-4 py-3 text-right whitespace-nowrap">
                    <div class="inline-flex items-center justify-end gap-1">
                      <Button
                        v-if="task.traceId"
                        size="sm"
                        variant="ghost"
                        class="h-7 px-2 text-xs text-primary"
                        :title="`查看链路 ${task.traceId}`"
                        @click="openTrace(task.traceId)"
                      >
                        <GitCommitHorizontal class="size-3.5" /> 链路
                      </Button>
                      <Button
                        v-if="(task.sessionCount || 1) === 1 && (task.status === 'UPLOADING' || task.status === 'FAILED')"
                        size="sm"
                        variant="outline"
                        class="h-7 px-2 text-xs text-destructive"
                        :disabled="cancellingId === task.id"
                        @click="forceCancelTask(task.id)"
                      >
                        <Ban class="size-3" /> 终止
                      </Button>
                      <Button
                        v-if="(task.sessions?.length || 0) > 1"
                        size="sm"
                        variant="ghost"
                        class="h-7 px-2 text-xs"
                        @click="expandedId = expandedId === task.id ? null : task.id"
                      >
                        <ChevronUp v-if="expandedId === task.id" class="size-3.5" />
                        <ChevronDown v-else class="size-3.5" />
                        {{ expandedId === task.id ? '收起' : '展开' }}
                      </Button>
                      <span v-else-if="!task.traceId && task.status !== 'UPLOADING' && task.status !== 'FAILED'" class="text-xs text-muted-foreground font-mono">
                        #{{ task.id.slice(-6) }}
                      </span>
                    </div>
                  </td>
                </tr>
                <tr v-if="expandedId === task.id && (task.sessions?.length || 0) > 1" class="border-t border-border bg-muted/30">
                  <td colspan="6" class="px-6 py-3">
                    <div class="text-xs font-medium text-muted-foreground mb-2">同文件分片上传会话记录（共 {{ task.sessions?.length }} 次）</div>
                    <div class="space-y-1.5">
                      <div
                        v-for="child in task.sessions"
                        :key="child.id"
                        class="flex flex-wrap items-center justify-between gap-3 rounded-lg border border-border bg-background px-3 py-2 text-xs"
                      >
                        <div class="flex flex-wrap items-center gap-2.5 whitespace-nowrap">
                          <span class="font-mono text-muted-foreground">#{{ child.id }}</span>
                          <span class="px-2 py-0.5 rounded-full font-medium" :class="statusBadgeClass(child.status, child.isStale)">
                            {{ displayStatusLabel(child.status, child.isStale) }}
                          </span>
                          <span class="text-muted-foreground">
                            {{ child.chunkCount }} 片 · {{ child.uploadMode === 'DIRECT' ? '对象直传' : '中转' }}
                            <template v-if="child.clientType"> · {{ child.clientType }}</template>
                          </span>
                        </div>
                        <div class="flex flex-wrap items-center gap-2.5 text-muted-foreground">
                          <span v-if="child.completionError" class="text-destructive max-w-[260px] truncate" :title="child.completionError">
                            {{ child.completionError }}
                          </span>
                          <span class="tabular-nums whitespace-nowrap">
                            {{ formatTime(child.createdAt) }}
                            <template v-if="child.lastActivityAt"> · 活跃 {{ formatTime(child.lastActivityAt) }}</template>
                          </span>
                          <Button
                            v-if="child.traceId"
                            size="sm"
                            variant="ghost"
                            class="h-6 px-1.5 text-[11px] text-primary"
                            @click="openTrace(child.traceId)"
                          >
                            <GitCommitHorizontal class="size-3" /> 链路
                          </Button>
                          <Button
                            v-if="child.status === 'UPLOADING' || child.status === 'FAILED'"
                            size="sm"
                            variant="outline"
                            class="h-6 px-2 text-[11px] text-destructive"
                            :disabled="cancellingId === child.id"
                            @click="forceCancelTask(child.id)"
                          >
                            终止
                          </Button>
                        </div>
                      </div>
                    </div>
                  </td>
                </tr>
              </template>
            </tbody>
          </table>
        </div>
        <DataPagination
          :page="page"
          :page-size="pageSize"
          :total="total"
          :loading="loading"
          @update:page="p => { page = p; void load() }"
          @update:page-size="s => { pageSize = s; page = 1; void load() }"
        />
      </section>
    </template>

    <template v-else>
      <div class="grid grid-cols-2 lg:grid-cols-4 gap-4">
        <button
          v-for="key in ['PENDING', 'RUNNING', 'SUCCEEDED', 'DEAD_LETTER']"
          :key="key"
          type="button"
          class="rounded-xl border bg-card p-5 text-left transition-colors hover:bg-muted/40"
          :class="jobStatusFilter === key ? 'border-primary ring-1 ring-primary/30' : 'border-border'"
          @click="switchFilter(jobStatusFilter === key ? 'ALL' : key)"
        >
          <p class="text-sm text-muted-foreground">{{ jobStatusLabels[key] }}</p>
          <p class="text-3xl font-semibold mt-2 tabular-nums">{{ (jobSummary[key] || 0).toLocaleString() }}</p>
        </button>
      </div>

      <div class="flex flex-wrap items-center gap-1.5">
        <Button
          v-for="key in ['ALL', 'PENDING', 'RUNNING', 'SUCCEEDED', 'DEAD_LETTER']"
          :key="key"
          size="sm"
          class="h-8 px-2.5 text-xs"
          :variant="jobStatusFilter === key ? 'default' : 'outline'"
          @click="switchFilter(key)"
        >
          {{ jobStatusLabels[key] }}
        </Button>
      </div>

      <section class="rounded-xl border border-border bg-card overflow-hidden">
        <div class="overflow-x-auto">
          <table class="w-full min-w-[860px] text-sm text-left">
            <thead class="text-muted-foreground bg-muted/50">
              <tr>
                <th class="px-4 py-3 font-medium whitespace-nowrap w-[220px]">消费者组 / 类型</th>
                <th class="px-4 py-3 font-medium whitespace-nowrap w-[150px]">状态 / 重试</th>
                <th class="px-4 py-3 font-medium whitespace-nowrap">最后错误</th>
                <th class="px-4 py-3 font-medium whitespace-nowrap w-[165px]">创建时间</th>
                <th class="px-4 py-3 font-medium text-right whitespace-nowrap w-[180px]">操作</th>
              </tr>
            </thead>
            <tbody>
              <tr v-if="!loading && jobs.length === 0" class="border-t border-border">
                <td colspan="5" class="px-4 py-10 text-center text-muted-foreground">当前筛选条件下暂无异步作业</td>
              </tr>
              <tr v-for="job in jobs" :key="job.id" class="border-t border-border hover:bg-muted/20">
                <td class="px-4 py-3 whitespace-nowrap">
                  <p class="font-medium font-mono text-xs">{{ job.consumerGroup }}</p>
                  <p class="text-xs text-muted-foreground">{{ job.jobType }} · #{{ job.id }}</p>
                </td>
                <td class="px-4 py-3 whitespace-nowrap">
                  <span class="px-2 py-0.5 rounded-full text-xs font-medium whitespace-nowrap" :class="statusBadgeClass(job.status)">
                    {{ jobStatusLabels[job.status] || job.status }} ({{ job.retryCount }}/{{ job.maxRetries }})
                  </span>
                </td>
                <td class="px-4 py-3 text-xs text-muted-foreground max-w-[320px]">
                  <span class="block truncate" :title="job.lastError || ''">{{ job.lastError || '—' }}</span>
                </td>
                <td class="px-4 py-3 text-xs text-muted-foreground whitespace-nowrap tabular-nums">
                  {{ formatTime(job.createdAt) }}
                </td>
                <td class="px-4 py-3 text-right whitespace-nowrap">
                  <div class="inline-flex items-center gap-1.5">
                    <Button size="sm" variant="ghost" class="h-7 px-2 text-xs" @click="detailJob = job">
                      <Eye class="size-3.5" /> 详情
                    </Button>
                    <Button
                      v-if="job.status === 'DEAD_LETTER' || job.status === 'PENDING'"
                      size="sm"
                      variant="outline"
                      class="h-7 px-2 text-xs"
                      :disabled="retryingId === job.id"
                      @click="retryJob(job.id)"
                    >
                      <RotateCcw class="size-3.5" /> 重试
                    </Button>
                    <Button
                      v-if="job.status === 'DEAD_LETTER'"
                      size="sm"
                      variant="outline"
                      class="h-7 px-2 text-xs text-destructive"
                      :disabled="discardingId === job.id"
                      @click="discardJob(job.id)"
                    >
                      <Trash2 class="size-3.5" /> 丢弃
                    </Button>
                  </div>
                </td>
              </tr>
            </tbody>
          </table>
        </div>
        <DataPagination
          :page="page"
          :page-size="pageSize"
          :total="total"
          :loading="loading"
          @update:page="p => { page = p; void load() }"
          @update:page-size="s => { pageSize = s; page = 1; void load() }"
        />
      </section>
    </template>

    <Dialog :open="!!detailJob" @update:open="v => { if (!v) detailJob = null }">
      <DialogContent class="max-w-2xl">
        <template v-if="detailJob">
          <DialogHeader>
            <DialogTitle>异步作业详情 #{{ detailJob.id }}</DialogTitle>
            <DialogDescription>{{ detailJob.consumerGroup }} · {{ detailJob.jobType }} · 重试 {{ detailJob.retryCount }}/{{ detailJob.maxRetries }}</DialogDescription>
          </DialogHeader>
          <div class="space-y-3 text-xs">
            <div v-if="detailJob.lastError" class="space-y-1">
              <p class="font-medium text-destructive">最后一次错误</p>
              <pre class="rounded-lg border border-destructive/30 bg-destructive/5 p-3 whitespace-pre-wrap break-all max-h-40 overflow-auto font-mono">{{ detailJob.lastError }}</pre>
            </div>
            <div class="space-y-1">
              <p class="font-medium text-muted-foreground">任务载荷 (Payload)</p>
              <pre class="rounded-lg border border-border bg-muted/40 p-3 whitespace-pre-wrap break-all max-h-56 overflow-auto font-mono">{{ detailJob.payload || '{}' }}</pre>
            </div>
          </div>
          <DialogFooter>
            <Button v-if="detailJob.status === 'DEAD_LETTER'" variant="outline" class="text-destructive" :disabled="discardingId === detailJob.id" @click="discardJob(detailJob.id)">
              <Trash2 class="size-3.5" /> 丢弃任务
            </Button>
            <Button v-if="detailJob.status === 'DEAD_LETTER' || detailJob.status === 'PENDING'" variant="outline" :disabled="retryingId === detailJob.id" @click="retryJob(detailJob.id)">
              <RotateCcw class="size-3.5" /> 立即重试
            </Button>
            <Button @click="detailJob = null">关闭</Button>
          </DialogFooter>
        </template>
      </DialogContent>
    </Dialog>
  </div>
</template>
