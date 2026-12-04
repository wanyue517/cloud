<script setup lang="ts">
import { computed, onBeforeUnmount, ref, watch } from 'vue'
import { File as FileIcon, Folder, Loader2 } from '@lucide/vue'
import { Button } from '@repo/ui/button'
import { Dialog, DialogContent, DialogDescription, DialogHeader, DialogTitle } from '@repo/ui/dialog'
import { drive, type DriveNode } from '@/api/drive'
import type { UploadQueueItem } from '@/lib/upload-queue'

export type PcConflictDecision = 'KEEP_BOTH' | 'REPLACE' | 'SKIP'

const props = defineProps<{
  open: boolean
  task: UploadQueueItem | null
  totalConflicts: number
}>()

const emit = defineEmits<{
  'update:open': [value: boolean]
  decide: [payload: { decision: PcConflictDecision; applyToAll: boolean }]
}>()

const loadingRemote = ref(false)
const remoteNode = ref<DriveNode | null>(null)
const remoteThumbUrl = ref('')
const remoteError = ref('')
const localPreviewUrl = ref('')
const applyToAll = ref(false)
let loadSeq = 0

function formatBytes(bytes: number) {
  if (!bytes) return '0 B'
  const units = ['B', 'KB', 'MB', 'GB']
  const idx = Math.min(3, Math.floor(Math.log(bytes) / Math.log(1024)))
  return `${(bytes / 1024 ** idx).toFixed(idx ? 1 : 0)} ${units[idx]}`
}

function cleanupUrls() {
  if (remoteThumbUrl.value) {
    URL.revokeObjectURL(remoteThumbUrl.value)
    remoteThumbUrl.value = ''
  }
  if (localPreviewUrl.value) {
    URL.revokeObjectURL(localPreviewUrl.value)
    localPreviewUrl.value = ''
  }
}

const isRemoteFolder = computed(() => remoteNode.value?.nodeType === 'FOLDER')
const leafName = computed(() => {
  const raw = props.task?.name || ''
  return raw.includes('/') ? raw.split('/').pop()! : raw
})

async function loadComparison(task: UploadQueueItem) {
  const seq = ++loadSeq
  cleanupUrls()
  remoteNode.value = null
  remoteError.value = ''
  applyToAll.value = false
  loadingRemote.value = true

  // 1. Local preview URL for images
  if (task.file instanceof Blob && task.file.size > 0) {
    const mime = task.file.type || ''
    if (mime.startsWith('image/') || /\.(png|jpe?g|gif|webp|bmp|svg)$/i.test(task.name)) {
      localPreviewUrl.value = URL.createObjectURL(task.file)
    }
  }

  // 2. Fetch existing cloud node
  try {
    const targetName = leafName.value
    const page = await drive.nodes(task.spaceId, {
      parentId: task.parentId,
      query: targetName,
      page: 1,
      pageSize: 50,
    })
    if (seq !== loadSeq) return
    const exact = page.items.find(n => n.name === targetName) ?? null
    remoteNode.value = exact
    if (exact && exact.nodeType === 'FILE') {
      try {
        const blob = await drive.thumbnail(exact, 320, exact.currentVersionId || undefined)
        if (seq !== loadSeq) return
        if (blob && blob.size > 0) {
          remoteThumbUrl.value = URL.createObjectURL(blob)
        }
      } catch {
        // non-image or thumbnail unavailable
      }
    }
  } catch {
    if (seq === loadSeq) remoteError.value = '无法加载云端文件预览'
  } finally {
    if (seq === loadSeq) loadingRemote.value = false
  }
}

watch(
  () => [props.open, props.task?.id] as const,
  ([visible]) => {
    if (visible && props.task) void loadComparison(props.task)
    else if (!visible) { loadSeq++; cleanupUrls() }
  },
  { immediate: true },
)

onBeforeUnmount(() => {
  loadSeq++
  cleanupUrls()
})

function choose(decision: PcConflictDecision) {
  emit('decide', { decision, applyToAll: applyToAll.value })
  emit('update:open', false)
}
</script>

<template>
  <Dialog :open="open" @update:open="emit('update:open', $event)">
    <DialogContent class="sm:max-w-[560px]">
      <DialogHeader>
        <DialogTitle>同名文件比对</DialogTitle>
        <DialogDescription>目标目录中已存在同名项目，请对比预览后选择处理方式。</DialogDescription>
      </DialogHeader>

      <div v-if="task" class="space-y-4 pt-1">
        <div class="grid grid-cols-2 gap-4">
          <!-- 云端已有 -->
          <div class="rounded-xl border border-border bg-muted/30 p-3 flex flex-col gap-2">
            <span class="inline-flex w-fit rounded-full bg-muted px-2 py-0.5 text-xs font-medium text-muted-foreground">云端已有</span>
            <div class="aspect-square w-full overflow-hidden rounded-lg bg-background border border-border/60 flex items-center justify-center">
              <Loader2 v-if="loadingRemote" :size="20" class="animate-spin text-muted-foreground" />
              <img v-else-if="remoteThumbUrl" :src="remoteThumbUrl" :alt="remoteNode?.name || leafName" decoding="async" class="h-full w-full object-cover" />
              <Folder v-else-if="isRemoteFolder" :size="40" class="text-primary/80" />
              <FileIcon v-else :size="36" class="text-muted-foreground/70" />
            </div>
            <div class="min-w-0 space-y-0.5">
              <p class="text-xs font-medium text-foreground truncate" :title="remoteNode?.name || leafName">{{ remoteNode?.name || leafName }}</p>
              <p v-if="remoteNode" class="text-xs text-muted-foreground">{{ isRemoteFolder ? '文件夹' : formatBytes(remoteNode.size) }}</p>
              <p v-if="remoteNode?.updatedAt" class="text-[11px] text-muted-foreground truncate">{{ new Date(remoteNode.updatedAt).toLocaleString('zh-CN') }}</p>
              <p v-else-if="remoteError" class="text-xs text-destructive">{{ remoteError }}</p>
            </div>
          </div>

          <!-- 本地待上传 -->
          <div class="rounded-xl border border-primary/30 bg-primary/5 p-3 flex flex-col gap-2">
            <span class="inline-flex w-fit rounded-full bg-primary/15 px-2 py-0.5 text-xs font-medium text-primary">本次上传</span>
            <div class="aspect-square w-full overflow-hidden rounded-lg bg-background border border-border/60 flex items-center justify-center">
              <img v-if="localPreviewUrl" :src="localPreviewUrl" :alt="leafName" decoding="async" class="h-full w-full object-cover" />
              <FileIcon v-else :size="36" class="text-primary/70" />
            </div>
            <div class="min-w-0 space-y-0.5">
              <p class="text-xs font-medium text-foreground truncate" :title="leafName">{{ leafName }}</p>
              <p class="text-xs text-muted-foreground">{{ formatBytes(task.file.size) }}</p>
              <p class="text-[11px] text-muted-foreground truncate">待上传本地文件</p>
            </div>
          </div>
        </div>

        <label
          v-if="totalConflicts > 1"
          class="flex items-center justify-between gap-3 rounded-lg border border-border bg-muted/40 px-3.5 py-2.5 cursor-pointer select-none"
        >
          <span class="text-xs font-medium text-foreground">为所有 {{ totalConflicts }} 个同名冲突项目执行此决定</span>
          <input v-model="applyToAll" type="checkbox" class="h-4 w-4 rounded border-border accent-primary" />
        </label>

        <div class="flex flex-wrap justify-end gap-2 pt-1">
          <Button variant="outline" size="sm" @click="choose('SKIP')">跳过本次上传</Button>
          <Button variant="outline" size="sm" :disabled="isRemoteFolder" @click="choose('REPLACE')">
            {{ isRemoteFolder ? '同名文件夹不可覆盖' : '覆盖云端（新版本）' }}
          </Button>
          <Button size="sm" @click="choose('KEEP_BOTH')">保留两者（自动重命名）</Button>
        </div>
      </div>
    </DialogContent>
  </Dialog>
</template>
