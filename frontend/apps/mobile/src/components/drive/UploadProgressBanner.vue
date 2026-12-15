<script setup lang="ts">
import { computed, ref } from 'vue'
import { ChevronRight, Loader2, WifiOff } from '@lucide/vue'
import { isTrackedPrivateSpace } from '@repo/session/private-session'
import { spacesState } from '@/stores/spaces'
import { activeUploadItems, uploadState } from '@/stores/uploads'
import TransferTasksSheet from './TransferTasksSheet.vue'

const props = withDefaults(
  defineProps<{
    message?: string
  }>(),
  {
    message: '',
  },
)

const tasksSheetOpen = ref(false)

function safeName(spaceId: string, name: string) {
  return isTrackedPrivateSpace(spaceId) || spacesState.all.some(s => s.id === spaceId && s.kind === 'PRIVATE')
    ? '私密上传任务'
    : name
}

const currentUploading = computed(
  () => activeUploadItems.value.find(i => i.status === 'uploading') ?? activeUploadItems.value[0] ?? null,
)

const bannerState = computed<{ text: string; kind: 'uploading' | 'offline' } | null>(() => {
  if (props.message) {
    return { text: props.message, kind: 'uploading' }
  }
  if (uploadState.albumBannerMessage) {
    return { text: uploadState.albumBannerMessage, kind: 'uploading' }
  }
  const active = activeUploadItems.value
  if (active.length > 0 && currentUploading.value) {
    const label = safeName(currentUploading.value.spaceId, currentUploading.value.name)
    const countPart = active.length > 1 ? `（共 ${active.length} 项）` : ''
    const pct = currentUploading.value.percent
    return {
      text: `正在上传 ${label}${countPart} · ${pct}%`,
      kind: 'uploading',
    }
  }
  const offlineCount = uploadState.offlinePausedIds.length
  if (offlineCount > 0) {
    return {
      text: `有 ${offlineCount} 个上传任务因断网暂停`,
      kind: 'offline',
    }
  }
  return null
})
</script>

<template>
  <Transition name="m-slide-down">
    <button
      v-if="bannerState"
      type="button"
      role="status"
      aria-live="polite"
      class="flex w-full items-center justify-between gap-2 border-b border-border px-3.5 py-2 text-left text-xs font-medium shrink-0 transition-colors"
      :class="
        bannerState.kind === 'offline'
          ? 'bg-amber-500/10 text-amber-700 dark:text-amber-300 active:bg-amber-500/15'
          : 'bg-primary/8 text-primary active:bg-primary/15'
      "
      @click="tasksSheetOpen = true"
    >
      <span class="flex min-w-0 items-center gap-2">
        <WifiOff v-if="bannerState.kind === 'offline'" :size="14" class="shrink-0" />
        <Loader2 v-else :size="14" class="animate-spin shrink-0" />
        <span class="leading-snug whitespace-normal break-words">{{ bannerState.text }}</span>
      </span>
      <ChevronRight :size="15" class="shrink-0 opacity-80" />
    </button>
  </Transition>

  <TransferTasksSheet v-model:open="tasksSheetOpen" />
</template>
