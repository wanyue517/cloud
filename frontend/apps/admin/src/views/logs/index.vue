<script setup lang="ts">
import { onMounted, ref, watch } from 'vue'
import { useRoute } from 'vue-router'
import {
  Activity,
  AlertTriangle,
  Check,
  CheckCircle2,
  ChevronDown,
  ChevronUp,
  Copy,
  Database,
  GitCommitHorizontal,
  RefreshCw,
  Search,
  SearchCheck,
  ShieldCheck,
  Trash2,
} from '@lucide/vue'
import { Button } from '@repo/ui/button'
import { confirm } from '@repo/ui/confirm-dialog'
import { Input } from '@repo/ui/input'
import { DataPagination } from '@repo/ui/pagination'
import { Sheet, SheetContent, SheetDescription, SheetHeader, SheetTitle } from '@repo/ui/sheet'
import { toast } from '@repo/ui/toast'
import { request } from '@repo/session/request'

interface RequestLogEntry {
  traceId: string
  method: string
  path: string
  status: number
  errorType?: string
  durationMs: number
  userId?: string | null
  startedAt?: string
  at: string
}

interface LogsPayload {
  metrics: {
    totalRequests: number
    errorRequests: number
    errorRate: number
    avgLatencyMs: number
    p95LatencyMs: number
  }
  total: number
  page: number
  pageSize: number
  recentRequests: RequestLogEntry[]
}

interface ErrorReportItem {
  id: string
  traceId: string
  level: string
  httpStatus: number
  errorCode: number
  errorType?: string
  method: string
  path: string
  userId?: string | null
  exceptionClass: string
  message: string
  stackTrace?: string | null
  resolved: boolean
  resolvedAt?: string | null
  createdAt: string
}

interface ErrorReportsPayload {
  summary: { total: number; unresolved: number; serverErrors: number }
  total: number
  page: number
  pageSize: number
  items: ErrorReportItem[]
}

interface TraceTimelineNode {
  kind: 'REQUEST' | 'ERROR'
  id?: string
  at: string
  finishedAt?: string
  method: string
  path: string
  status: number
  errorCode?: number
  errorType?: string
  durationMs?: number
  level?: string
  exceptionClass?: string
  message?: string
  stackTrace?: string | null
  userId?: string | null
  resolved?: boolean
}

interface TraceTimelinePayload {
  traceId: string
  requestCount: number
  errorCount: number
  timeline: TraceTimelineNode[]
}

interface ConsistencyPayload {
  totalFiles: number
  indexedFiles: number
  pendingOutbox: number
  orphanChunks: number
  consistent: boolean
}

interface GcPayload {
  dryRun: boolean
  graceMinutes: number
  orphanCount: number
  deletedCount: number
  reclaimedBytes: number
}

interface AuditLogItem {
  id: string
  adminUserId?: string | null
  adminName?: string
  action: string
  targetType: string
  targetId?: string | null
  detail?: string | null
  ipAddress?: string | null
  traceId?: string | null
  createdAt: string
}

interface AuditLogsPayload {
  total: number
  page: number
  pageSize: number
  items: AuditLogItem[]
}

const ERROR_TYPE_OPTIONS = [
  { value: 'ALL', label: '全部类型' },
  { value: 'SERVER_5XX', label: '5xx 服务端异常' },
  { value: 'AUTH', label: '鉴权/权限 (401/403)' },
  { value: 'NOT_FOUND', label: '资源不存在 (404)' },
  { value: 'BIZ', label: '业务异常 (Biz)' },
  { value: 'CLIENT_4XX', label: '其他 4xx 请求错误' },
] as const

const REQUEST_TYPE_OPTIONS = [
  { value: 'ALL', label: '全部请求' },
  { value: 'ERRORS', label: '仅异常请求' },
  { value: 'SERVER_5XX', label: '5xx 服务端' },
  { value: 'AUTH', label: '401/403 鉴权' },
  { value: 'NOT_FOUND', label: '404 不存在' },
  { value: 'CLIENT_4XX', label: '其他 4xx' },
  { value: 'OK', label: '2xx/3xx 正常' },
] as const

const errorTypeLabels: Record<string, string> = {
  SERVER_5XX: '服务端 5xx',
  AUTH: '鉴权/权限',
  NOT_FOUND: '资源不存在',
  BIZ: '业务异常',
  CLIENT_4XX: '请求参数 4xx',
  OK: '正常',
}

const activeTab = ref<'errors' | 'requests' | 'audit'>('errors')
const errorFilter = ref<'unresolved' | 'all' | 'resolved'>('unresolved')
const errorTypeFilter = ref('ALL')
const requestTypeFilter = ref('ALL')
const keyword = ref('')
const errorPage = ref(1)
const errorPageSize = ref(20)
const requestPage = ref(1)
const requestPageSize = ref(20)
const auditPage = ref(1)
const auditPageSize = ref(20)
const auditLogs = ref<AuditLogsPayload | null>(null)
const expandedId = ref<string | null>(null)
const copiedErrorId = ref<string | null>(null)

const traceDrawerOpen = ref(false)
const traceLoading = ref(false)
const traceData = ref<TraceTimelinePayload | null>(null)

const errorReports = ref<ErrorReportsPayload | null>(null)
const logsData = ref<LogsPayload | null>(null)
const consistency = ref<ConsistencyPayload | null>(null)
const gcReport = ref<GcPayload | null>(null)
const loading = ref(false)
const busy = ref(false)
const error = ref('')
const notice = ref('')
let searchTimer: ReturnType<typeof setTimeout> | undefined

function formatBytes(bytes: number) {
  if (!bytes) return '0 B'
  const units = ['B', 'KB', 'MB', 'GB']
  const i = Math.min(3, Math.floor(Math.log(bytes) / Math.log(1024)))
  return `${(bytes / 1024 ** i).toFixed(i ? 1 : 0)} ${units[i]}`
}

function formatDateTime(raw?: string | null) {
  if (!raw) return '—'
  const d = new Date(raw)
  return Number.isNaN(d.getTime()) ? raw : d.toLocaleString('zh-CN')
}

function errorTypeClass(type?: string) {
  switch (type) {
    case 'SERVER_5XX':
      return 'bg-destructive/15 text-destructive'
    case 'AUTH':
      return 'bg-amber-500/15 text-amber-700 dark:text-amber-300'
    case 'NOT_FOUND':
      return 'bg-slate-500/15 text-slate-700 dark:text-slate-300'
    case 'BIZ':
    case 'CLIENT_4XX':
      return 'bg-orange-500/15 text-orange-700 dark:text-orange-300'
    case 'OK':
      return 'bg-emerald-500/15 text-emerald-700 dark:text-emerald-300'
    default:
      return 'bg-muted text-muted-foreground'
  }
}

async function copyText(text: string) {
  if (navigator.clipboard?.writeText) {
    await navigator.clipboard.writeText(text)
    return
  }
  const ta = document.createElement('textarea')
  ta.value = text
  ta.style.position = 'fixed'
  ta.style.opacity = '0'
  document.body.appendChild(ta)
  ta.select()
  document.execCommand('copy')
  ta.remove()
}

async function copyErrorDetail(item: ErrorReportItem) {
  const lines = [
    `时间: ${formatDateTime(item.createdAt)}`,
    `类型: ${errorTypeLabels[item.errorType || ''] || item.errorType || '—'}`,
    `状态: HTTP ${item.httpStatus} (code=${item.errorCode}, level=${item.level})`,
    `接口: ${item.method} ${item.path}`,
    `TraceId: ${item.traceId || '—'}`,
    `用户ID: ${item.userId || '匿名'}`,
    `异常类: ${item.exceptionClass || '—'}`,
    `错误信息: ${item.message || '—'}`,
    '',
    '完整堆栈:',
    item.stackTrace || '(无堆栈信息)',
  ]
  try {
    await copyText(lines.join('\n'))
    copiedErrorId.value = item.id
    toast.success('已复制完整错误信息与堆栈')
    window.setTimeout(() => { if (copiedErrorId.value === item.id) copiedErrorId.value = null }, 2000)
  } catch {
    toast.error('复制失败，请手动选中复制')
  }
}

async function openTraceTimeline(traceId: string) {
  const clean = traceId.trim()
  if (!clean) {
    toast.error('该记录暂无 TraceId')
    return
  }
  traceDrawerOpen.value = true
  traceLoading.value = true
  traceData.value = null
  try {
    traceData.value = await request.get<TraceTimelinePayload>(`/v1/admin/traces/${encodeURIComponent(clean)}`)
  } catch (e) {
    toast.error(e instanceof Error ? e.message : '加载链路时间线失败')
  } finally {
    traceLoading.value = false
  }
}

async function loadErrors() {
  const params: Record<string, unknown> = {
    page: errorPage.value,
    pageSize: errorPageSize.value,
  }
  if (errorFilter.value !== 'all') params.resolved = errorFilter.value === 'resolved'
  if (errorTypeFilter.value !== 'ALL') params.errorType = errorTypeFilter.value
  if (keyword.value.trim()) params.keyword = keyword.value.trim()
  errorReports.value = await request.get<ErrorReportsPayload>('/v1/admin/error-reports', params)
}

async function loadRequests() {
  const params: Record<string, unknown> = {
    page: requestPage.value,
    pageSize: requestPageSize.value,
  }
  if (requestTypeFilter.value !== 'ALL') params.errorType = requestTypeFilter.value
  if (keyword.value.trim()) params.keyword = keyword.value.trim()
  logsData.value = await request.get<LogsPayload>('/v1/admin/logs', params)
}

async function loadAuditLogs() {
  const params: Record<string, unknown> = {
    page: auditPage.value,
    pageSize: auditPageSize.value,
  }
  if (keyword.value.trim()) params.keyword = keyword.value.trim()
  auditLogs.value = await request.get<AuditLogsPayload>('/v1/admin/audit-logs', params)
}

async function loadAll() {
  loading.value = true
  error.value = ''
  try {
    const [, , , consRes] = await Promise.all([
      loadErrors(),
      loadRequests(),
      loadAuditLogs(),
      request.get<ConsistencyPayload>('/v1/admin/search/consistency'),
    ])
    consistency.value = consRes
  } catch (e) {
    error.value = e instanceof Error ? e.message : '加载错误上报与观测数据失败'
  } finally {
    loading.value = false
  }
}

async function resolveError(id: string) {
  busy.value = true
  error.value = ''
  notice.value = ''
  try {
    await request.put(`/v1/admin/error-reports/${id}/resolve`)
    notice.value = `已将异常记录 #${id} 标记为已处理`
    await loadErrors()
  } catch (e) {
    error.value = e instanceof Error ? e.message : '标记失败'
  } finally {
    busy.value = false
  }
}

async function clearResolvedErrors() {
  const ok = await confirm({
    title: '清理已处理异常记录',
    description: '将永久删除所有已标记为“已处理”的后台错误上报记录，确定清理吗？',
    confirmText: '确认清理',
    variant: 'destructive',
  })
  if (!ok) return
  busy.value = true
  error.value = ''
  notice.value = ''
  try {
    const res = await request.delete<{ deleted: number }>('/v1/admin/error-reports/resolved')
    toast.success(`已清理 ${res.deleted} 条已处理的异常记录`)
    errorPage.value = 1
    await loadErrors()
  } catch (e) {
    const msg = e instanceof Error ? e.message : '清理失败'
    error.value = msg
    toast.error(msg)
  } finally {
    busy.value = false
  }
}

async function runRebuildSearch() {
  if (busy.value) return
  busy.value = true
  error.value = ''
  notice.value = ''
  try {
    await request.post('/v1/admin/search/rebuild')
    toast.success('已触发全站搜索索引重建任务，后台 Outbox 将自动同步。')
    await loadAll()
  } catch (e) {
    const msg = e instanceof Error ? e.message : '触发索引重建失败'
    error.value = msg
    toast.error(msg)
  } finally {
    busy.value = false
  }
}

async function runStorageGc(dryRun: boolean) {
  if (busy.value) return
  if (!dryRun) {
    const ok = await confirm({
      title: '高危操作：执行物理对象延迟回收',
      description: '将真实物理删除无引用且超过 60 分钟宽限期的孤儿存储对象，删除后不可恢复。建议先执行“孤儿演练扫描”确认范围。确定继续吗？',
      confirmText: '确认执行回收',
      variant: 'destructive',
    })
    if (!ok) return
  }
  busy.value = true
  error.value = ''
  notice.value = ''
  try {
    const res = await request.post<GcPayload>(`/v1/admin/storage/gc?dryRun=${dryRun ? 'true' : 'false'}&graceMinutes=60`)
    gcReport.value = res
    toast.success(dryRun
      ? `孤儿扫描演练完成：发现 ${res.orphanCount} 个孤儿对象（可回收 ${formatBytes(res.reclaimedBytes)}）`
      : `孤儿回收完成：安全清理 ${res.deletedCount} 个孤儿对象，释放 ${formatBytes(res.reclaimedBytes)}`)
  } catch (e) {
    const msg = e instanceof Error ? e.message : '执行孤儿扫描失败'
    error.value = msg
    toast.error(msg)
  } finally {
    busy.value = false
  }
}

function switchErrorFilter(next: 'unresolved' | 'all' | 'resolved') {
  errorFilter.value = next
  errorPage.value = 1
  void loadErrors()
}

function switchErrorType(next: string) {
  errorTypeFilter.value = next
  errorPage.value = 1
  void loadErrors()
}

function switchRequestType(next: string) {
  requestTypeFilter.value = next
  requestPage.value = 1
  void loadRequests()
}

watch(keyword, () => {
  if (searchTimer) clearTimeout(searchTimer)
  searchTimer = setTimeout(() => {
    errorPage.value = 1
    requestPage.value = 1
    auditPage.value = 1
    if (activeTab.value === 'errors') void loadErrors()
    else if (activeTab.value === 'requests') void loadRequests()
    else void loadAuditLogs()
  }, 250)
})

const route = useRoute()

onMounted(() => {
  void loadAll()
  const traceId = typeof route.query.traceId === 'string' ? route.query.traceId.trim() : ''
  if (traceId) {
    void openTraceTimeline(traceId)
  }
})

watch(
  () => route.query.traceId,
  (val) => {
    const traceId = typeof val === 'string' ? val.trim() : ''
    if (traceId) {
      void openTraceTimeline(traceId)
    }
  },
)
</script>

<template>
  <div class="space-y-6">
    <div class="flex flex-wrap items-center justify-between gap-3">
      <div>
        <h2 class="text-xl font-semibold">管理审计与链路追踪</h2>
        <p class="text-sm text-muted-foreground mt-1">支持按错误类型与 TraceId 检索异常，点击任意 TraceId 可查看完整请求与报错时间线。</p>
      </div>
      <div class="flex items-center gap-2 shrink-0">
        <Button variant="outline" size="sm" :disabled="loading" @click="loadAll">
          <RefreshCw class="size-4" :class="{ 'animate-spin': loading }" /> 刷新
        </Button>
      </div>
    </div>

    <p v-if="error" role="alert" class="rounded-lg border border-destructive/30 bg-destructive/10 px-4 py-3 text-sm text-destructive">{{ error }}</p>
    <p v-if="notice" role="status" class="rounded-lg border border-emerald-500/30 bg-emerald-500/10 px-4 py-3 text-sm text-emerald-700 dark:text-emerald-300">{{ notice }}</p>

    <div class="grid grid-cols-2 lg:grid-cols-4 gap-4">
      <section class="rounded-xl border border-border bg-card p-5">
        <p class="text-sm text-muted-foreground">待处理异常</p>
        <p class="text-3xl font-semibold mt-2 tabular-nums text-destructive">{{ (errorReports?.summary.unresolved ?? 0).toLocaleString() }}</p>
      </section>
      <section class="rounded-xl border border-border bg-card p-5">
        <p class="text-sm text-muted-foreground">累计上报异常</p>
        <p class="text-3xl font-semibold mt-2 tabular-nums">{{ (errorReports?.summary.total ?? 0).toLocaleString() }}</p>
      </section>
      <section class="rounded-xl border border-border bg-card p-5">
        <p class="text-sm text-muted-foreground">API 异常率 / 累计请求</p>
        <p class="text-2xl font-semibold mt-2 tabular-nums">{{ logsData?.metrics.errorRate ?? 0 }}% · {{ (logsData?.metrics.totalRequests ?? 0).toLocaleString() }}</p>
      </section>
      <section class="rounded-xl border border-border bg-card p-5">
        <p class="text-sm text-muted-foreground">P95 延迟 / 平均</p>
        <p class="text-2xl font-semibold mt-2 tabular-nums">{{ logsData?.metrics.p95LatencyMs ?? 0 }} / {{ logsData?.metrics.avgLatencyMs ?? 0 }} ms</p>
      </section>
    </div>

    <div class="flex flex-wrap items-center justify-between gap-2 border-b border-border pb-2">
      <div class="flex items-center gap-2">
        <Button size="sm" :variant="activeTab === 'errors' ? 'default' : 'ghost'" @click="activeTab = 'errors'">
          <AlertTriangle class="size-4" /> 后台错误上报 ({{ errorReports?.summary.unresolved ?? 0 }})
        </Button>
        <Button size="sm" :variant="activeTab === 'requests' ? 'default' : 'ghost'" @click="activeTab = 'requests'">
          <Activity class="size-4" /> 请求链路日志与运维
        </Button>
        <Button size="sm" :variant="activeTab === 'audit' ? 'default' : 'ghost'" @click="activeTab = 'audit'; if (!auditLogs) void loadAuditLogs()">
          <ShieldCheck class="size-4" /> 操作审计日志 ({{ auditLogs?.total ?? 0 }})
        </Button>
      </div>
      <div class="flex flex-wrap items-center gap-2">
        <div class="relative min-w-[220px]">
          <Search :size="14" class="pointer-events-none absolute left-3 top-1/2 -translate-y-1/2 text-muted-foreground" />
          <Input v-model="keyword" class="h-8 pl-8 text-xs" placeholder="搜索 TraceId、接口路径或错误信息…" />
        </div>
        <template v-if="activeTab === 'errors'">
          <Button size="sm" class="h-8 px-2.5 text-xs" :variant="errorFilter === 'unresolved' ? 'default' : 'outline'" @click="switchErrorFilter('unresolved')">待处理</Button>
          <Button size="sm" class="h-8 px-2.5 text-xs" :variant="errorFilter === 'all' ? 'default' : 'outline'" @click="switchErrorFilter('all')">全部</Button>
          <Button size="sm" class="h-8 px-2.5 text-xs" :variant="errorFilter === 'resolved' ? 'default' : 'outline'" @click="switchErrorFilter('resolved')">已处理</Button>
          <Button size="sm" class="h-8 px-2.5 text-xs" variant="outline" :disabled="busy" @click="clearResolvedErrors">
            <Trash2 class="size-3.5" /> 清理已处理
          </Button>
        </template>
      </div>
    </div>

    <template v-if="activeTab === 'errors'">
      <div class="flex flex-wrap items-center gap-1.5">
        <span class="text-xs text-muted-foreground mr-1">错误类型：</span>
        <Button
          v-for="opt in ERROR_TYPE_OPTIONS"
          :key="opt.value"
          size="sm"
          class="h-7 px-2.5 text-xs"
          :variant="errorTypeFilter === opt.value ? 'default' : 'outline'"
          @click="switchErrorType(opt.value)"
        >
          {{ opt.label }}
        </Button>
      </div>

      <section class="rounded-xl border border-border bg-card overflow-hidden">
        <div class="overflow-x-auto">
          <table class="w-full min-w-[980px] text-sm text-left">
            <thead class="text-muted-foreground bg-muted/50">
              <tr>
                <th class="px-4 py-2.5 font-medium whitespace-nowrap w-[170px]">时间 / 状态</th>
                <th class="px-4 py-2.5 font-medium whitespace-nowrap w-[120px]">错误类型</th>
                <th class="px-4 py-2.5 font-medium whitespace-nowrap w-[250px]">接口路径 / Trace</th>
                <th class="px-4 py-2.5 font-medium whitespace-nowrap">错误详情</th>
                <th class="px-4 py-2.5 font-medium text-right whitespace-nowrap w-[260px]">操作</th>
              </tr>
            </thead>
            <tbody>
              <tr v-if="!loading && !(errorReports?.items?.length)" class="border-t border-border">
                <td colspan="5" class="px-4 py-10 text-center text-muted-foreground">当前筛选条件下无异常上报记录</td>
              </tr>
              <template v-for="item in errorReports?.items || []" :key="item.id">
                <tr class="border-t border-border hover:bg-muted/20">
                  <td class="px-4 py-2.5 whitespace-nowrap">
                    <div class="flex items-center gap-1.5">
                      <span
                        class="px-2 py-0.5 rounded-full text-xs font-mono whitespace-nowrap shrink-0"
                        :class="item.httpStatus >= 500 ? 'bg-destructive/15 text-destructive' : 'bg-amber-500/15 text-amber-700 dark:text-amber-300'"
                      >
                        {{ item.httpStatus }}
                      </span>
                      <span
                        v-if="item.resolved"
                        class="px-1.5 py-0.5 rounded bg-emerald-500/15 text-emerald-700 dark:text-emerald-300 text-[11px] whitespace-nowrap shrink-0"
                      >
                        已处理
                      </span>
                    </div>
                    <p class="text-[11px] text-muted-foreground mt-1 tabular-nums">{{ formatDateTime(item.createdAt) }}</p>
                  </td>
                  <td class="px-4 py-2.5 whitespace-nowrap">
                    <span class="inline-flex items-center px-2 py-0.5 rounded-full text-xs font-medium whitespace-nowrap" :class="errorTypeClass(item.errorType)">
                      {{ errorTypeLabels[item.errorType || ''] || item.errorType || '—' }}
                    </span>
                  </td>
                  <td class="px-4 py-2.5 font-mono text-xs max-w-[250px]">
                    <div class="flex items-center gap-1.5 min-w-0">
                      <span class="font-semibold shrink-0">{{ item.method }}</span>
                      <span class="truncate" :title="item.path">{{ item.path }}</span>
                    </div>
                    <button
                      v-if="item.traceId"
                      type="button"
                      class="mt-1 inline-flex items-center gap-1 text-[11px] text-primary hover:underline max-w-full"
                      :title="`查看链路 ${item.traceId}`"
                      @click="openTraceTimeline(item.traceId)"
                    >
                      <GitCommitHorizontal class="size-3 shrink-0" />
                      <span class="truncate">{{ item.traceId }}</span>
                    </button>
                    <p v-else class="text-[11px] text-muted-foreground mt-1">Trace: —</p>
                  </td>
                  <td class="px-4 py-2.5 max-w-[300px]">
                    <p class="text-sm font-medium truncate" :title="item.message">{{ item.message }}</p>
                    <p class="text-[11px] text-muted-foreground font-mono truncate" :title="item.exceptionClass">{{ item.exceptionClass || '—' }}</p>
                  </td>
                  <td class="px-4 py-2.5 text-right whitespace-nowrap">
                    <div class="inline-flex items-center gap-1.5 flex-nowrap">
                      <Button
                        size="sm"
                        variant="outline"
                        class="h-7 px-2 text-xs"
                        @click="expandedId = expandedId === item.id ? null : item.id"
                      >
                        <ChevronUp v-if="expandedId === item.id" class="size-3.5" />
                        <ChevronDown v-else class="size-3.5" /> 详情
                      </Button>
                      <Button size="sm" variant="outline" class="h-7 px-2 text-xs" @click="copyErrorDetail(item)">
                        <Check v-if="copiedErrorId === item.id" class="size-3.5 text-emerald-500" />
                        <Copy v-else class="size-3.5" /> {{ copiedErrorId === item.id ? '已复制' : '复制' }}
                      </Button>
                      <Button v-if="!item.resolved" size="sm" variant="outline" class="h-7 px-2 text-xs" :disabled="busy" @click="resolveError(item.id)">
                        <CheckCircle2 class="size-3.5" /> 已处理
                      </Button>
                    </div>
                  </td>
                </tr>
                <tr v-if="expandedId === item.id" class="border-t border-border bg-muted/30">
                  <td colspan="5" class="px-4 py-3 space-y-2.5">
                    <div class="flex flex-wrap items-center justify-between gap-2 text-xs">
                      <div class="flex flex-wrap items-center gap-x-4 gap-y-1 text-muted-foreground">
                        <span><strong>完整接口：</strong><code class="font-mono text-foreground">{{ item.method }} {{ item.path }}</code></span>
                        <span><strong>TraceId：</strong><code class="font-mono text-foreground">{{ item.traceId || '—' }}</code></span>
                        <span><strong>用户 ID：</strong><code class="font-mono text-foreground">{{ item.userId || '匿名' }}</code></span>
                        <span><strong>错误码：</strong><code class="font-mono text-foreground">{{ item.errorCode }}</code></span>
                      </div>
                      <div class="flex items-center gap-1.5">
                        <Button v-if="item.traceId" size="sm" variant="outline" class="h-7 px-2.5 text-xs" @click="openTraceTimeline(item.traceId)">
                          <GitCommitHorizontal class="size-3.5" /> 链路时间线
                        </Button>
                        <Button size="sm" variant="outline" class="h-7 px-2.5 text-xs" @click="copyErrorDetail(item)">
                          <Check v-if="copiedErrorId === item.id" class="size-3.5 text-emerald-500" />
                          <Copy v-else class="size-3.5" /> {{ copiedErrorId === item.id ? '已复制完整堆栈' : '复制完整堆栈' }}
                        </Button>
                      </div>
                    </div>
                    <div class="rounded-md border border-border bg-background px-3 py-2 text-xs">
                      <div class="font-medium text-foreground break-all">{{ item.message }}</div>
                      <div v-if="item.exceptionClass" class="mt-0.5 font-mono text-[11px] text-muted-foreground break-all">{{ item.exceptionClass }}</div>
                    </div>
                    <pre
                      v-if="item.stackTrace"
                      class="overflow-x-auto whitespace-pre-wrap break-all rounded-md border border-border bg-background p-3 text-[11px] font-mono leading-relaxed select-text max-h-[320px]"
                    >{{ item.stackTrace }}</pre>
                    <p v-else class="text-xs text-muted-foreground">该异常无堆栈信息。</p>
                  </td>
                </tr>
              </template>
            </tbody>
          </table>
        </div>
        <DataPagination
          :page="errorPage"
          :page-size="errorPageSize"
          :total="errorReports?.total ?? 0"
          :loading="loading"
          @update:page="p => { errorPage = p; void loadErrors() }"
          @update:page-size="s => { errorPageSize = s; errorPage = 1; void loadErrors() }"
        />
      </section>
    </template>

    <template v-else-if="activeTab === 'requests'">
      <div class="grid grid-cols-1 lg:grid-cols-2 gap-4">
        <section class="rounded-xl border border-border bg-card p-5 space-y-3">
          <div class="flex items-center justify-between gap-2">
            <div class="flex items-center gap-2 font-medium">
              <SearchCheck class="size-4 text-primary" />
              <span>搜索索引一致性校验</span>
            </div>
            <Button size="sm" variant="outline" :disabled="busy" @click="runRebuildSearch">
              重建全站索引
            </Button>
          </div>
          <div v-if="consistency" class="grid grid-cols-2 gap-3 text-sm">
            <div class="rounded-lg bg-muted/40 p-3">
              <p class="text-xs text-muted-foreground">未删除文件 / 已建索引</p>
              <p class="font-semibold mt-1 tabular-nums">{{ consistency.totalFiles }} / {{ consistency.indexedFiles }}</p>
            </div>
            <div class="rounded-lg bg-muted/40 p-3">
              <p class="text-xs text-muted-foreground">待消费 Outbox / 孤儿分片</p>
              <p class="font-semibold mt-1 tabular-nums">{{ consistency.pendingOutbox }} / {{ consistency.orphanChunks }}</p>
            </div>
          </div>
        </section>

        <section class="rounded-xl border border-border bg-card p-5 space-y-3">
          <div class="flex items-center justify-between gap-2">
            <div class="flex items-center gap-2 font-medium">
              <Database class="size-4 text-primary" />
              <span>存储对象孤儿扫描与延迟回收</span>
            </div>
            <div class="flex items-center gap-2">
              <Button size="sm" variant="outline" :disabled="busy" @click="runStorageGc(true)">孤儿演练扫描</Button>
              <Button size="sm" variant="destructive" :disabled="busy" @click="runStorageGc(false)">
                <Trash2 class="size-3.5" /> 执行延迟回收
              </Button>
            </div>
          </div>
          <p class="text-xs text-muted-foreground">
            仅回收无任何文件版本引用且超过 60 分钟宽限期的物理对象，二次引用保护防止并发误删。
          </p>
          <p v-if="gcReport" class="text-xs bg-muted/40 rounded px-3 py-2">
            最近结果：模式「{{ gcReport.dryRun ? '演练扫描' : '正式回收' }}」 · 发现孤儿 {{ gcReport.orphanCount }} 个 · 已清理 {{ gcReport.deletedCount }} 个 · 释放空间 {{ formatBytes(gcReport.reclaimedBytes) }}
          </p>
        </section>
      </div>

      <div class="flex flex-wrap items-center gap-1.5">
        <span class="text-xs text-muted-foreground mr-1">状态筛选：</span>
        <Button
          v-for="opt in REQUEST_TYPE_OPTIONS"
          :key="opt.value"
          size="sm"
          class="h-7 px-2.5 text-xs"
          :variant="requestTypeFilter === opt.value ? 'default' : 'outline'"
          @click="switchRequestType(opt.value)"
        >
          {{ opt.label }}
        </Button>
      </div>

      <section class="rounded-xl border border-border bg-card overflow-hidden">
        <div class="px-4 py-3 border-b border-border flex items-center justify-between gap-2">
          <div class="flex items-center gap-2 font-medium text-sm">
            <Activity class="size-4 text-primary" />
            <span>最近 API 请求链路日志（保留最近 500 条，含 X-Trace-Id）</span>
          </div>
        </div>
        <div class="overflow-x-auto">
          <table class="w-full min-w-[920px] text-sm text-left">
            <thead class="text-muted-foreground bg-muted/50">
              <tr>
                <th class="px-4 py-2.5 font-medium whitespace-nowrap w-[160px]">时间</th>
                <th class="px-4 py-2.5 font-medium whitespace-nowrap">方法 / 路径</th>
                <th class="px-4 py-2.5 font-medium whitespace-nowrap w-[120px]">状态 / 类型</th>
                <th class="px-4 py-2.5 font-medium whitespace-nowrap w-[90px]">耗时</th>
                <th class="px-4 py-2.5 font-medium whitespace-nowrap w-[260px]">Trace ID（点击追踪）</th>
              </tr>
            </thead>
            <tbody>
              <tr v-if="!loading && !(logsData?.recentRequests?.length)" class="border-t border-border">
                <td colspan="5" class="px-4 py-8 text-center text-muted-foreground">暂无请求记录</td>
              </tr>
              <tr v-for="(item, idx) in logsData?.recentRequests || []" :key="`${item.traceId}-${idx}`" class="border-t border-border hover:bg-muted/20">
                <td class="px-4 py-2.5 text-xs text-muted-foreground whitespace-nowrap tabular-nums">{{ formatDateTime(item.at) }}</td>
                <td class="px-4 py-2.5 font-mono text-xs max-w-[340px]">
                  <div class="flex items-center gap-1.5 min-w-0">
                    <span class="font-semibold shrink-0">{{ item.method }}</span>
                    <span class="truncate" :title="item.path">{{ item.path }}</span>
                  </div>
                </td>
                <td class="px-4 py-2.5 whitespace-nowrap">
                  <span
                    class="px-2 py-0.5 rounded-full text-xs font-mono"
                    :class="item.status >= 400 ? 'bg-destructive/15 text-destructive' : 'bg-emerald-500/15 text-emerald-700 dark:text-emerald-300'"
                  >
                    {{ item.status }}
                  </span>
                </td>
                <td class="px-4 py-2.5 text-xs tabular-nums whitespace-nowrap">{{ item.durationMs }} ms</td>
                <td class="px-4 py-2.5 font-mono text-xs whitespace-nowrap max-w-[260px]">
                  <button
                    v-if="item.traceId"
                    type="button"
                    class="inline-flex items-center gap-1 text-primary hover:underline max-w-full"
                    @click="openTraceTimeline(item.traceId)"
                  >
                    <GitCommitHorizontal class="size-3.5 shrink-0" />
                    <span class="truncate">{{ item.traceId }}</span>
                  </button>
                  <span v-else class="text-muted-foreground">—</span>
                </td>
              </tr>
            </tbody>
          </table>
        </div>
        <DataPagination
          :page="requestPage"
          :page-size="requestPageSize"
          :total="logsData?.total ?? 0"
          :loading="loading"
          @update:page="p => { requestPage = p; void loadRequests() }"
          @update:page-size="s => { requestPageSize = s; requestPage = 1; void loadRequests() }"
        />
      </section>
    </template>

    <template v-else>
      <section class="rounded-xl border border-border bg-card overflow-hidden">
        <div class="px-4 py-3 border-b border-border flex items-center justify-between gap-2">
          <div class="flex items-center gap-2 font-medium text-sm">
            <ShieldCheck class="size-4 text-primary" />
            <span>管理员关键操作持久化审计记录</span>
          </div>
          <span class="text-xs text-muted-foreground">共 {{ (auditLogs?.total ?? 0).toLocaleString() }} 条</span>
        </div>
        <div class="overflow-x-auto">
          <table class="w-full min-w-[920px] text-sm text-left">
            <thead class="text-muted-foreground bg-muted/50">
              <tr>
                <th class="px-4 py-2.5 font-medium whitespace-nowrap w-[165px]">时间</th>
                <th class="px-4 py-2.5 font-medium whitespace-nowrap w-[130px]">操作人</th>
                <th class="px-4 py-2.5 font-medium whitespace-nowrap w-[180px]">动作 / 目标</th>
                <th class="px-4 py-2.5 font-medium whitespace-nowrap">操作详情</th>
                <th class="px-4 py-2.5 font-medium whitespace-nowrap w-[130px]">来源 IP</th>
              </tr>
            </thead>
            <tbody>
              <tr v-if="!loading && !(auditLogs?.items?.length)" class="border-t border-border">
                <td colspan="5" class="px-4 py-10 text-center text-muted-foreground">暂无管理操作审计记录</td>
              </tr>
              <tr v-for="item in auditLogs?.items || []" :key="item.id" class="border-t border-border hover:bg-muted/20">
                <td class="px-4 py-2.5 text-xs text-muted-foreground whitespace-nowrap tabular-nums">{{ formatDateTime(item.createdAt) }}</td>
                <td class="px-4 py-2.5 text-xs font-medium whitespace-nowrap">
                  {{ item.adminName || (item.adminUserId ? `#${item.adminUserId}` : '系统管理员') }}
                </td>
                <td class="px-4 py-2.5 whitespace-nowrap">
                  <span class="px-2 py-0.5 rounded bg-muted font-mono text-[11px]">{{ item.action }}</span>
                  <span class="ml-1.5 text-xs text-muted-foreground">{{ item.targetType }}</span>
                </td>
                <td class="px-4 py-2.5 text-xs text-foreground max-w-[360px]">
                  <span class="block truncate" :title="item.detail || ''">{{ item.detail || '—' }}</span>
                </td>
                <td class="px-4 py-2.5 text-xs font-mono text-muted-foreground whitespace-nowrap">{{ item.ipAddress || '—' }}</td>
              </tr>
            </tbody>
          </table>
        </div>
        <DataPagination
          :page="auditPage"
          :page-size="auditPageSize"
          :total="auditLogs?.total ?? 0"
          :loading="loading"
          @update:page="p => { auditPage = p; void loadAuditLogs() }"
          @update:page-size="s => { auditPageSize = s; auditPage = 1; void loadAuditLogs() }"
        />
      </section>
    </template>

    <!-- 链路追踪时间线抽屉 -->
    <Sheet v-model:open="traceDrawerOpen">
      <SheetContent side="right" class="w-full gap-0 p-0 sm:max-w-2xl">
        <SheetHeader class="border-b border-border px-5 py-4 pr-12 text-left">
          <SheetTitle class="flex items-center gap-2 text-base font-semibold">
            <GitCommitHorizontal class="size-4 shrink-0 text-primary" />
            <span>链路追踪时间线</span>
          </SheetTitle>
          <SheetDescription class="truncate font-mono text-xs">
            {{ traceData?.traceId || '加载中…' }}
          </SheetDescription>
        </SheetHeader>

        <div class="flex-1 overflow-y-auto p-5 space-y-4">
          <div v-if="traceLoading" class="py-12 text-center text-sm text-muted-foreground">正在聚合该 TraceId 的请求与异常记录…</div>
          <template v-else-if="traceData">
            <div class="grid grid-cols-2 gap-3 text-xs">
              <div class="rounded-lg border border-border bg-card p-3">
                <p class="text-muted-foreground">关联 API 请求</p>
                <p class="text-lg font-semibold mt-1 tabular-nums">{{ traceData.requestCount }}</p>
              </div>
              <div class="rounded-lg border border-border bg-card p-3">
                <p class="text-muted-foreground">关联异常上报</p>
                <p class="text-lg font-semibold mt-1 tabular-nums text-destructive">{{ traceData.errorCount }}</p>
              </div>
            </div>

            <div v-if="!traceData.timeline.length" class="rounded-lg border border-border bg-muted/20 p-6 text-center text-xs text-muted-foreground">
              未在最近 500 条内存请求或错误上报库中找到该 TraceId 的节点（可能已超出内存窗口或已清理）。
            </div>

            <ol v-else class="relative border-l-2 border-border ml-3 space-y-4">
              <li v-for="(node, idx) in traceData.timeline" :key="`${node.kind}-${idx}`" class="pl-5 relative">
                <span
                  class="absolute -left-[9px] top-1.5 size-4 rounded-full border-2 border-background"
                  :class="node.kind === 'ERROR' || node.status >= 400 ? 'bg-destructive' : 'bg-emerald-500'"
                />
                <div class="rounded-xl border border-border bg-card p-3.5 space-y-1.5">
                  <div class="flex flex-wrap items-center justify-between gap-2 text-xs">
                    <div class="flex items-center gap-2">
                      <span
                        class="px-2 py-0.5 rounded-full font-medium"
                        :class="node.kind === 'ERROR' ? 'bg-destructive/15 text-destructive' : 'bg-primary/15 text-primary'"
                      >
                        {{ node.kind === 'ERROR' ? '异常上报' : 'API 请求' }}
                      </span>
                      <span class="px-2 py-0.5 rounded-full font-mono" :class="errorTypeClass(node.errorType)">
                        HTTP {{ node.status }}
                      </span>
                      <span v-if="node.durationMs !== undefined" class="text-muted-foreground tabular-nums">{{ node.durationMs }} ms</span>
                    </div>
                    <time class="text-muted-foreground tabular-nums">{{ formatDateTime(node.at) }}</time>
                  </div>
                  <div class="font-mono text-xs break-all">
                    <strong class="mr-1.5">{{ node.method }}</strong>{{ node.path }}
                  </div>
                  <div v-if="node.userId" class="text-[11px] text-muted-foreground">用户 ID：{{ node.userId }}</div>
                  <template v-if="node.kind === 'ERROR'">
                    <p class="text-xs font-medium text-destructive break-all">{{ node.message }}</p>
                    <p v-if="node.exceptionClass" class="text-[11px] font-mono text-muted-foreground break-all">{{ node.exceptionClass }}</p>
                    <pre
                      v-if="node.stackTrace"
                      class="mt-2 max-h-52 overflow-auto rounded-md border border-border bg-muted/30 p-2.5 text-[11px] font-mono leading-relaxed whitespace-pre-wrap break-all"
                    >{{ node.stackTrace }}</pre>
                  </template>
                </div>
              </li>
            </ol>
          </template>
        </div>
      </SheetContent>
    </Sheet>
  </div>
</template>
