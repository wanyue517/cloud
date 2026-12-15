<script setup lang="ts">
import { computed, onBeforeUnmount, ref, watch } from 'vue'
import { File as FileIcon, Folder, Loader2 } from '@lucide/vue'
import type { UploadQueueItem } from '@repo/drive-core/upload-queue'
import { formatBytes, formatDateTime } from '@repo/drive-core/format'
import BottomSheet from '@/components/common/BottomSheet.vue'
import IosButton from '@/components/ios/IosButton.vue'
import { mobileDriveApi, type DriveNode } from '@/api/drive'
import {
  previewLocalUploadTask,
  type UploadConflictDecision,
} from '@/stores/uploads'

const props = defineProps<{
  show: boolean
  task: UploadQueueItem | null
  totalConflicts: number
}>()

const emit = defineEmits<{
  'update:show': [value: boolean]
  decide: [payload: { decision: UploadConflictDecision; applyToAll: boolean }]
}>()

const loadingRemote = ref(false)
const remoteNode = ref<DriveNode | null>(null)
const remoteThumbUrl = ref('')
const remoteError = ref('')

const loadingLocal = ref(false)
const localPreviewUrl = ref('')
let localShouldRevoke = false

const applyToAll = ref(false)
const busy = ref(false)
let loadSeq = 0

function cleanupUrls() {
  if (remoteThumbUrl.value) {
    URL.revokeObjectURL(remoteThumbUrl.value)
    remoteThumbUrl.value = ''
  }
  if (localPreviewUrl.value && localShouldRevoke) {
    URL.revokeObjectURL(localPreviewUrl.value)
  }
  localPreviewUrl.value = ''
  localShouldRevoke = false
}

const isRemoteFolder = computed(() => remoteNode.value?.nodeType === 'FOLDER')

async function loadComparison(task: UploadQueueItem) {
  const seq = ++loadSeq
  cleanupUrls()
  remoteNode.value = null
  remoteError.value = ''
  applyToAll.value = false
  loadingRemote.value = true
  loadingLocal.value = true

  // 1. Load local preview in parallel
  void previewLocalUploadTask(task)
    .then(res => {
      if (seq !== loadSeq) {
        if (res.revoke && res.url) URL.revokeObjectURL(res.url)
        return
      }
      localPreviewUrl.value = res.url
      localShouldRevoke = res.revoke
    })
    .catch(() => {})
    .finally(() => {
      if (seq === loadSeq) loadingLocal.value = false
    })

  // 2. Find existing cloud node with exact name in (spaceId, parentId)
  try {
    const page = await mobileDriveApi.nodes(task.spaceId, {
      parentId: task.parentId,
      query: task.name,
      page: 1,
      pageSize: 50,
    })
    if (seq !== loadSeq) return
    const exact = page.items.find(n => n.name === task.name) ?? null
    remoteNode.value = exact
    if (exact && exact.nodeType === 'FILE') {
      try {
        const blob = await mobileDriveApi.thumbnail(exact.spaceId, exact.id, 320, exact.currentVersionId || undefined)
        if (seq !== loadSeq) return
        if (blob && blob.size > 0) {
          remoteThumbUrl.value = URL.createObjectURL(blob)
        }
      } catch {
        // non-image or thumbnail not available: show icon fallback
      }
    }
  } catch {
    if (seq === loadSeq) {
      remoteError.value = '无法加载云端文件预览（若为私密空间请先解锁）'
    }
  } finally {
    if (seq === loadSeq) loadingRemote.value = false
  }
}

watch(
  () => [props.show, props.task?.id] as const,
  ([visible]) => {
    if (visible && props.task) {
      void loadComparison(props.task)
    } else if (!visible) {
      loadSeq++
      cleanupUrls()
    }
  },
  { immediate: true },
)

onBeforeUnmount(() => {
  loadSeq++
  cleanupUrls()
})

function choose(decision: UploadConflictDecision) {
  if (busy.value) return
  busy.value = true
  try {
    emit('decide', { decision, applyToAll: applyToAll.value })
    emit('update:show', false)
  } finally {
    busy.value = false
  }
}
</script>

<template>
  <BottomSheet
    :open="show"
    title="同名文件比对"
    @update:open="emit('update:show', $event)"
  >
    <div v-if="task" class="space-y-4 px-4 pb-6 pt-1">
      <p class="text-xs text-muted-foreground leading-relaxed">
        目标目录中已存在同名项目，请对比预览后决定处理方式：
      </p>

      <!-- 双列预览对比卡片 -->
      <div class="grid grid-cols-2 gap-3">
        <!-- 云端已有文件 -->
        <div class="rounded-2xl border border-border bg-muted/30 p-3 flex flex-col gap-2">
          <span class="inline-flex w-fit items-center rounded-full bg-muted px-2 py-0.5 text-[11px] font-medium text-muted-foreground">
            云端已有
          </span>
          <div class="aspect-square w-full overflow-hidden rounded-xl bg-background border border-border/60 flex items-center justify-center">
            <Loader2 v-if="loadingRemote" :size="20" class="animate-spin text-muted-foreground" />
            <img
              v-else-if="remoteThumbUrl"
              :src="remoteThumbUrl"
              :alt="remoteNode?.name || task.name"
              class="h-full w-full object-cover"
            />
            <Folder v-else-if="isRemoteFolder" :size="36" class="text-primary/80" />
            <FileIcon v-else :size="32" class="text-muted-foreground/70" />
          </div>
          <div class="min-w-0 space-y-0.5">
            <p class="text-xs font-medium text-foreground truncate">{{ remoteNode?.name || task.name }}</p>
            <p v-if="remoteNode" class="text-[11px] text-muted-foreground">
              {{ isRemoteFolder ? '文件夹' : formatBytes(remoteNode.size) }}
            </p>
            <p v-if="remoteNode?.updatedAt" class="text-[11px] text-muted-foreground truncate">
              {{ formatDateTime(remoteNode.updatedAt) }}
            </p>
            <p v-else-if="remoteError" class="text-[11px] text-destructive leading-snug">
              {{ remoteError }}
            </p>
          </div>
        </div>

        <!-- 本地待上传文件 -->
        <div class="rounded-2xl border border-primary/30 bg-primary/5 p-3 flex flex-col gap-2">
          <span class="inline-flex w-fit items-center rounded-full bg-primary/15 px-2 py-0.5 text-[11px] font-medium text-primary">
            本次上传
          </span>
          <div class="aspect-square w-full overflow-hidden rounded-xl bg-background border border-border/60 flex items-center justify-center">
            <Loader2 v-if="loadingLocal" :size="20" class="animate-spin text-muted-foreground" />
            <img
              v-else-if="localPreviewUrl"
              :src="localPreviewUrl"
              :alt="task.name"
              class="h-full w-full object-cover"
            />
            <FileIcon v-else :size="32" class="text-primary/70" />
          </div>
          <div class="min-w-0 space-y-0.5">
            <p class="text-xs font-medium text-foreground truncate">{{ task.name }}</p>
            <p class="text-[11px] text-muted-foreground">{{ formatBytes(task.file.size) }}</p>
            <p class="text-[11px] text-muted-foreground truncate">待上传本地文件</p>
          </div>
        </div>
      </div>

      <!-- 为所有同名冲突项目执行此决定 -->
      <label
        v-if="totalConflicts > 1"
        class="flex items-center justify-between gap-3 rounded-xl border border-border bg-muted/40 px-3.5 py-2.5 cursor-pointer select-none"
      >
        <span class="text-xs font-medium text-foreground">
          为所有 {{ totalConflicts }} 个同名冲突项目执行此决定
        </span>
        <input
          v-model="applyToAll"
          type="checkbox"
          class="h-4 w-4 rounded border-border accent-primary"
        />
      </label>

      <!-- 决策操作区 -->
      <div class="space-y-2 pt-1">
        <IosButton
          block
          type="primary"
          :disabled="busy"
          @click="choose('KEEP_BOTH')"
        >
          保留两者（自动重命名）
        </IosButton>
        <IosButton
          block
          plain
          type="primary"
          :disabled="busy || isRemoteFolder"
          @click="choose('REPLACE')"
        >
          {{ isRemoteFolder ? '云端为同名文件夹，无法覆盖' : '覆盖云端文件（存为新版本）' }}
        </IosButton>
        <IosButton
          block
          plain
          type="default"
          :disabled="busy"
          @click="choose('SKIP')"
        >
          跳过本次上传（保留云端原文件）
        </IosButton>
      </div>
    </div>
  </BottomSheet>
</template>
