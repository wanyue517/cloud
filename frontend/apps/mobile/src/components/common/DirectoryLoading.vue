<script setup lang="ts">
import { Cloud, Loader2 } from '@lucide/vue'
withDefaults(defineProps<{ label?: string }>(), { label: '正在加载文件' })
</script>

<template>
  <div class="flex min-h-56 flex-col items-center justify-center gap-3 py-12 text-muted-foreground" role="status" aria-live="polite">
    <div class="relative grid h-14 w-14 place-items-center rounded-2xl bg-primary/5 text-primary">
      <Cloud :size="27" :stroke-width="1.5" />
      <Loader2 :size="16" class="absolute -bottom-1 -right-1 motion-safe:animate-spin rounded-full bg-background" />
    </div>
    <span class="text-xs">{{ label }}</span>
  </div>
</template>
