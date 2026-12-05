<script setup lang="ts">
import { Loader2 } from '@lucide/vue'

defineProps<{
  message: string
}>()
</script>

<template>
  <Transition name="m-slide-down">
    <div
      v-if="message"
      role="status"
      aria-live="polite"
      class="flex items-center gap-2 border-b border-border bg-primary/8 px-3.5 py-2 text-xs font-medium text-primary shrink-0"
    >
      <Loader2 :size="14" class="animate-spin shrink-0" />
      <span class="truncate">{{ message }}</span>
    </div>
  </Transition>
</template>
