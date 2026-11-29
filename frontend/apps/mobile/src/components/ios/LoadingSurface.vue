<script setup lang="ts">
defineProps<{ loading: boolean }>()
</script>
<template>
  <div class="relative" :aria-busy="loading">
    <div class="flex flex-col gap-4" :class="{ 'opacity-0 pointer-events-none': loading }" :inert="loading">
      <slot />
    </div>
    <div
      v-if="loading"
      role="status"
      aria-label="正在加载"
      class="absolute inset-0 overflow-hidden rounded-[22px] bg-card p-5 space-y-5"
    >
      <div class="ios-skeleton h-5 w-2/5 rounded-lg" />
      <div v-for="i in 5" :key="i" class="flex items-center gap-3 h-12">
        <div class="ios-skeleton h-10 w-10 rounded-xl shrink-0" />
        <div class="flex-1 space-y-2">
          <div class="ios-skeleton h-3 w-3/4 rounded" />
          <div class="ios-skeleton h-2.5 w-1/2 rounded" />
        </div>
      </div>
    </div>
  </div>
</template>
