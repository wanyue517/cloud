<script setup lang="ts">
import { kPreloader } from 'konsta/vue'
</script>
<template>
  <div
    class="absolute inset-0 flex flex-col items-center justify-center gap-3 text-muted-foreground"
    role="status"
  >
    <k-preloader class="!h-7 !w-7" /><span class="text-sm">正在加载预览…</span>
  </div>
</template>
