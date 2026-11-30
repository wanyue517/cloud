<script setup lang="ts">
import CloudIllustration from '@repo/ui/CloudIllustration.vue'
import IosButton from '@/components/ios/IosButton.vue'

withDefaults(
  defineProps<{
    title?: string
    description?: string
    actionText?: string
    illustration?: string
  }>(),
  {
    title: '暂无内容',
    description: '',
    actionText: '',
  },
)

const emit = defineEmits<{
  action: []
}>()
</script>

<template>
  <div class="flex flex-col items-center justify-center py-14 px-6 text-center">
    <div class="w-24 h-24 text-muted-foreground flex items-center justify-center mb-2">
      <slot name="icon">
        <CloudIllustration :kind="illustration || (/回收站/.test(title) ? 'trash' : /搜索|结果/.test(title) ? 'search' : /离线|网络/.test(title) ? 'offline' : 'empty')" class="size-full" />
      </slot>
    </div>
    <p class="text-sm font-medium text-foreground">{{ title }}</p>
    <p v-if="description" class="mt-1 text-xs text-muted-foreground max-w-xs">{{ description }}</p>
    <div v-if="actionText || $slots.action" class="mt-4">
      <slot name="action">
        <IosButton size="sm" @click="emit('action')">{{ actionText }}</IosButton>
      </slot>
    </div>
  </div>
</template>
