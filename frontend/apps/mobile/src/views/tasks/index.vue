<script setup lang="ts">
import { ref } from 'vue'
import { RefreshCw, RotateCcw } from '@lucide/vue'
import {
  activeUploadItems,
  clearFinishedUploadTasks,
  completedUploadItems,
  pauseAllUploadTasks,
  pausedOrFailedUploadItems,
  retryAllUploadTasks,
} from '@/stores/uploads'
import { MobileShell } from '@/components/common'
import TransferTasksPanel from '@/components/drive/TransferTasksPanel.vue'

const panelRef = ref<InstanceType<typeof TransferTasksPanel> | null>(null)
</script>

<template>
  <MobileShell title="传输任务" fallback-path="/home">
    <template #right>
      <button
        v-if="panelRef?.activeTab === 'active' && activeUploadItems.length > 0"
        type="button"
        class="rounded-lg px-2 py-1 text-xs font-medium text-primary active:bg-accent"
        @click="pauseAllUploadTasks"
      >
        全部暂停
      </button>
      <button
        v-else-if="panelRef?.activeTab === 'paused' && pausedOrFailedUploadItems.length > 0"
        type="button"
        class="m-icon-action text-primary active:bg-accent"
        aria-label="全部重试"
        title="一键全部重试"
        @click="retryAllUploadTasks"
      >
        <RotateCcw :size="16" />
      </button>
      <button
        v-else-if="panelRef?.activeTab === 'completed' && completedUploadItems.length > 0"
        type="button"
        class="rounded-lg px-2 py-1 text-xs font-medium text-muted-foreground active:bg-accent"
        @click="clearFinishedUploadTasks"
      >
        清理记录
      </button>
      <button
        v-else-if="panelRef?.activeTab === 'server'"
        type="button"
        class="m-icon-action text-foreground active:bg-accent"
        aria-label="刷新"
        @click="panelRef?.loadServerSessions()"
      >
        <RefreshCw :size="16" :class="panelRef?.serverLoading ? 'animate-spin' : ''" />
      </button>
    </template>

    <TransferTasksPanel ref="panelRef" />
  </MobileShell>
</template>
