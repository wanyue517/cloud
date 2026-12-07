<script setup lang="ts">
import { computed, onMounted, ref } from 'vue'
import { isTrackedPrivateSpace } from '@repo/session/private-session'
import { spacesState } from '@/stores/spaces'
import IosButton from '@/components/ios/IosButton.vue'
import { showConfirmDialog, showToast } from '@/lib/feedback'
import { Columns2, Download, Pause, Play, RefreshCw, RotateCcw, Trash2, Upload, X } from '@lucide/vue'
import { normalizeErrorMessage } from '@repo/drive-core/errors'
import { formatBytes, formatDateTime, formatTransferEta, formatTransferSpeed } from '@repo/drive-core/format'
import { statusLabel, type UploadQueueItem } from '@repo/drive-core/upload-queue'
import { mobileDriveApi, type UploadSession } from '@/api/drive'
import {
  activeDownloadItems,
  cancelDownloadTask,
  clearFinishedDownloadTasks,
  downloadState,
  isNativeDownloadQueueEnabled,
  retryDownloadTask,
} from '@/stores/downloads'
import {
  activeUploadItems,
  cancelUploadTask,
  clearFinishedUploadTasks,
  completedUploadItems,
  conflictUploadItems,
  isUploadConflictTask,
  pauseAllUploadTasks,
  pausedOrFailedUploadItems,
  pauseUploadTask,
  resolveUploadConflict,
  resumeOfflinePausedTasks,
  resumeUploadTask,
  retryAllUploadTasks,
  uploadState,
  type UploadConflictDecision,
} from '@/stores/uploads'
import { DirectoryLoading, EmptyState, ErrorState, PullRefresh } from '@/components/common'
import UploadConflictCompareSheet from '@/components/drive/UploadConflictCompareSheet.vue'

export type TaskTab = 'active' | 'completed' | 'paused' | 'server'

const props = withDefaults(
  defineProps<{
    /** Compact drawer mode removes extra bottom tab padding and renders inline action toolbar */
    compact?: boolean
  }>(),
  {
    compact: false,
  },
)

function safeTaskName(item: { spaceId: string; name: string }) {
  return isTrackedPrivateSpace(item.spaceId) || spacesState.all.some(s => s.id === item.spaceId && s.kind === 'PRIVATE')
    ? '私密上传任务'
    : item.name
}

const transferDirection = ref<'upload' | 'download'>('upload')
const showDownloadTab = isNativeDownloadQueueEnabled()
const activeTab = ref<TaskTab>('active')
const compareSheetOpen = ref(false)
const compareTarget = ref<UploadQueueItem | null>(null)

function openCompare(item: UploadQueueItem) {
  compareTarget.value = item
  compareSheetOpen.value = true
}

function handleConflictDecision(payload: { decision: UploadConflictDecision; applyToAll: boolean }) {
  if (!compareTarget.value) return
  void resolveUploadConflict(compareTarget.value.id, payload.decision, payload.applyToAll)
}

const serverSessions = ref<UploadSession[]>([])
const serverLoading = ref(false)
const serverRefreshing = ref(false)
const serverError = ref('')
const cancellingId = ref('')

const tabs = computed<{ key: TaskTab; label: string; count: number }[]>(() => [
  { key: 'active', label: '进行中', count: activeUploadItems.value.length },
  { key: 'completed', label: '已完成', count: completedUploadItems.value.length },
  { key: 'paused', label: '暂停/失败', count: pausedOrFailedUploadItems.value.length },
  { key: 'server', label: '服务端', count: serverSessions.value.length },
])

async function loadServerSessions() {
  if (!serverRefreshing.value) serverLoading.value = true
  serverError.value = ''
  try {
    serverSessions.value = await mobileDriveApi.listUploads()
  } catch (err) {
    serverError.value = normalizeErrorMessage(err, '加载服务端上传记录失败')
  } finally {
    serverLoading.value = false
    serverRefreshing.value = false
  }
}

onMounted(() => {
  void loadServerSessions()
})

async function onRefreshServer() {
  serverRefreshing.value = true
  await loadServerSessions()
}

async function cancelServerSession(session: UploadSession) {
  try {
    await showConfirmDialog({
      title: '清理未完成上传',
      message: `确定取消「${safeTaskName(session)}」的服务端断点记录并释放临时分片吗？`,
      confirmButtonText: '确认清理',
      confirmButtonColor: 'var(--destructive)',
    })
  } catch {
    return
  }

  cancellingId.value = session.id
  try {
    await mobileDriveApi.cancelUploadSession(session.id)
    showToast('已清理服务端上传会话')
    await loadServerSessions()
  } catch (err) {
    showToast(normalizeErrorMessage(err, '清理失败'))
  } finally {
    cancellingId.value = ''
  }
}

// SVG circular progress ring geometry (radius = 15, circumference ≈ 94.2478)
const RING_RADIUS = 15
const RING_CIRCUMFERENCE = 2 * Math.PI * RING_RADIUS

function ringDashOffset(percent: number): number {
  const clamped = Math.max(0, Math.min(100, Math.round(percent || 0)))
  return RING_CIRCUMFERENCE * (1 - clamped / 100)
}

const sessionLabels: Record<string, string> = {
  UPLOADING: '上传中', QUEUED: '等待合并', PROCESSING: '合并校验中',
  FAILED: '处理失败', COMPLETED: '已完成', CANCELLED: '已取消', EXPIRED: '已过期',
}

function sessionBadgeClass(status: string): string {
  switch (status) {
    case 'COMPLETED':
      return 'bg-emerald-500/10 text-emerald-600 dark:text-emerald-400'
    case 'UPLOADING':
    case 'QUEUED':
    case 'PROCESSING':
      return 'bg-primary/10 text-primary'
    case 'FAILED':
      return 'bg-destructive/10 text-destructive'
    case 'EXPIRED':
      return 'bg-amber-500/10 text-amber-600 dark:text-amber-400'
    default:
      return 'bg-muted text-muted-foreground'
  }
}

function formatSpeedEtaLine(speedBps?: number, etaSeconds?: number | null): string {
  const speed = formatTransferSpeed(speedBps)
  if (!speed) return ''
  const eta = formatTransferEta(etaSeconds)
  return eta ? `${speed} · 剩余 ${eta}` : speed
}

defineExpose({
  transferDirection,
  activeTab,
  serverLoading,
  loadServerSessions,
  pauseAllUploadTasks,
  retryAllUploadTasks,
  clearFinishedUploadTasks,
  clearFinishedDownloadTasks,
})
</script>

<template>
  <div class="flex-1 min-h-0 flex flex-col">
    <!-- App 端顶层切换：上传 / 下载 -->
    <div v-if="showDownloadTab" :class="props.compact ? 'pb-2' : 'bg-background px-3 pt-2'">
      <div class="grid grid-cols-2 gap-1 rounded-xl bg-muted/80 p-1">
        <button
          type="button"
          class="mobile-option-control inline-flex items-center justify-center gap-1.5 rounded-lg text-xs font-medium transition-colors"
          :class="transferDirection === 'upload' ? 'bg-background text-foreground shadow-xs' : 'text-muted-foreground'"
          @click="transferDirection = 'upload'"
        >
          <Upload :size="13" />
          <span>上传</span>
          <span v-if="activeUploadItems.length > 0" class="tabular-nums text-[11px] opacity-80">({{ activeUploadItems.length }})</span>
        </button>
        <button
          type="button"
          class="mobile-option-control inline-flex items-center justify-center gap-1.5 rounded-lg text-xs font-medium transition-colors"
          :class="transferDirection === 'download' ? 'bg-background text-foreground shadow-xs' : 'text-muted-foreground'"
          @click="transferDirection = 'download'"
        >
          <Download :size="13" />
          <span>下载</span>
          <span v-if="activeDownloadItems.length > 0" class="tabular-nums text-[11px] opacity-80">({{ activeDownloadItems.length }})</span>
        </button>
      </div>
    </div>

    <!-- 下载任务列表（仅 App 端展示） -->
    <template v-if="showDownloadTab && transferDirection === 'download'">
      <div class="flex items-center justify-between px-4 py-2 text-xs text-muted-foreground border-b border-border/60">
        <span>共 {{ downloadState.items.length }} 项下载任务（图片/视频默认保存到系统相册）</span>
        <button
          v-if="downloadState.items.some(i => i.status === 'completed' || i.status === 'error' || i.status === 'cancelled')"
          type="button"
          class="text-primary font-medium active:opacity-70"
          @click="clearFinishedDownloadTasks"
        >
          清理记录
        </button>
      </div>
      <div class="flex-1" :class="props.compact ? 'pb-4 pt-2' : 'm-page py-2 pb-16'">
        <EmptyState
          v-if="downloadState.items.length === 0"
          title="暂无下载任务"
          description="在文件列表或预览页点击下载/保存到相册即可在此查看实时进度"
        />
        <div v-else class="m-record-list">
          <div
            v-for="item in downloadState.items"
            :key="item.id"
            class="m-record flex items-center justify-between gap-3"
          >
            <div class="min-w-0 flex-1">
              <div class="flex items-center gap-1.5 min-w-0">
                <p class="m-record-title truncate text-foreground">{{ safeTaskName(item) }}</p>
                <span class="shrink-0 rounded-full bg-muted px-1.5 py-0.5 text-[10px] font-medium text-muted-foreground">
                  {{ item.target === 'photos' ? '相册' : '文件' }}
                </span>
              </div>
              <p class="text-xs leading-snug text-muted-foreground mt-0.5 tabular-nums whitespace-normal break-words">
                <template v-if="item.size > 0">{{ formatBytes(item.size) }} · </template>{{ item.message }}
                <template v-if="item.status === 'downloading' && formatSpeedEtaLine(item.speedBps, item.etaSeconds)">
                  · {{ formatSpeedEtaLine(item.speedBps, item.etaSeconds) }}
                </template>
              </p>
            </div>
            <div class="flex shrink-0 items-center gap-1">
              <div
                v-if="item.status === 'downloading' || item.status === 'saving'"
                class="relative flex h-9 w-9 shrink-0 items-center justify-center"
                :aria-label="`进度 ${item.percent}%`"
              >
                <svg class="h-9 w-9 -rotate-90" viewBox="0 0 36 36" aria-hidden="true">
                  <circle cx="18" cy="18" :r="RING_RADIUS" fill="none" stroke="currentColor" stroke-width="2.6" class="text-muted" />
                  <circle
                    cx="18"
                    cy="18"
                    :r="RING_RADIUS"
                    fill="none"
                    stroke="currentColor"
                    stroke-width="2.6"
                    stroke-linecap="round"
                    class="text-primary transition-[stroke-dashoffset] duration-150"
                    :stroke-dasharray="RING_CIRCUMFERENCE"
                    :stroke-dashoffset="ringDashOffset(item.percent)"
                  />
                </svg>
                <span class="absolute text-[10px] font-semibold tabular-nums text-foreground">{{ item.percent }}%</span>
              </div>
              <button
                v-if="item.status === 'downloading'"
                type="button"
                class="m-icon-action text-destructive"
                aria-label="取消下载"
                @click="cancelDownloadTask(item.id)"
              >
                <X :size="16" />
              </button>
              <button
                v-else-if="item.status === 'error' || item.status === 'cancelled'"
                type="button"
                class="m-icon-action text-primary"
                aria-label="重新下载"
                @click="retryDownloadTask(item.id)"
              >
                <RotateCcw :size="16" />
              </button>
            </div>
          </div>
        </div>
      </div>
    </template>

    <template v-else>
    <!-- 顶部 Segmented Tab -->
    <div :class="props.compact ? 'pb-2.5' : 'border-b border-border bg-background px-3 py-2'">
      <div class="m-segmented grid grid-cols-4 gap-1 rounded-xl bg-muted p-1">
        <button
          v-for="tab in tabs"
          :key="tab.key"
          :aria-pressed="activeTab === tab.key"
          type="button"
          class="mobile-option-control rounded-lg text-xs font-medium transition-colors"
          :class="
            activeTab === tab.key
              ? 'bg-background text-foreground shadow-xs'
              : 'text-muted-foreground'
          "
          @click="activeTab = tab.key"
        >
          {{ tab.label }}
          <span v-if="tab.count > 0" class="ml-0.5 text-[11px] opacity-80">({{ tab.count }})</span>
        </button>
      </div>

      <!-- 抽屉模式下的快捷操作条 -->
      <div v-if="props.compact" class="mt-2 flex items-center justify-end gap-2">
        <button
          v-if="activeTab === 'active' && activeUploadItems.length > 0"
          type="button"
          class="rounded-lg px-2 py-1 text-xs font-medium text-primary active:bg-accent"
          @click="pauseAllUploadTasks"
        >
          全部暂停
        </button>
        <button
          v-else-if="activeTab === 'paused' && pausedOrFailedUploadItems.length > 0"
          type="button"
          class="inline-flex items-center gap-1 rounded-lg px-2 py-1 text-xs font-medium text-primary active:bg-accent"
          @click="retryAllUploadTasks"
        >
          <RotateCcw :size="13" />
          <span>全部重试</span>
        </button>
        <button
          v-else-if="activeTab === 'completed' && completedUploadItems.length > 0"
          type="button"
          class="rounded-lg px-2 py-1 text-xs font-medium text-muted-foreground active:bg-accent"
          @click="clearFinishedUploadTasks"
        >
          清理记录
        </button>
        <button
          v-else-if="activeTab === 'server'"
          type="button"
          class="inline-flex items-center gap-1 rounded-lg px-2 py-1 text-xs font-medium text-muted-foreground active:bg-accent"
          @click="loadServerSessions"
        >
          <RefreshCw :size="13" :class="serverLoading ? 'animate-spin' : ''" />
          <span>刷新</span>
        </button>
      </div>
    </div>

    <!-- 离线暂停一键续传提示条 -->
    <div
      v-if="activeTab === 'paused' && uploadState.offlinePausedIds.length > 0"
      class="flex items-center justify-between gap-2 bg-primary/10 px-4 py-2 text-xs text-primary border-b border-primary/20 rounded-xl mb-2"
    >
      <span>有 {{ uploadState.offlinePausedIds.length }} 个任务因断网暂停</span>
      <IosButton size="mini" round type="primary" @click="resumeOfflinePausedTasks">
        一键续传
      </IosButton>
    </div>

    <!-- 进行中 Tab：右侧环形进度 + 暂停/取消 -->
    <div v-if="activeTab === 'active'" class="flex-1" :class="props.compact ? 'pb-4' : 'm-page py-2 pb-16'">
      <EmptyState
        v-if="activeUploadItems.length === 0"
        title="没有进行中的任务"
        description="在文件页面点击右下角「+」即可上传文件、拍照或录音"
      />
      <div v-else class="m-record-list">
        <div
          v-for="item in activeUploadItems"
          :key="item.id"
          class="m-record flex items-center justify-between gap-3"
        >
          <div class="min-w-0 flex-1">
            <p class="m-record-title truncate text-foreground">{{ safeTaskName(item) }}</p>
            <p class="text-xs leading-snug text-muted-foreground mt-0.5 tabular-nums whitespace-normal break-words">
              <template v-if="item.file.size > 0">{{ formatBytes(item.file.size) }} · </template>{{ statusLabel(item.status, item.message) }}
              <template v-if="item.status === 'uploading' && formatSpeedEtaLine(item.speedBps, item.etaSeconds)">
                · {{ formatSpeedEtaLine(item.speedBps, item.etaSeconds) }}
              </template>
            </p>
          </div>
          <div class="flex shrink-0 items-center gap-1">
            <!-- 环形进度指示器（中间显示百分比） -->
            <div class="relative flex h-9 w-9 shrink-0 items-center justify-center" :aria-label="`进度 ${item.percent}%`">
              <svg class="h-9 w-9 -rotate-90" viewBox="0 0 36 36" aria-hidden="true">
                <circle
                  cx="18"
                  cy="18"
                  :r="RING_RADIUS"
                  fill="none"
                  stroke="currentColor"
                  stroke-width="2.6"
                  class="text-muted"
                />
                <circle
                  cx="18"
                  cy="18"
                  :r="RING_RADIUS"
                  fill="none"
                  stroke="currentColor"
                  stroke-width="2.6"
                  stroke-linecap="round"
                  class="text-primary transition-[stroke-dashoffset] duration-150"
                  :stroke-dasharray="RING_CIRCUMFERENCE"
                  :stroke-dashoffset="ringDashOffset(item.percent)"
                />
              </svg>
              <span class="absolute text-[9px] font-semibold tabular-nums leading-none text-primary">
                {{ Math.round(item.percent) }}%
              </span>
            </div>
            <button
              type="button"
              class="m-icon-action m-icon-action-plain text-foreground active:bg-accent"
              aria-label="暂停"
              @click="pauseUploadTask(item.id)"
            >
              <Pause :size="15" />
            </button>
            <button
              type="button"
              class="m-icon-action m-icon-action-plain text-destructive active:bg-destructive/10"
              aria-label="取消"
              @click="cancelUploadTask(item.id)"
            >
              <X :size="15" />
            </button>
          </div>
        </div>
      </div>
    </div>

    <!-- 已完成 Tab：简洁单行状态卡片 -->
    <div v-else-if="activeTab === 'completed'" class="flex-1" :class="props.compact ? 'pb-4' : 'm-page py-2 pb-16'">
      <EmptyState
        v-if="completedUploadItems.length === 0"
        title="暂无已完成记录"
        description="本次会话完成或取消的上传任务会显示在这里"
      />
      <div v-else class="m-record-list">
        <div
          v-for="item in completedUploadItems"
          :key="item.id"
          class="m-record flex items-center justify-between gap-3"
        >
          <div class="min-w-0 flex-1">
            <p class="m-record-title truncate text-foreground">{{ safeTaskName(item) }}</p>
            <p class="text-xs leading-snug text-muted-foreground mt-0.5 tabular-nums whitespace-normal break-words">
              <template v-if="item.file.size > 0">{{ formatBytes(item.file.size) }} · </template>{{ statusLabel(item.status, item.message) }}
              <template v-if="item.status === 'uploading' && formatSpeedEtaLine(item.speedBps, item.etaSeconds)">
                · {{ formatSpeedEtaLine(item.speedBps, item.etaSeconds) }}
              </template>
            </p>
          </div>
          <span
            class="rounded-full px-2.5 py-0.5 text-xs font-medium shrink-0"
            :class="
              item.status === 'completed'
                ? 'bg-emerald-500/10 text-emerald-600 dark:text-emerald-400'
                : 'bg-muted text-muted-foreground'
            "
          >
            {{ item.status === 'completed' ? '已完成' : '已取消' }}
          </span>
        </div>
      </div>
    </div>

    <!-- 失败与暂停 Tab：原因 + 右侧环形断点进度(>0%) + 补救操作 -->
    <div v-else-if="activeTab === 'paused'" class="flex-1" :class="props.compact ? 'pb-4' : 'm-page py-2 pb-16'">
      <EmptyState
        v-if="pausedOrFailedUploadItems.length === 0"
        title="没有暂停或失败的任务"
        description="断网或手动暂停的任务支持从断点无缝续传"
      />
      <div v-else class="m-record-list">
        <div
          v-for="item in pausedOrFailedUploadItems"
          :key="item.id"
          class="m-record flex items-center justify-between gap-3"
        >
          <div class="min-w-0 flex-1">
            <p class="m-record-title truncate text-foreground">{{ safeTaskName(item) }}</p>
            <p
              class="text-xs leading-snug mt-0.5 whitespace-normal break-words"
              :class="item.status === 'error' ? 'text-destructive' : 'text-muted-foreground'"
            >
              <template v-if="item.file.size > 0">{{ formatBytes(item.file.size) }} · </template>{{ statusLabel(item.status, item.message) }}
            </p>
          </div>
          <div class="flex shrink-0 items-center gap-1">
            <div
              v-if="item.percent > 0"
              class="relative flex h-9 w-9 shrink-0 items-center justify-center"
              :aria-label="`已传 ${item.percent}%`"
            >
              <svg class="h-9 w-9 -rotate-90" viewBox="0 0 36 36" aria-hidden="true">
                <circle
                  cx="18"
                  cy="18"
                  :r="RING_RADIUS"
                  fill="none"
                  stroke="currentColor"
                  stroke-width="2.6"
                  class="text-muted"
                />
                <circle
                  cx="18"
                  cy="18"
                  :r="RING_RADIUS"
                  fill="none"
                  stroke="currentColor"
                  stroke-width="2.6"
                  stroke-linecap="round"
                  :class="item.status === 'error' ? 'text-destructive' : 'text-amber-500'"
                  :stroke-dasharray="RING_CIRCUMFERENCE"
                  :stroke-dashoffset="ringDashOffset(item.percent)"
                />
              </svg>
              <span
                class="absolute text-[9px] font-semibold tabular-nums leading-none"
                :class="item.status === 'error' ? 'text-destructive' : 'text-amber-600 dark:text-amber-400'"
              >
                {{ Math.round(item.percent) }}%
              </span>
            </div>
            <button
              v-if="isUploadConflictTask(item)"
              type="button"
              class="inline-flex items-center gap-1 rounded-lg bg-primary/10 px-2.5 py-1.5 text-xs font-medium text-primary active:bg-primary/20"
              aria-label="比对同名文件"
              @click="openCompare(item)"
            >
              <Columns2 :size="14" />
              <span>比对</span>
            </button>
            <button
              type="button"
              class="m-icon-action m-icon-action-plain text-primary active:bg-primary/10"
              :aria-label="item.status === 'error' ? '重试' : '继续'"
              @click="resumeUploadTask(item.id)"
            >
              <RotateCcw v-if="item.status === 'error'" :size="15" />
              <Play v-else :size="15" />
            </button>
            <button
              type="button"
              class="m-icon-action m-icon-action-plain text-destructive active:bg-destructive/10"
              aria-label="取消"
              @click="cancelUploadTask(item.id)"
            >
              <X :size="15" />
            </button>
          </div>
        </div>
      </div>
    </div>

    <!-- 服务端记录 Tab：无底部进度条，清晰展示状态胶囊、未完成分片与过期时间、清理按钮 -->
    <PullRefresh v-else v-model="serverRefreshing" @refresh="onRefreshServer">
      <DirectoryLoading v-if="serverLoading" label="正在加载任务" />
      <ErrorState v-else-if="serverError" :message="serverError" @retry="loadServerSessions" />
      <EmptyState
        v-else-if="serverSessions.length === 0"
        title="服务端无上传会话记录"
        description="大文件分片上传的断点会话会显示在这里"
      />
      <div v-else class="m-record-list" :class="props.compact ? 'pb-4' : 'm-page pb-16'">
        <div
          v-for="session in serverSessions"
          :key="session.id"
          class="m-record flex items-center justify-between gap-3"
        >
          <div class="min-w-0 flex-1">
            <p class="m-record-title truncate text-foreground">{{ safeTaskName(session) }}</p>
            <p class="text-xs leading-snug text-muted-foreground mt-0.5 whitespace-normal break-words">
              {{ formatBytes(session.size) }}<template v-if="session.status !== 'COMPLETED'"> · 分片 {{ session.received?.length ?? 0 }}/{{ session.chunkCount }}</template>
            </p>
            <p
              v-if="session.expiresAt && session.status !== 'COMPLETED' && session.status !== 'CANCELLED'"
              class="text-xs leading-snug text-muted-foreground mt-0.5 whitespace-normal break-words"
            >
              过期时间：{{ formatDateTime(session.expiresAt) }}
            </p>
          </div>
          <div class="flex shrink-0 items-center gap-1.5">
            <span
              class="rounded-full px-2.5 py-0.5 text-xs font-medium shrink-0"
              :class="sessionBadgeClass(session.status)"
            >
              {{ sessionLabels[session.status] || session.status }}
            </span>
            <button
              v-if="session.status !== 'COMPLETED' && session.status !== 'CANCELLED'"
              type="button"
              class="m-icon-action m-icon-action-plain text-destructive active:bg-destructive/10 shrink-0"
              aria-label="清理会话"
              :disabled="cancellingId === session.id"
              @click="cancelServerSession(session)"
            >
              <Trash2 :size="15" />
            </button>
          </div>
        </div>
      </div>
    </PullRefresh>
    </template>
  </div>

  <UploadConflictCompareSheet
    v-model:show="compareSheetOpen"
    :task="compareTarget"
    :total-conflicts="conflictUploadItems.length"
    @decide="handleConflictDecision"
  />
</template>
