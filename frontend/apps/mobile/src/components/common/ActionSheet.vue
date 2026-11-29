<script setup lang="ts">
import BottomSheet from './BottomSheet.vue'
import IosButton from '@/components/ios/IosButton.vue'
export interface MobileActionItem {
  key: string
  name: string
  subname?: string
  danger?: boolean
  disabled?: boolean
  loading?: boolean
}
withDefaults(
  defineProps<{
    open: boolean
    title?: string
    description?: string
    actions: MobileActionItem[]
    cancelText?: string
  }>(),
  { cancelText: '取消' },
)
const emit = defineEmits<{ 'update:open': [value: boolean]; select: [item: MobileActionItem]; cancel: [] }>()
function cancel() {
  emit('update:open', false)
  emit('cancel')
}
function select(item: MobileActionItem) {
  if (item.disabled || item.loading) return
  emit('update:open', false)
  emit('select', item)
}
</script>
<template>
  <BottomSheet
    :open="open"
    :title="title"
    :subtitle="description"
    @update:open="emit('update:open', $event)"
    @close="emit('cancel')"
  >
    <div class="ios-actions">
      <IosButton
        v-for="item in actions"
        :key="item.key"
        variant="ghost"
        class="ios-action-item tap-press"
        :type="item.danger ? 'danger' : 'primary'"
        :disabled="item.disabled"
        :loading="item.loading"
        block
        @click="select(item)"
      >
        <span class="flex flex-col py-1"
          ><span>{{ item.name }}</span
          ><small v-if="item.subname" class="text-muted-foreground font-normal">{{
            item.subname
          }}</small></span
        >
      </IosButton>
    </div>
    <template #footer
      ><IosButton variant="ghost" block @click="cancel">{{ cancelText }}</IosButton></template
    >
  </BottomSheet>
</template>
