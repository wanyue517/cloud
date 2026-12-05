<script setup lang="ts">
import BottomSheet from './BottomSheet.vue'
import IosButton from '@/components/ios/IosButton.vue'
import { computed } from 'vue'
import { Download, Share2, Star, FolderOpen, Pencil, FolderInput, Copy, History, Upload, EyeOff, Info, Trash2, Pin, Link2, Users, Image, FileUp, MoreHorizontal } from '@lucide/vue'
export interface MobileActionItem {
  key: string
  name: string
  subname?: string
  danger?: boolean
  disabled?: boolean
  loading?: boolean
}
const props = withDefaults(
  defineProps<{
    open: boolean
    title?: string
    description?: string
    actions: MobileActionItem[]
    cancelText?: string
  }>(),
  { cancelText: '取消' },
)
const quickKeys = new Set(['download', 'share', 'favorite'])
const quickActions = computed(() => props.actions.filter(item => quickKeys.has(item.key)))
const listActions = computed(() => props.actions.filter(item => !quickKeys.has(item.key)))
const actionIcons: Record<string, typeof Download> = {
  open: FolderOpen, download: Download, share: Share2, favorite: Star, pin: Pin,
  rename: Pencil, move: FolderInput, copy: Copy, versions: History, replace: Upload,
  hidden: EyeOff, detail: Info, delete: Trash2, link: Link2, member: Users,
  album: Image, file: FileUp,
}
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
    <div v-if="quickActions.length" class="m-action-shortcuts" :style="{gridTemplateColumns: `repeat(${quickActions.length}, minmax(0,1fr))`}">
      <button v-for="item in quickActions" :key="item.key" type="button" class="m-shortcut" :disabled="item.disabled || item.loading" @click="select(item)">
        <span class="m-shortcut-icon"><component :is="actionIcons[item.key] || MoreHorizontal" /></span><span>{{ item.name }}</span>
      </button>
    </div>
    <div class="ios-actions">
      <IosButton
        v-for="item in listActions"
        :key="item.key"
        variant="ghost"
        class="ios-action-item tap-press"
        :type="item.danger ? 'danger' : 'primary'"
        :disabled="item.disabled"
        :loading="item.loading"
        block
        @click="select(item)"
      >
        <component :is="actionIcons[item.key] || MoreHorizontal" :size="19" class="shrink-0" />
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
