<script setup lang="ts">
import { computed, onBeforeUnmount, onMounted, reactive, ref, watch } from 'vue'
import {
  Cpu,
  Database,
  FolderArchive,
  HardDrive,
  MemoryStick,
  RefreshCw,
  Save,
  Search,
  Server,
  Trash2,
  Zap,
} from '@lucide/vue'
import { Button } from '@repo/ui/button'
import { confirm } from '@repo/ui/confirm-dialog'
import { Input } from '@repo/ui/input'
import { Switch } from '@repo/ui/switch'
import { toast } from '@repo/ui/toast'
import { request } from '@repo/session/request'
import { DataPagination } from '@repo/ui/pagination'
import { formatBytes } from '@/utils/format'

interface DiskEntry {
  name: string
  mount: string
  type: string
  totalBytes: number
  usedBytes: number
  usableBytes: number
  usagePercent: number
}

interface OverviewPayload {
  sampledAt: string
  host: { hostname: string; osName: string; osVersion: string; osArch: string }
  cpu: { cores: number; systemPercent: number; processPercent: number; load1: number; load5: number; load15: number }
  memory: { totalBytes: number; usedBytes: number; freeBytes: number; usagePercent: number; swapTotalBytes: number; swapUsedBytes: number }
  jvm: {
    heapUsedBytes: number
    heapCommittedBytes: number
    heapMaxBytes: number
    heapUsagePercent: number
    nonHeapUsedBytes: number
    threadCount: number
    daemonThreadCount: number
    peakThreadCount: number
    gcCount: number
    gcTimeMs: number
    javaVersion: string
    vmName: string
    pid: number
    startTime: string
    uptimeMs: number
  }
  disks: DiskEntry[]
}

interface MysqlTableItem {
  tableName: string
  engine: string
  tableRows: number
  dataBytes: number
  indexBytes: number
  totalBytes: number
}

interface MysqlPayload {
  available: boolean
  error?: string
  status?: {
    version: string
    uptimeSeconds: number
    threadsConnected: number
    threadsRunning: number
    maxConnections: number
    connectionUsagePercent: number
    questions: number
    slowQueries: number
    bytesReceived: number
    bytesSent: number
    bufferPoolBytes: number
    bufferPoolUsagePercent: number
    bufferPoolHitRatePercent: number
  }
  hikari?: {
    poolName: string
    maxPoolSize: number
    activeConnections: number
    idleConnections: number
    totalConnections: number
    threadsAwaitingConnection: number
  }
  tablesTotal: number
  page: number
  pageSize: number
  tables: MysqlTableItem[]
}

interface RedisCommandStat {
  command: string
  calls: number
  usec: number
  usecPerCall: string
}

interface RedisKeyItem {
  key: string
  type: string
  ttlSeconds: number
}

interface RedisPayload {
  available: boolean
  error?: string
  summary?: {
    version: string
    mode: string
    os: string
    uptimeSeconds: number
    connectedClients: number
    usedMemoryBytes: number
    usedMemoryHuman: string
    usedMemoryPeakHuman: string
    memFragmentationRatio: string
    totalKeys: number
    keyspaceHits: number
    keyspaceMisses: number
    hitRatePercent: number
    totalNetInputBytes: number
    totalNetOutputBytes: number
  }
  commandStats: RedisCommandStat[]
  keys: RedisKeyItem[]
}

interface CacheDirItem {
  key: string
  label: string
  description: string
  path: string
  fileCount: number
  totalBytes: number
  maxBytes: number
}

interface CachePolicy {
  enabled: boolean
  thumbsMaxMb: number
  previewsMaxMb: number
  storageCacheMaxMb: number
  maxAgeDays: number
  autoGcOrphans: boolean
  pendingCleanup?: boolean
  lastRunAt?: string
  lastDeletedFiles?: number
  lastFreedBytes?: number
}

interface CachesPayload {
  totalBytes: number
  totalFiles: number
  directories: CacheDirItem[]
  policy: CachePolicy
}

const activeTab = ref<'host' | 'mysql' | 'redis' | 'caches'>('host')
const autoRefreshSec = ref<0 | 5 | 15 | 30>(0)
const loading = ref(false)
const busy = ref(false)
const error = ref('')

const overview = ref<OverviewPayload | null>(null)
const mysql = ref<MysqlPayload | null>(null)
const redis = ref<RedisPayload | null>(null)
const caches = ref<CachesPayload | null>(null)

const mysqlPage = ref(1)
const mysqlPageSize = ref(10)

const redisPattern = ref('*')
const redisKeyPage = ref(1)
const redisKeyPageSize = ref(10)

const policyForm = reactive<CachePolicy>({
  enabled: true,
  thumbsMaxMb: 1024,
  previewsMaxMb: 2048,
  storageCacheMaxMb: 1024,
  maxAgeDays: 30,
  autoGcOrphans: false,
})

const policyDirty = ref(false)
let cacheRequest = 0
let refreshTimer: ReturnType<typeof setInterval> | undefined

const pagedRedisKeys = computed(() => {
  const list = redis.value?.keys || []
  const start = (redisKeyPage.value - 1) * redisKeyPageSize.value
  return list.slice(start, start + redisKeyPageSize.value)
})

const maxDiskUsage = computed(() => {
  const list = overview.value?.disks || []
  return list.reduce((max, d) => Math.max(max, Number(d.usagePercent || 0)), 0)
})

function formatDuration(seconds: number) {
  if (!seconds || seconds <= 0) return '0 秒'
  const d = Math.floor(seconds / 86400)
  const h = Math.floor((seconds % 86400) / 3600)
  const m = Math.floor((seconds % 3600) / 60)
  if (d > 0) return `${d} 天 ${h} 小时 ${m} 分`
  if (h > 0) return `${h} 小时 ${m} 分`
  return `${m} 分 ${seconds % 60} 秒`
}

function barColorClass(pct: number) {
  if (pct >= 90) return 'bg-destructive'
  if (pct >= 75) return 'bg-amber-500'
  return 'bg-primary'
}

function textToneClass(pct: number) {
  if (pct >= 90) return 'text-destructive'
  if (pct >= 75) return 'text-amber-600 dark:text-amber-400'
  return 'text-foreground'
}

function applyPolicy(p?: CachePolicy) {
  if (!p) return
  policyForm.enabled = Boolean(p.enabled)
  policyForm.thumbsMaxMb = Number(p.thumbsMaxMb) || 1024
  policyForm.previewsMaxMb = Number(p.previewsMaxMb) || 2048
  policyForm.storageCacheMaxMb = Number(p.storageCacheMaxMb) || 1024
  policyForm.maxAgeDays = Number(p.maxAgeDays) || 30
  policyForm.autoGcOrphans = Boolean(p.autoGcOrphans)
  policyForm.lastRunAt = p.lastRunAt
  policyForm.lastDeletedFiles = p.lastDeletedFiles
  policyForm.lastFreedBytes = p.lastFreedBytes
}

async function loadOverview() {
  overview.value = await request.get<OverviewPayload>('/v1/admin/monitor/overview')
}

async function loadMysql() {
  mysql.value = await request.get<MysqlPayload>('/v1/admin/monitor/mysql', {
    page: mysqlPage.value,
    pageSize: mysqlPageSize.value,
  })
}

async function loadRedis() {
  redis.value = await request.get<RedisPayload>('/v1/admin/monitor/redis', {
    pattern: redisPattern.value.trim() || '*',
    limit: 200,
  })
}

async function loadCaches() {
  const requestId = ++cacheRequest
  const res = await request.get<CachesPayload>('/v1/admin/monitor/caches')
  if (requestId !== cacheRequest) return
  caches.value = res
  if (!policyDirty.value) applyPolicy(res.policy)
}

async function loadCurrent(all = false) {
  loading.value = true
  error.value = ''
  try {
    if (all) {
      await Promise.all([loadOverview(), loadMysql(), loadRedis(), loadCaches()])
    } else if (activeTab.value === 'host') {
      await loadOverview()
    } else if (activeTab.value === 'mysql') {
      await loadMysql()
    } else if (activeTab.value === 'redis') {
      await loadRedis()
    } else {
      await loadCaches()
    }
  } catch (e) {
    error.value = e instanceof Error ? e.message : '加载服务器监控数据失败'
  } finally {
    loading.value = false
  }
}

async function deleteRedisKey(key: string) {
  const ok = await confirm({
    title: '删除 Redis 缓存键',
    description: `确定删除键「${key}」吗？删除后相关临时状态（如验证码或登录态）将立即失效。`,
    confirmText: '确认删除',
    variant: 'destructive',
  })
  if (!ok) return
  busy.value = true
  try {
    await request.delete('/v1/admin/monitor/redis/key', { key })
    toast.success(`已删除 Redis 键：${key}`)
    await loadRedis()
  } catch (e) {
    toast.error(e instanceof Error ? e.message : '删除失败')
  } finally {
    busy.value = false
  }
}

async function cleanupCache(category: string, label: string) {
  const ok = await confirm({
    title: `清理${label}`,
    description: `将立即清理「${label}」中的缓存文件并释放磁盘空间（原文件不受影响，下次访问自动按需重建）。确定继续吗？`,
    confirmText: '确认清理',
    variant: 'destructive',
  })
  if (!ok) return
  busy.value = true
  try {
    const res = await request.post<{ deletedFiles: number; freedBytes: number; expiredUploadsCleaned: number }>(
      `/v1/admin/monitor/caches/cleanup?category=${encodeURIComponent(category)}`,
    )
    toast.success(`已清理 ${res.deletedFiles} 个文件（释放 ${formatBytes(res.freedBytes)}）`)
    await Promise.all([loadCaches(), loadOverview()])
  } catch (e) {
    toast.error(e instanceof Error ? e.message : '清理缓存失败')
  } finally {
    busy.value = false
  }
}

async function saveCachePolicy() {
  busy.value = true
  cacheRequest++
  try {
    const res = await request.put<CachePolicy>('/v1/admin/monitor/caches/policy', {
      enabled: policyForm.enabled,
      thumbsMaxMb: Number(policyForm.thumbsMaxMb),
      previewsMaxMb: Number(policyForm.previewsMaxMb),
      storageCacheMaxMb: Number(policyForm.storageCacheMaxMb),
      maxAgeDays: Number(policyForm.maxAgeDays),
      autoGcOrphans: policyForm.autoGcOrphans,
    })
    applyPolicy(res)
    policyDirty.value = false
    if (res.pendingCleanup) toast.error('策略已保存，仍有占用中的缓存或清理失败的文件，请检查目录')
    else toast.success('缓存限额已生效，本次释放 ' + formatBytes(res.lastFreedBytes ?? 0))
    await loadCaches()
  } catch (e) {
    toast.error(e instanceof Error ? e.message : '保存策略失败')
  } finally {
    busy.value = false
  }
}

watch(autoRefreshSec, sec => {
  if (refreshTimer) {
    clearInterval(refreshTimer)
    refreshTimer = undefined
  }
  if (sec > 0) {
    refreshTimer = setInterval(() => {
      if (!loading.value && !document.hidden) void loadCurrent(false)
    }, sec * 1000)
  }
})

function onVisibilityChange() {
  if (!document.hidden && autoRefreshSec.value > 0 && !loading.value) {
    void loadCurrent(false)
  }
}

watch(activeTab, () => {
  void loadCurrent(false)
})

onMounted(() => {
  void loadCurrent(false)
  document.addEventListener('visibilitychange', onVisibilityChange)
})

onBeforeUnmount(() => {
  if (refreshTimer) clearInterval(refreshTimer)
  document.removeEventListener('visibilitychange', onVisibilityChange)
})
</script>

<template>
  <div class="space-y-6">
    <div class="flex flex-wrap items-center justify-between gap-3">
      <div>
        <h2 class="text-xl font-semibold flex items-center gap-2">
          <Server class="size-5 text-primary" /> 服务器资源监控
        </h2>
        <p class="text-sm text-muted-foreground mt-1">实时采集宿主机 CPU / 内存 / 磁盘、JVM、MySQL、Redis 运行状态，并管理服务端缓存定时清理策略。</p>
      </div>
      <div class="flex flex-wrap items-center gap-2 shrink-0">
        <div class="inline-flex items-center gap-1 rounded-md border border-input p-0.5 text-xs">
          <span class="px-2 text-muted-foreground">自动刷新</span>
          <Button
            v-for="sec in ([0, 5, 15, 30] as const)"
            :key="sec"
            size="sm"
            class="h-7 px-2 text-xs"
            :variant="autoRefreshSec === sec ? 'default' : 'ghost'"
            @click="autoRefreshSec = sec"
          >
            {{ sec === 0 ? '关闭' : `${sec}s` }}
          </Button>
        </div>
        <Button variant="outline" size="sm" :disabled="loading" @click="loadCurrent(true)">
          <RefreshCw class="size-4" :class="{ 'animate-spin': loading }" /> 立即刷新
        </Button>
      </div>
    </div>

    <p v-if="error" role="alert" class="rounded-lg border border-destructive/30 bg-destructive/10 px-4 py-3 text-sm text-destructive">{{ error }}</p>

    <div class="flex flex-wrap items-center gap-2 border-b border-border pb-2">
      <Button size="sm" :variant="activeTab === 'host' ? 'default' : 'ghost'" @click="activeTab = 'host'">
        <Cpu class="size-4" /> 宿主机与 JVM
      </Button>
      <Button size="sm" :variant="activeTab === 'mysql' ? 'default' : 'ghost'" @click="activeTab = 'mysql'">
        <Database class="size-4" /> MySQL 监控
      </Button>
      <Button size="sm" :variant="activeTab === 'redis' ? 'default' : 'ghost'" @click="activeTab = 'redis'">
        <Zap class="size-4" /> Redis 监控
      </Button>
      <Button size="sm" :variant="activeTab === 'caches' ? 'default' : 'ghost'" @click="activeTab = 'caches'">
        <FolderArchive class="size-4" /> 服务端缓存治理
      </Button>
    </div>

    <!-- Tab 1: 宿主机与 JVM -->
    <template v-if="activeTab === 'host' && overview">
      <div class="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-4 gap-4">
        <section class="rounded-xl border border-border bg-card p-5 space-y-2.5">
          <div class="flex items-center justify-between text-sm text-muted-foreground">
            <span>CPU 使用率</span>
            <Cpu class="size-4 text-primary" />
          </div>
          <p class="text-3xl font-semibold tabular-nums" :class="textToneClass(overview.cpu.systemPercent)">
            {{ overview.cpu.systemPercent.toFixed(1) }}%
          </p>
          <div class="h-2 w-full rounded-full bg-muted overflow-hidden">
            <div class="h-full transition-all" :class="barColorClass(overview.cpu.systemPercent)" :style="{ width: `${Math.min(100, overview.cpu.systemPercent)}%` }" />
          </div>
          <p class="text-xs text-muted-foreground tabular-nums">
            {{ overview.cpu.cores }} 核 · JVM {{ overview.cpu.processPercent.toFixed(1) }}% · Load {{ overview.cpu.load1 }}/{{ overview.cpu.load5 }}/{{ overview.cpu.load15 }}
          </p>
        </section>

        <section class="rounded-xl border border-border bg-card p-5 space-y-2.5">
          <div class="flex items-center justify-between text-sm text-muted-foreground">
            <span>物理内存</span>
            <MemoryStick class="size-4 text-primary" />
          </div>
          <p class="text-3xl font-semibold tabular-nums" :class="textToneClass(overview.memory.usagePercent)">
            {{ overview.memory.usagePercent.toFixed(1) }}%
          </p>
          <div class="h-2 w-full rounded-full bg-muted overflow-hidden">
            <div class="h-full transition-all" :class="barColorClass(overview.memory.usagePercent)" :style="{ width: `${Math.min(100, overview.memory.usagePercent)}%` }" />
          </div>
          <p class="text-xs text-muted-foreground tabular-nums">
            已用 {{ formatBytes(overview.memory.usedBytes) }} / {{ formatBytes(overview.memory.totalBytes) }}
          </p>
        </section>

        <section class="rounded-xl border border-border bg-card p-5 space-y-2.5">
          <div class="flex items-center justify-between text-sm text-muted-foreground">
            <span>JVM 堆内存</span>
            <Server class="size-4 text-primary" />
          </div>
          <p class="text-3xl font-semibold tabular-nums" :class="textToneClass(overview.jvm.heapUsagePercent)">
            {{ overview.jvm.heapUsagePercent.toFixed(1) }}%
          </p>
          <div class="h-2 w-full rounded-full bg-muted overflow-hidden">
            <div class="h-full transition-all" :class="barColorClass(overview.jvm.heapUsagePercent)" :style="{ width: `${Math.min(100, overview.jvm.heapUsagePercent)}%` }" />
          </div>
          <p class="text-xs text-muted-foreground tabular-nums">
            已用 {{ formatBytes(overview.jvm.heapUsedBytes) }} / 上限 {{ formatBytes(overview.jvm.heapMaxBytes) }}
          </p>
        </section>

        <section class="rounded-xl border border-border bg-card p-5 space-y-2.5">
          <div class="flex items-center justify-between text-sm text-muted-foreground">
            <span>最高磁盘水位</span>
            <HardDrive class="size-4 text-primary" />
          </div>
          <p class="text-3xl font-semibold tabular-nums" :class="textToneClass(maxDiskUsage)">
            {{ maxDiskUsage.toFixed(1) }}%
          </p>
          <div class="h-2 w-full rounded-full bg-muted overflow-hidden">
            <div class="h-full transition-all" :class="barColorClass(maxDiskUsage)" :style="{ width: `${Math.min(100, maxDiskUsage)}%` }" />
          </div>
          <p class="text-xs text-muted-foreground tabular-nums">
            共 {{ overview.disks.length }} 个挂载分区 · 缓存占用 {{ formatBytes(caches?.totalBytes || 0) }}
          </p>
        </section>
      </div>

      <section class="rounded-xl border border-border bg-card p-5">
        <h3 class="text-sm font-semibold mb-3">运行环境与 JVM 详情</h3>
        <dl class="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-3 gap-x-6 gap-y-3 text-xs">
          <div class="flex justify-between gap-2 border-b border-border/50 pb-2">
            <dt class="text-muted-foreground">主机名</dt>
            <dd class="font-mono font-medium truncate">{{ overview.host.hostname }}</dd>
          </div>
          <div class="flex justify-between gap-2 border-b border-border/50 pb-2">
            <dt class="text-muted-foreground">操作系统</dt>
            <dd class="font-mono font-medium truncate">{{ overview.host.osName }} ({{ overview.host.osArch }})</dd>
          </div>
          <div class="flex justify-between gap-2 border-b border-border/50 pb-2">
            <dt class="text-muted-foreground">Java / PID</dt>
            <dd class="font-mono font-medium">{{ overview.jvm.javaVersion }} · PID {{ overview.jvm.pid }}</dd>
          </div>
          <div class="flex justify-between gap-2 border-b border-border/50 pb-2">
            <dt class="text-muted-foreground">连续运行时长</dt>
            <dd class="font-medium tabular-nums">{{ formatDuration(Math.floor(overview.jvm.uptimeMs / 1000)) }}</dd>
          </div>
          <div class="flex justify-between gap-2 border-b border-border/50 pb-2">
            <dt class="text-muted-foreground">线程（当前 / 守护 / 峰值）</dt>
            <dd class="font-mono tabular-nums">{{ overview.jvm.threadCount }} / {{ overview.jvm.daemonThreadCount }} / {{ overview.jvm.peakThreadCount }}</dd>
          </div>
          <div class="flex justify-between gap-2 border-b border-border/50 pb-2">
            <dt class="text-muted-foreground">累计 GC 次数 / 耗时</dt>
            <dd class="font-mono tabular-nums">{{ overview.jvm.gcCount }} 次 · {{ overview.jvm.gcTimeMs }} ms</dd>
          </div>
        </dl>
      </section>

      <section class="rounded-xl border border-border bg-card overflow-hidden">
        <div class="border-b border-border px-5 py-3 text-sm font-semibold">磁盘分区占用</div>
        <div class="overflow-x-auto">
          <table class="w-full min-w-[780px] text-sm text-left">
            <thead class="text-muted-foreground bg-muted/50">
              <tr>
                <th class="px-4 py-2.5 font-medium whitespace-nowrap">挂载点</th>
                <th class="px-4 py-2.5 font-medium whitespace-nowrap w-[110px]">文件系统</th>
                <th class="px-4 py-2.5 font-medium whitespace-nowrap w-[120px]">总容量</th>
                <th class="px-4 py-2.5 font-medium whitespace-nowrap w-[120px]">已用</th>
                <th class="px-4 py-2.5 font-medium whitespace-nowrap w-[120px]">可用</th>
                <th class="px-4 py-2.5 font-medium whitespace-nowrap w-[160px]">使用率</th>
              </tr>
            </thead>
            <tbody>
              <tr v-for="(d, idx) in overview.disks" :key="`${d.mount}-${idx}`" class="border-t border-border hover:bg-muted/20">
                <td class="px-4 py-2.5 font-mono text-xs max-w-[280px] truncate" :title="d.mount">{{ d.mount }}</td>
                <td class="px-4 py-2.5 font-mono text-xs text-muted-foreground whitespace-nowrap">{{ d.type }}</td>
                <td class="px-4 py-2.5 text-xs tabular-nums whitespace-nowrap">{{ formatBytes(d.totalBytes) }}</td>
                <td class="px-4 py-2.5 text-xs tabular-nums whitespace-nowrap">{{ formatBytes(d.usedBytes) }}</td>
                <td class="px-4 py-2.5 text-xs tabular-nums whitespace-nowrap">{{ formatBytes(d.usableBytes) }}</td>
                <td class="px-4 py-2.5 whitespace-nowrap">
                  <div class="flex items-center gap-2">
                    <div class="h-1.5 flex-1 rounded-full bg-muted overflow-hidden">
                      <div class="h-full" :class="barColorClass(d.usagePercent)" :style="{ width: `${Math.min(100, d.usagePercent)}%` }" />
                    </div>
                    <span class="text-xs font-mono tabular-nums w-12 text-right" :class="textToneClass(d.usagePercent)">{{ d.usagePercent.toFixed(1) }}%</span>
                  </div>
                </td>
              </tr>
            </tbody>
          </table>
        </div>
      </section>
    </template>

    <!-- Tab 2: MySQL 监控 -->
    <template v-else-if="activeTab === 'mysql' && mysql">
      <p v-if="!mysql.available" role="alert" class="rounded-lg border border-destructive/30 bg-destructive/10 px-4 py-3 text-sm text-destructive">
        MySQL 监控采集失败：{{ mysql.error }}
      </p>
      <template v-else-if="mysql.status">
        <div class="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-4 gap-4">
          <section class="rounded-xl border border-border bg-card p-5">
            <p class="text-xs text-muted-foreground">MySQL 版本 / 运行时长</p>
            <p class="text-lg font-semibold font-mono mt-2 truncate">{{ mysql.status.version }}</p>
            <p class="text-xs text-muted-foreground mt-1.5 tabular-nums">{{ formatDuration(mysql.status.uptimeSeconds) }}</p>
          </section>
          <section class="rounded-xl border border-border bg-card p-5">
            <p class="text-xs text-muted-foreground">连接数（当前 / 上限）</p>
            <p class="text-2xl font-semibold mt-2 tabular-nums" :class="textToneClass(mysql.status.connectionUsagePercent)">
              {{ mysql.status.threadsConnected }} / {{ mysql.status.maxConnections }}
            </p>
            <p class="text-xs text-muted-foreground mt-1.5 tabular-nums">活跃执行线程：{{ mysql.status.threadsRunning }}</p>
          </section>
          <section class="rounded-xl border border-border bg-card p-5">
            <p class="text-xs text-muted-foreground">InnoDB Buffer Pool 命中率</p>
            <p class="text-2xl font-semibold mt-2 tabular-nums text-emerald-600 dark:text-emerald-400">
              {{ mysql.status.bufferPoolHitRatePercent.toFixed(2) }}%
            </p>
            <p class="text-xs text-muted-foreground mt-1.5 tabular-nums">
              池大小 {{ formatBytes(mysql.status.bufferPoolBytes) }} · 占用 {{ mysql.status.bufferPoolUsagePercent.toFixed(1) }}%
            </p>
          </section>
          <section class="rounded-xl border border-border bg-card p-5">
            <p class="text-xs text-muted-foreground">累计查询 / 慢查询</p>
            <p class="text-2xl font-semibold mt-2 tabular-nums">{{ mysql.status.questions.toLocaleString() }}</p>
            <p class="text-xs mt-1.5 tabular-nums" :class="mysql.status.slowQueries > 0 ? 'text-amber-600 dark:text-amber-400' : 'text-muted-foreground'">
              慢查询：{{ mysql.status.slowQueries.toLocaleString() }} 次
            </p>
          </section>
        </div>

        <section v-if="mysql.hikari" class="rounded-xl border border-border bg-card p-5">
          <h3 class="text-sm font-semibold mb-3">应用连接池状态（HikariCP · {{ mysql.hikari.poolName }}）</h3>
          <div class="grid grid-cols-2 sm:grid-cols-5 gap-3 text-xs">
            <div class="rounded-lg bg-muted/40 p-3">
              <p class="text-muted-foreground">活跃连接</p>
              <p class="text-lg font-semibold mt-1 tabular-nums text-primary">{{ mysql.hikari.activeConnections }}</p>
            </div>
            <div class="rounded-lg bg-muted/40 p-3">
              <p class="text-muted-foreground">空闲连接</p>
              <p class="text-lg font-semibold mt-1 tabular-nums">{{ mysql.hikari.idleConnections }}</p>
            </div>
            <div class="rounded-lg bg-muted/40 p-3">
              <p class="text-muted-foreground">当前总连接</p>
              <p class="text-lg font-semibold mt-1 tabular-nums">{{ mysql.hikari.totalConnections }}</p>
            </div>
            <div class="rounded-lg bg-muted/40 p-3">
              <p class="text-muted-foreground">池上限</p>
              <p class="text-lg font-semibold mt-1 tabular-nums">{{ mysql.hikari.maxPoolSize }}</p>
            </div>
            <div class="rounded-lg bg-muted/40 p-3">
              <p class="text-muted-foreground">等待线程</p>
              <p class="text-lg font-semibold mt-1 tabular-nums" :class="mysql.hikari.threadsAwaitingConnection > 0 ? 'text-destructive' : ''">
                {{ mysql.hikari.threadsAwaitingConnection }}
              </p>
            </div>
          </div>
        </section>

        <section class="rounded-xl border border-border bg-card overflow-hidden">
          <div class="border-b border-border px-5 py-3 text-sm font-semibold">库表空间占用排行（按总大小降序）</div>
          <div class="overflow-x-auto">
            <table class="w-full min-w-[760px] text-sm text-left">
              <thead class="text-muted-foreground bg-muted/50">
                <tr>
                  <th class="px-4 py-2.5 font-medium whitespace-nowrap">表名</th>
                  <th class="px-4 py-2.5 font-medium whitespace-nowrap w-[100px]">引擎</th>
                  <th class="px-4 py-2.5 font-medium whitespace-nowrap w-[120px]">估算行数</th>
                  <th class="px-4 py-2.5 font-medium whitespace-nowrap w-[120px]">数据大小</th>
                  <th class="px-4 py-2.5 font-medium whitespace-nowrap w-[120px]">索引大小</th>
                  <th class="px-4 py-2.5 font-medium whitespace-nowrap w-[120px]">总占用</th>
                </tr>
              </thead>
              <tbody>
                <tr v-for="t in mysql.tables" :key="t.tableName" class="border-t border-border hover:bg-muted/20">
                  <td class="px-4 py-2.5 font-mono text-xs font-medium">{{ t.tableName }}</td>
                  <td class="px-4 py-2.5 font-mono text-xs text-muted-foreground whitespace-nowrap">{{ t.engine }}</td>
                  <td class="px-4 py-2.5 text-xs tabular-nums whitespace-nowrap">{{ Number(t.tableRows || 0).toLocaleString() }}</td>
                  <td class="px-4 py-2.5 text-xs tabular-nums whitespace-nowrap">{{ formatBytes(Number(t.dataBytes || 0)) }}</td>
                  <td class="px-4 py-2.5 text-xs tabular-nums whitespace-nowrap">{{ formatBytes(Number(t.indexBytes || 0)) }}</td>
                  <td class="px-4 py-2.5 text-xs font-medium tabular-nums whitespace-nowrap">{{ formatBytes(Number(t.totalBytes || 0)) }}</td>
                </tr>
              </tbody>
            </table>
          </div>
          <DataPagination
            :page="mysqlPage"
            :page-size="mysqlPageSize"
            :total="mysql.tablesTotal"
            :loading="loading"
            @update:page="p => { mysqlPage = p; void loadMysql() }"
            @update:page-size="s => { mysqlPageSize = s; mysqlPage = 1; void loadMysql() }"
          />
        </section>
      </template>
    </template>

    <!-- Tab 3: Redis 监控 -->
    <template v-else-if="activeTab === 'redis' && redis">
      <p v-if="!redis.available" role="alert" class="rounded-lg border border-destructive/30 bg-destructive/10 px-4 py-3 text-sm text-destructive">
        Redis 当前不可用：{{ redis.error }}
      </p>
      <template v-else-if="redis.summary">
        <div class="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-4 gap-4">
          <section class="rounded-xl border border-border bg-card p-5">
            <p class="text-xs text-muted-foreground">Redis 版本 / 模式</p>
            <p class="text-xl font-semibold font-mono mt-2">{{ redis.summary.version }} · {{ redis.summary.mode }}</p>
            <p class="text-xs text-muted-foreground mt-1.5 tabular-nums">运行 {{ formatDuration(redis.summary.uptimeSeconds) }}</p>
          </section>
          <section class="rounded-xl border border-border bg-card p-5">
            <p class="text-xs text-muted-foreground">内存使用 / 峰值</p>
            <p class="text-2xl font-semibold mt-2 tabular-nums">{{ redis.summary.usedMemoryHuman }} / {{ redis.summary.usedMemoryPeakHuman }}</p>
            <p class="text-xs text-muted-foreground mt-1.5 tabular-nums">碎片率：{{ redis.summary.memFragmentationRatio }}</p>
          </section>
          <section class="rounded-xl border border-border bg-card p-5">
            <p class="text-xs text-muted-foreground">Key 总数 / 客户端连接</p>
            <p class="text-2xl font-semibold mt-2 tabular-nums">{{ redis.summary.totalKeys.toLocaleString() }} Keys</p>
            <p class="text-xs text-muted-foreground mt-1.5 tabular-nums">活跃客户端：{{ redis.summary.connectedClients }}</p>
          </section>
          <section class="rounded-xl border border-border bg-card p-5">
            <p class="text-xs text-muted-foreground">缓存命中率</p>
            <p class="text-2xl font-semibold mt-2 tabular-nums text-emerald-600 dark:text-emerald-400">
              {{ redis.summary.hitRatePercent.toFixed(2) }}%
            </p>
            <p class="text-xs text-muted-foreground mt-1.5 tabular-nums">
              命中 {{ redis.summary.keyspaceHits.toLocaleString() }} · 未命中 {{ redis.summary.keyspaceMisses.toLocaleString() }}
            </p>
          </section>
        </div>

        <section v-if="redis.commandStats.length" class="rounded-xl border border-border bg-card p-5">
          <h3 class="text-sm font-semibold mb-3">高频命令统计（Top 12）</h3>
          <div class="grid grid-cols-2 sm:grid-cols-3 lg:grid-cols-4 gap-2.5 text-xs">
            <div v-for="cmd in redis.commandStats" :key="cmd.command" class="rounded-lg border border-border bg-muted/20 px-3 py-2">
              <div class="flex items-center justify-between">
                <span class="font-mono font-semibold uppercase">{{ cmd.command }}</span>
                <span class="tabular-nums text-muted-foreground">{{ cmd.calls.toLocaleString() }} 次</span>
              </div>
              <p class="text-[11px] text-muted-foreground mt-0.5 tabular-nums">平均 {{ cmd.usecPerCall }} µs/次</p>
            </div>
          </div>
        </section>

        <section class="rounded-xl border border-border bg-card overflow-hidden">
          <div class="border-b border-border px-4 py-3 flex flex-wrap items-center justify-between gap-2">
            <span class="text-sm font-semibold">缓存键浏览（SCAN 非阻塞扫描，最多 200 条）</span>
            <form class="flex items-center gap-2" @submit.prevent="redisKeyPage = 1; loadRedis()">
              <div class="relative">
                <Search :size="14" class="pointer-events-none absolute left-2.5 top-1/2 -translate-y-1/2 text-muted-foreground" />
                <Input v-model="redisPattern" class="h-8 w-56 pl-8 text-xs font-mono" placeholder="匹配模式，如 * 或 verify:*" />
              </div>
              <Button type="submit" size="sm" variant="outline" class="h-8 px-3 text-xs">扫描</Button>
            </form>
          </div>
          <div class="overflow-x-auto">
            <table class="w-full min-w-[700px] text-sm text-left">
              <thead class="text-muted-foreground bg-muted/50">
                <tr>
                  <th class="px-4 py-2.5 font-medium whitespace-nowrap">Key</th>
                  <th class="px-4 py-2.5 font-medium whitespace-nowrap w-[100px]">类型</th>
                  <th class="px-4 py-2.5 font-medium whitespace-nowrap w-[140px]">剩余 TTL</th>
                  <th class="px-4 py-2.5 font-medium text-right whitespace-nowrap w-[100px]">操作</th>
                </tr>
              </thead>
              <tbody>
                <tr v-if="!redis.keys.length" class="border-t border-border">
                  <td colspan="4" class="px-4 py-8 text-center text-xs text-muted-foreground">当前匹配模式下无缓存键</td>
                </tr>
                <tr v-for="item in pagedRedisKeys" :key="item.key" class="border-t border-border hover:bg-muted/20">
                  <td class="px-4 py-2.5 font-mono text-xs max-w-[380px] truncate" :title="item.key">{{ item.key }}</td>
                  <td class="px-4 py-2.5 font-mono text-xs text-muted-foreground whitespace-nowrap">{{ item.type }}</td>
                  <td class="px-4 py-2.5 text-xs tabular-nums whitespace-nowrap">
                    {{ item.ttlSeconds < 0 ? '永不过期' : `${item.ttlSeconds} 秒` }}
                  </td>
                  <td class="px-4 py-2.5 text-right whitespace-nowrap">
                    <Button size="sm" variant="ghost" class="h-7 px-2 text-xs text-destructive" :disabled="busy" @click="deleteRedisKey(item.key)">
                      <Trash2 class="size-3.5" /> 删除
                    </Button>
                  </td>
                </tr>
              </tbody>
            </table>
          </div>
          <DataPagination
            :page="redisKeyPage"
            :page-size="redisKeyPageSize"
            :total="redis.keys.length"
            :loading="loading"
            @update:page="p => { redisKeyPage = p }"
            @update:page-size="s => { redisKeyPageSize = s; redisKeyPage = 1 }"
          />
        </section>
      </template>
    </template>

    <!-- Tab 4: 服务端缓存治理 -->
    <template v-else-if="activeTab === 'caches' && caches">
      <section class="rounded-xl border border-border bg-card overflow-hidden">
        <div class="border-b border-border px-5 py-3 flex flex-wrap items-center justify-between gap-2">
          <div>
            <h3 class="text-sm font-semibold">服务端本地磁盘缓存目录</h3>
            <p class="text-xs text-muted-foreground mt-0.5">
              合计 {{ caches.totalFiles.toLocaleString() }} 个文件 · 共占 {{ formatBytes(caches.totalBytes) }}，含上传分片和打包临时文件，各类上限独立计算。
            </p>
          </div>
          <Button size="sm" variant="destructive" :disabled="busy" @click="cleanupCache('all', '全部磁盘缓存')">
            <Trash2 class="size-3.5" /> 一键清理全部缓存
          </Button>
        </div>
        <div class="overflow-x-auto">
          <table class="w-full min-w-[820px] text-sm text-left">
            <thead class="text-muted-foreground bg-muted/50">
              <tr>
                <th class="px-4 py-2.5 font-medium whitespace-nowrap w-[200px]">缓存类别</th>
                <th class="px-4 py-2.5 font-medium whitespace-nowrap">说明与目录路径</th>
                <th class="px-4 py-2.5 font-medium whitespace-nowrap w-[110px]">文件数</th>
                <th class="px-4 py-2.5 font-medium whitespace-nowrap w-[160px]">占用 / 上限</th>
                <th class="px-4 py-2.5 font-medium text-right whitespace-nowrap w-[110px]">操作</th>
              </tr>
            </thead>
            <tbody>
              <tr v-for="dir in caches.directories" :key="dir.key" class="border-t border-border hover:bg-muted/20">
                <td class="px-4 py-3 font-medium whitespace-nowrap">{{ dir.label }}</td>
                <td class="px-4 py-3 max-w-[340px]">
                  <p class="text-xs text-foreground">{{ dir.description }}</p>
                  <p class="text-[11px] font-mono text-muted-foreground truncate mt-0.5" :title="dir.path">{{ dir.path }}</p>
                </td>
                <td class="px-4 py-3 text-xs tabular-nums whitespace-nowrap">{{ dir.fileCount.toLocaleString() }}</td>
                <td class="px-4 py-3 text-xs tabular-nums whitespace-nowrap">
                  {{ formatBytes(dir.totalBytes) }}
                  <span v-if="dir.maxBytes > 0" class="text-muted-foreground"> / {{ formatBytes(dir.maxBytes) }}</span>
                <span v-if="dir.maxBytes > 0 && dir.totalBytes > dir.maxBytes" class="block text-destructive">超出 {{ formatBytes(dir.totalBytes - dir.maxBytes) }}</span>
                </td>
                <td class="px-4 py-3 text-right whitespace-nowrap">
                  <Button size="sm" variant="outline" class="h-7 px-2.5 text-xs" :disabled="busy" @click="cleanupCache(dir.key, dir.label)">
                    <Trash2 class="size-3.5" /> 清理
                  </Button>
                </td>
              </tr>
            </tbody>
          </table>
        </div>
      </section>

      <form class="rounded-xl border border-border bg-card p-5 space-y-4" @input="policyDirty = true" @submit.prevent="saveCachePolicy">
        <div class="flex flex-wrap items-center justify-between gap-2 border-b border-border pb-3">
          <div>
            <h3 class="text-sm font-semibold">服务器缓存限额与过期清理</h3>
            <p class="text-xs text-muted-foreground mt-0.5">
              保存时立即清理超额缓存，后续写入按分类限额回收。转码中的文件可能临时超额，每分钟复查。
              <template v-if="policyForm.lastRunAt">
                上次清理：{{ new Date(policyForm.lastRunAt).toLocaleString('zh-CN') }}
              </template>
            </p>
          </div>
          <Button type="submit" size="sm" :disabled="busy">
            <Save class="size-3.5" /> 保存清理策略
          </Button>
        </div>

        <div class="grid grid-cols-1 md:grid-cols-2 gap-4">
          <div class="flex items-center justify-between gap-3 rounded-lg border border-border p-3.5 text-sm">
            <div>
              <p class="font-medium">启用每日定时缓存清理</p>
              <p class="text-xs text-muted-foreground">每天凌晨 04:00 回收过期文件，关闭后仍执行容量限制</p>
            </div>
            <Switch :model-value="policyForm.enabled" :disabled="busy" @update:model-value="v => { policyDirty = true; policyForm.enabled = v }" />
          </div>

          <div class="flex items-center justify-between gap-3 rounded-lg border border-border p-3.5 text-sm">
            <div>
              <p class="font-medium">定时清理无引用物理孤儿对象</p>
              <p class="text-xs text-muted-foreground">凌晨清理缓存时同步回收超过 60 分钟宽限期的孤儿存储对象</p>
            </div>
            <Switch :model-value="policyForm.autoGcOrphans" :disabled="busy" @update:model-value="v => { policyDirty = true; policyForm.autoGcOrphans = v }" />
          </div>
        </div>

        <div class="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-4 gap-4">
          <label class="block space-y-1 text-xs">
            <span class="font-medium">缩略图缓存上限（MB）</span>
            <Input v-model.number="policyForm.thumbsMaxMb" type="number" min="128" max="51200" :disabled="busy" />
          </label>
          <label class="block space-y-1 text-xs">
            <span class="font-medium">派生预览缓存上限（MB）</span>
            <Input v-model.number="policyForm.previewsMaxMb" type="number" min="128" max="102400" :disabled="busy" />
          </label>
          <label class="block space-y-1 text-xs">
            <span class="font-medium">远端物化缓存上限（MB）</span>
            <Input v-model.number="policyForm.storageCacheMaxMb" type="number" min="128" max="51200" :disabled="busy" />
          </label>
          <label class="block space-y-1 text-xs">
            <span class="font-medium">缓存最长保留天数（天）</span>
            <Input v-model.number="policyForm.maxAgeDays" type="number" min="1" max="365" :disabled="busy" />
          </label>
        </div>
      </form>
    </template>
  </div>
</template>
