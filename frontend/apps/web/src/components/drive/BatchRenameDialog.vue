<script setup lang="ts">
import { computed, ref, watch } from 'vue'
import { AlertTriangle, CheckCircle2, Wand2 } from '@lucide/vue'
import { Button } from '@repo/ui/button'
import { Checkbox } from '@repo/ui/checkbox'
import { Dialog, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle } from '@repo/ui/dialog'
import { Input } from '@repo/ui/input'
import { Select } from '@repo/ui/select'
import type { DriveNode } from '@/api/drive'
import { opsApi, type BatchRenamePreviewItem, type BatchRenameRequest, type UndoTokenReceipt } from '@/api/ops'

const props = defineProps<{ spaceId: string; nodes: DriveNode[] }>()
const emit = defineEmits<{ close: []; applied: [undo: UndoTokenReceipt | null] }>()

const mode = ref<'PREFIX' | 'SUFFIX' | 'REPLACE' | 'SEQUENCE'>('PREFIX')
const prefix = ref('')
const suffix = ref('')
const find = ref('')
const replace = ref('')
const template = ref('文件_{n}')
const startNumber = ref(1)
const keepExtension = ref(true)
const conflictPolicy = ref<'ABORT' | 'SKIP' | 'AUTO_NUMBER'>('AUTO_NUMBER')

const previewItems = ref<BatchRenamePreviewItem[]>([])
const previewing = ref(false)
const applying = ref(false)
const error = ref('')
let previewGen = 0
let previewTimer: ReturnType<typeof setTimeout> | undefined

const hasConflict = computed(() => previewItems.value.some(i => i.conflict))

function buildPayload(): BatchRenameRequest {
  return {
    nodeIds: props.nodes.map(n => n.id),
    mode: mode.value,
    prefix: prefix.value,
    suffix: suffix.value,
    find: find.value,
    replace: replace.value,
    template: template.value,
    startNumber: Number(startNumber.value) || 1,
    keepExtension: keepExtension.value,
    conflictPolicy: conflictPolicy.value,
  }
}

async function runPreview() {
  const gen = ++previewGen
  previewing.value = true
  error.value = ''
  try {
    const res = await opsApi.previewBatchRename(props.spaceId, buildPayload())
    if (gen !== previewGen) return
    previewItems.value = res
  } catch (e) {
    if (gen !== previewGen) return
    error.value = e instanceof Error ? e.message : '生成预览失败'
  } finally {
    if (gen === previewGen) previewing.value = false
  }
}

async function apply() {
  applying.value = true
  error.value = ''
  try {
    const res = await opsApi.applyBatchRename(props.spaceId, buildPayload())
    emit('applied', res.undo)
    emit('close')
  } catch (e) {
    error.value = e instanceof Error ? e.message : '批量重命名失败'
  } finally {
    applying.value = false
  }
}

watch([mode, prefix, suffix, find, replace, template, startNumber, keepExtension, conflictPolicy], () => {
  if (previewTimer) clearTimeout(previewTimer)
  previewTimer = setTimeout(() => { void runPreview() }, 250)
}, { immediate: true })
</script>

<template>
  <Dialog :open="true" @update:open="v => { if (!v && !applying) emit('close') }">
    <DialogContent class="!max-w-2xl">
      <DialogHeader>
        <DialogTitle class="flex items-center gap-2"><Wand2 :size="18" /> 批量重命名 ({{ nodes.length }} 项)</DialogTitle>
        <DialogDescription>提交前实时预览每一项的新名称与同名冲突处理结果，完成后支持 10 秒内一键撤销。</DialogDescription>
      </DialogHeader>

      <div class="grid gap-3 md:grid-cols-2">
        <div class="block space-y-1 text-xs">
          <span>重命名规则</span>
          <Select
            :model-value="mode"
            aria-label="重命名规则"
            :options="[
              { value: 'PREFIX', label: '添加前缀' },
              { value: 'SUFFIX', label: '添加后缀' },
              { value: 'REPLACE', label: '查找并替换' },
              { value: 'SEQUENCE', label: '序号模板 ({n})' },
            ]"
            @update:model-value="v => { mode = v as 'PREFIX' | 'SUFFIX' | 'REPLACE' | 'SEQUENCE' }"
          />
        </div>
        <div class="block space-y-1 text-xs">
          <span>同名冲突策略</span>
          <Select
            :model-value="conflictPolicy"
            aria-label="同名冲突策略"
            :options="[
              { value: 'AUTO_NUMBER', label: '自动追加序号' },
              { value: 'SKIP', label: '跳过冲突项' },
              { value: 'ABORT', label: '存在冲突时阻止提交' },
            ]"
            @update:model-value="v => { conflictPolicy = v as 'ABORT' | 'SKIP' | 'AUTO_NUMBER' }"
          />
        </div>
      </div>

      <div v-if="mode === 'PREFIX'" class="space-y-1 text-xs">
        <span>前缀文本</span>
        <Input v-model="prefix" placeholder="输入要添加的前缀" />
      </div>
      <div v-else-if="mode === 'SUFFIX'" class="space-y-1 text-xs">
        <span>后缀文本</span>
        <Input v-model="suffix" placeholder="输入要添加的后缀" />
      </div>
      <div v-else-if="mode === 'REPLACE'" class="grid gap-3 md:grid-cols-2 text-xs">
        <label class="space-y-1"><span>查找内容</span><Input v-model="find" placeholder="旧关键词" /></label>
        <label class="space-y-1"><span>替换为</span><Input v-model="replace" placeholder="新关键词" /></label>
      </div>
      <div v-else class="grid gap-3 md:grid-cols-2 text-xs">
        <label class="space-y-1"><span>名称模板（{n} 表示序号）</span><Input v-model="template" placeholder="输入名称模板（{n} 代表序号）" /></label>
        <label class="space-y-1"><span>起始编号</span><Input v-model="startNumber" type="number" min="0" /></label>
      </div>

      <label class="flex cursor-pointer items-center gap-2 text-xs">
        <Checkbox :model-value="keepExtension" @update:model-value="v => { keepExtension = v === true }" />
        <span>保留文件扩展名不变</span>
      </label>

      <div class="max-h-60 overflow-y-auto rounded-lg border border-border">
        <table class="w-full border-collapse text-xs">
          <thead class="sticky top-0 bg-muted text-muted-foreground">
            <tr>
              <th class="px-3 py-2 text-left font-medium">原名称</th>
              <th class="px-3 py-2 text-left font-medium">新名称预览</th>
              <th class="w-24 px-3 py-2 text-right font-medium">状态</th>
            </tr>
          </thead>
          <tbody class="divide-y divide-border">
            <tr v-for="item in previewItems" :key="item.nodeId" :class="item.conflict ? 'bg-destructive/10' : ''">
              <td class="max-w-[200px] truncate px-3 py-2 text-muted-foreground" :title="item.oldName">{{ item.oldName }}</td>
              <td class="max-w-[220px] truncate px-3 py-2 font-medium" :title="item.newName">{{ item.newName }}</td>
              <td class="px-3 py-2 text-right">
                <span v-if="item.conflict" class="inline-flex items-center gap-1 text-destructive"><AlertTriangle :size="12" /> {{ item.reason || '冲突' }}</span>
                <span v-else class="inline-flex items-center gap-1 text-emerald-600"><CheckCircle2 :size="12" /> 就绪</span>
              </td>
            </tr>
          </tbody>
        </table>
      </div>

      <p v-if="error" role="alert" class="text-xs text-destructive">{{ error }}</p>

      <DialogFooter>
        <Button type="button" variant="outline" :disabled="applying" @click="emit('close')">取消</Button>
        <Button type="button" :disabled="applying || previewing || (conflictPolicy === 'ABORT' && hasConflict)" @click="apply">
          {{ applying ? '正在应用…' : '确认批量重命名' }}
        </Button>
      </DialogFooter>
    </DialogContent>
  </Dialog>
</template>
