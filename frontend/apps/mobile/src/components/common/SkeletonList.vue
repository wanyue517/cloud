<script setup lang="ts">
withDefaults(
  defineProps<{
    count?: number
    variant?: 'list' | 'grid' | 'photos' | 'records'
  }>(),
  {
    count: 6,
    variant: 'list',
  },
)
</script>

<template>
  <div v-if="variant === 'photos'" role="status" aria-label="正在加载" aria-busy="true" class="space-y-5">
    <section v-for="group in Math.ceil(count / 3)" :key="group" class="space-y-2">
      <div class="flex justify-between px-1.5"><div class="ios-skeleton h-4 w-24 rounded" /><div class="ios-skeleton h-4 w-8 rounded" /></div>
      <div class="grid grid-cols-3 gap-1">
        <div v-for="i in Math.min(3, count - (group - 1) * 3)" :key="i" class="ios-skeleton aspect-square rounded-lg" />
      </div>
    </section>
  </div>
  <div v-else-if="variant === 'grid'" role="status" aria-label="正在加载" aria-busy="true" class="grid grid-cols-3 gap-2.5 px-3.5 pt-3 pb-24">
    <div v-for="i in count" :key="i" class="overflow-hidden rounded-2xl border border-border/60 bg-card">
      <div class="aspect-[4/3] ios-skeleton" />
      <div class="px-2.5 pt-1.5 pb-2"><div class="h-3.5 rounded ios-skeleton w-4/5" /></div>
    </div>
  </div>

  <div v-else-if="variant === 'records'" role="status" aria-label="正在加载" aria-busy="true" class="m-record-list m-inset">
    <div v-for="i in count" :key="i" class="m-record flex items-center gap-3">
      <div class="m-record-icon ios-skeleton" /><div class="flex-1 space-y-2 min-w-0"><div class="h-3.5 rounded ios-skeleton w-3/5" /><div class="h-2.5 rounded ios-skeleton w-2/5" /></div>
    </div>
  </div>
  <div v-else role="status" aria-label="正在加载" aria-busy="true" class="m-record-group divide-y divide-border mx-4 mt-3">
    <div v-for="i in count" :key="i" class="m-record-row flex items-center gap-3">
      <div class="w-10 h-10 rounded-xl ios-skeleton shrink-0" />
      <div class="flex-1 min-w-0 space-y-2">
        <div class="h-3.5 rounded ios-skeleton w-3/5" />
        <div class="h-2.5 rounded ios-skeleton w-2/5" />
      </div>
    </div>
  </div>
</template>
