<script setup lang="ts">
import { useRouter } from 'vue-router'
import { formatBytes, formatRelativeTime } from '@repo/drive-core/format'
import type { RecentAccessItem } from '@/api/drive'
import NodeThumb from './NodeThumb.vue'
import { nodeLocation } from '@/lib/node-location'

defineProps<{ items: RecentAccessItem[] }>()
const router = useRouter()
</script>

<template>
  <div class="m-record-group divide-y divide-border">
    <button
      v-for="item in items"
      :key="item.id"
      type="button"
      class="w-full m-record-row flex items-center gap-3 text-left active:bg-accent/50"
      @click="router.push(nodeLocation(item.spaceId, item.id, item.nodeType, item.parentId))"
    >
      <NodeThumb :node="item" variant="list" />
      <div class="flex-1 min-w-0">
        <p class="text-[15px] leading-[22px] font-medium truncate text-foreground">{{ item.name }}</p>
        <p class="text-xs text-muted-foreground mt-0.5 truncate">
          {{ item.spaceName }} · {{ formatBytes(item.size) }} · {{ formatRelativeTime(item.accessedAt) }}
        </p>
      </div>
    </button>
  </div>
</template>
