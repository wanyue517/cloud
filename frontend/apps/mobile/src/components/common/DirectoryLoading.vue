<script setup lang="ts">
import { kPreloader } from 'konsta/vue'
withDefaults(defineProps<{ label?: string }>(), { label: '正在加载文件' })
</script>
<template>
  <div class="flex min-h-56 flex-col items-center justify-center gap-3 py-12 text-muted-foreground" role="status" aria-live="polite">
    <k-preloader class="!h-7 !w-7" />
    <span class="text-xs">{{ label }}</span>
  </div>
</template>
