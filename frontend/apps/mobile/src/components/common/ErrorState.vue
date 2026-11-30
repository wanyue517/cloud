<script setup lang="ts">
import { RefreshCw } from '@lucide/vue'
import CloudIllustration from '@repo/ui/CloudIllustration.vue'
import IosButton from '@/components/ios/IosButton.vue'

withDefaults(
  defineProps<{
    title?: string
    message?: string
    retryText?: string
  }>(),
  {
    title: '加载失败',
    message: '请检查网络连接后重试',
    retryText: '重新加载',
  },
)

const emit = defineEmits<{
  retry: []
}>()
</script>

<template>
  <div role="alert" class="flex flex-col items-center justify-center py-14 px-6 text-center">
    <CloudIllustration kind="error" class="size-24 mb-2" />
    <p class="text-sm font-medium text-foreground">{{ title }}</p>
    <p class="mt-1 text-xs text-muted-foreground max-w-xs">{{ message }}</p>
    <IosButton variant="outline" size="sm" class="mt-4" @click="emit('retry')">
      <RefreshCw :size="14" />
      <span>{{ retryText }}</span>
    </IosButton>
  </div>
</template>
