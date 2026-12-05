<script setup lang="ts">
import { useRouter } from 'vue-router'
import { Maximize2 } from '@lucide/vue'
import { BottomSheet } from '@/components/common'
import TransferTasksPanel from './TransferTasksPanel.vue'

defineProps<{
  open: boolean
}>()

const emit = defineEmits<{
  'update:open': [value: boolean]
}>()

const router = useRouter()

function expandToTaskCenter() {
  emit('update:open', false)
  void router.push('/tasks')
}
</script>

<template>
  <BottomSheet
    :open="open"
    title="传输任务"
    height="78dvh"
    max-height="85dvh"
    @update:open="emit('update:open', $event)"
  >
    <template #header>
      <div class="flex min-w-0 flex-1 items-center justify-between gap-2">
        <div class="min-w-0">
          <h2 class="text-xl font-semibold tracking-tight truncate">传输任务</h2>
        </div>
        <button
          type="button"
          class="ios-close"
          aria-label="展开到任务中心"
          title="展开到任务中心"
          @click="expandToTaskCenter"
        >
          <Maximize2 :size="16" />
        </button>
      </div>
    </template>

    <TransferTasksPanel compact />
  </BottomSheet>
</template>
