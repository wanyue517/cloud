<script setup lang="ts">
import type { HTMLAttributes } from 'vue'
import { computed } from 'vue'
import { ChevronLeft, ChevronRight, MoreHorizontal } from '@lucide/vue'
import {
  PaginationEllipsis,
  PaginationList,
  PaginationListItem,
  PaginationNext,
  PaginationPrev,
  PaginationRoot,
} from 'reka-ui'
import { Button } from '../button'
import { Select, type SelectOption } from '../select'
import { cn } from '../../lib/utils'

const props = withDefaults(
  defineProps<{
    page: number
    pageSize: number
    total: number
    loading?: boolean
    pageSizeOptions?: number[]
    siblingCount?: number
    showSizeChanger?: boolean
    class?: HTMLAttributes['class']
  }>(),
  {
    loading: false,
    pageSizeOptions: () => [10, 20, 50],
    siblingCount: 1,
    showSizeChanger: true,
  },
)

const emit = defineEmits<{
  'update:page': [page: number]
  'update:pageSize': [pageSize: number]
}>()

const totalPages = computed(() => Math.max(1, Math.ceil(props.total / Math.max(1, props.pageSize))))
const safePage = computed(() => Math.min(totalPages.value, Math.max(1, props.page)))
const rangeStart = computed(() => (props.total === 0 ? 0 : (safePage.value - 1) * props.pageSize + 1))
const rangeEnd = computed(() => Math.min(props.total, safePage.value * props.pageSize))

const sizeOptions = computed<SelectOption[]>(() =>
  props.pageSizeOptions.map(size => ({
    value: String(size),
    label: `${size} 条/页`,
  })),
)

function onPageUpdate(next: number) {
  if (props.loading) return
  const safe = Math.min(totalPages.value, Math.max(1, next))
  if (safe !== props.page) {
    emit('update:page', safe)
  }
}

function onSizeUpdate(val: string) {
  if (props.loading) return
  const next = Number(val)
  if (Number.isFinite(next) && next > 0 && next !== props.pageSize) {
    emit('update:pageSize', next)
  }
}
</script>

<template>
  <div
    data-slot="data-pagination"
    :class="cn(
      'flex flex-wrap items-center justify-between gap-3 border-t border-border bg-muted/20 px-4 py-3 text-xs text-muted-foreground',
      props.class,
    )"
  >
    <div class="flex flex-wrap items-center gap-3 whitespace-nowrap">
      <span>
        共 <strong class="font-medium text-foreground tabular-nums">{{ total.toLocaleString() }}</strong> 条
        <template v-if="total > 0">
          · 显示第 <span class="tabular-nums">{{ rangeStart }}–{{ rangeEnd }}</span> 条
        </template>
      </span>
      <div v-if="showSizeChanger" class="inline-flex items-center gap-1.5">
        <Select
          :model-value="String(pageSize)"
          :options="sizeOptions"
          :disabled="loading"
          aria-label="每页显示条数"
          class="h-7 w-[96px] rounded-md px-2 text-xs"
          @update:model-value="onSizeUpdate"
        />
      </div>
    </div>

    <PaginationRoot
      :page="safePage"
      :items-per-page="Math.max(1, pageSize)"
      :total="Math.max(1, total)"
      :sibling-count="siblingCount"
      :disabled="loading"
      show-edges
      @update:page="onPageUpdate"
    >
      <PaginationList v-slot="{ items }" class="flex items-center gap-1">
        <PaginationPrev as-child>
          <Button
            variant="outline"
            size="sm"
            class="h-7 gap-1 px-2 text-xs"
            :disabled="loading || safePage <= 1"
            aria-label="上一页"
          >
            <ChevronLeft class="size-3.5" />
            <span class="hidden sm:inline">上一页</span>
          </Button>
        </PaginationPrev>

        <template v-for="(item, index) in items" :key="item.type === 'page' ? `page-${item.value}` : `ellipsis-${index}`">
          <PaginationListItem v-if="item.type === 'page'" :value="item.value" as-child>
            <Button
              :variant="item.value === safePage ? 'default' : 'outline'"
              size="sm"
              class="h-7 min-w-7 px-2 text-xs tabular-nums"
              :disabled="loading"
            >
              {{ item.value }}
            </Button>
          </PaginationListItem>
          <PaginationEllipsis
            v-else
            :index="index"
            class="flex h-7 w-7 items-center justify-center text-muted-foreground"
          >
            <MoreHorizontal class="size-3.5" />
          </PaginationEllipsis>
        </template>

        <PaginationNext as-child>
          <Button
            variant="outline"
            size="sm"
            class="h-7 gap-1 px-2 text-xs"
            :disabled="loading || safePage >= totalPages"
            aria-label="下一页"
          >
            <span class="hidden sm:inline">下一页</span>
            <ChevronRight class="size-3.5" />
          </Button>
        </PaginationNext>
      </PaginationList>
    </PaginationRoot>
  </div>
</template>
