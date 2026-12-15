<script setup lang="ts">
import CloudIllustration from '@repo/ui/CloudIllustration.vue'
import IosButton from '@/components/ios/IosButton.vue'
import moonlightCloud from '@/assets/illustrations/moonlight-cloud.webp'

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
  <div class="m-empty-state flex flex-col items-center justify-center py-14 px-6 text-center">
    <div class="w-24 h-24 text-muted-foreground flex items-center justify-center mb-2">
      <slot name="icon">
        <CloudIllustration v-if="illustration || /回收站|搜索|结果|离线|网络/.test(title)" :kind="illustration || (/回收站/.test(title) ? 'trash' : /搜索|结果/.test(title) ? 'search' : 'offline')" class="size-full" />
        <img v-else :src="moonlightCloud" alt="" class="m-empty-art" />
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
