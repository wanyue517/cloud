<script setup lang="ts">
import { computed } from 'vue'
import { ChevronLeft, ChevronRight } from '@lucide/vue'
import { Button } from '@repo/ui/button'

const props = withDefaults(
  defineProps<{
    page: number
    pageSize: number
    total: number
    loading?: boolean
    pageSizeOptions?: number[]
  }>(),
  {
    loading: false,
    pageSizeOptions: () => [10, 20, 50],
  },
)

const emit = defineEmits<{
  'update:page': [page: number]
  'update:pageSize': [pageSize: number]
}>()

const totalPages = computed(() => Math.max(1, Math.ceil(props.total / Math.max(1, props.pageSize))))
const rangeStart = computed(() => (props.total === 0 ? 0 : (props.page - 1) * props.pageSize + 1))
const rangeEnd = computed(() => Math.min(props.total, props.page * props.pageSize))

function go(next: number) {
  const safe = Math.min(totalPages.value, Math.max(1, next))
  if (safe !== props.page) emit('update:page', safe)
}

function onSizeChange(event: Event) {
  const value = Number((event.target as HTMLSelectElement).value)
  if (Number.isFinite(value) && value > 0) {
    emit('update:pageSize', value)
    emit('update:page', 1)
  }
}
</script>

<template>
  <div class="flex flex-wrap items-center justify-between gap-3 border-t border-border bg-muted/20 px-4 py-3 text-xs text-muted-foreground">
    <div class="flex items-center gap-3 whitespace-nowrap">
      <span>
        共 <strong class="font-medium text-foreground tabular-nums">{{ total.toLocaleString() }}</strong> 条
        <template v-if="total > 0">
          · 显示第 <span class="tabular-nums">{{ rangeStart }}–{{ rangeEnd }}</span> 条
        </template>
      </span>
      <label class="inline-flex items-center gap-1.5">
        <span>每页</span>
        <select
          :value="pageSize"
          :disabled="loading"
          aria-label="每页显示条数"
          class="h-7 rounded-md border border-input bg-background px-2 text-xs text-foreground outline-none focus:ring-1 focus:ring-ring"
          @change="onSizeChange"
        >
          <option v-for="size in pageSizeOptions" :key="size" :value="size">{{ size }} 条</option>
        </select>
      </label>
    </div>

    <div class="flex items-center gap-1.5 whitespace-nowrap">
      <Button variant="outline" size="sm" class="h-7 px-2.5 text-xs" :disabled="page <= 1 || loading" @click="go(page - 1)">
        <ChevronLeft class="size-3.5" /> 上一页
      </Button>
      <span class="px-2 tabular-nums text-foreground">
        {{ page }} / {{ totalPages }}
      </span>
      <Button variant="outline" size="sm" class="h-7 px-2.5 text-xs" :disabled="page >= totalPages || loading" @click="go(page + 1)">
        下一页 <ChevronRight class="size-3.5" />
      </Button>
    </div>
  </div>
</template>
