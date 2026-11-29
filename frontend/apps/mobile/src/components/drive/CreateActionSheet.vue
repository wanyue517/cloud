<script setup lang="ts">
import { Camera, FolderPlus, ImagePlus, Mic, Upload, Video } from '@lucide/vue'
import { BottomSheet } from '@/components/common'
import { supportsNativeLivePhoto } from '@/native/live-photo'

const props = defineProps<{
  open: boolean
}>()

const emit = defineEmits<{
  'update:open': [value: boolean]
  'create-folder': []
  'upload-media': []
  'upload-live': []
  'capture-photo': []
  'capture-video': []
  'record-voice': []
  'upload-files': []
}>()

function pick(
  event:
    | 'create-folder'
    | 'upload-media'
    | 'upload-live'
    | 'capture-photo'
    | 'capture-video'
    | 'record-voice'
    | 'upload-files',
) {
  emit('update:open', false)
  if (event === 'create-folder') emit('create-folder')
  else if (event === 'upload-media') emit('upload-media')
  else if (event === 'upload-live') emit('upload-live')
  else if (event === 'capture-photo') emit('capture-photo')
  else if (event === 'capture-video') emit('capture-video')
  else if (event === 'record-voice') emit('record-voice')
  else emit('upload-files')
}
</script>

<template>
  <BottomSheet
    :open="props.open"
    title="新建与上传"
    @update:open="emit('update:open', $event)"
  >
    <div class="grid grid-cols-3 gap-2.5 pt-1 pb-2">
      <button v-if="supportsNativeLivePhoto()" type="button"
        class="create-action-card text-emerald-600 dark:text-emerald-400"
        @click="pick('upload-live')">
        <ImagePlus :size="34" :stroke-width="1.8" class="text-emerald-600 dark:text-emerald-400" />
        <span class="text-xs font-medium text-foreground">实况照片</span>
      </button>
      <button
        type="button"
        class="create-action-card text-primary"
        @click="pick('create-folder')"
      >
        <FolderPlus :size="34" :stroke-width="1.8" class="text-primary" />
        <span class="text-xs font-medium text-foreground">新建文件夹</span>
      </button>

      <button
        type="button"
        class="create-action-card text-emerald-600 dark:text-emerald-400"
        @click="pick('upload-media')"
      >
        <ImagePlus :size="34" :stroke-width="1.8" class="text-emerald-600 dark:text-emerald-400" />
        <span class="text-xs font-medium text-foreground">照片/视频</span>
      </button>

      <button
        type="button"
        class="create-action-card text-sky-600 dark:text-sky-400"
        @click="pick('upload-files')"
      >
        <Upload :size="34" :stroke-width="1.8" class="text-sky-600 dark:text-sky-400" />
        <span class="text-xs font-medium text-foreground">本地文件</span>
      </button>

      <button
        type="button"
        class="create-action-card text-amber-600 dark:text-amber-400"
        @click="pick('capture-photo')"
      >
        <Camera :size="34" :stroke-width="1.8" class="text-amber-600 dark:text-amber-400" />
        <span class="text-xs font-medium text-foreground">拍照上传</span>
      </button>

      <button
        type="button"
        class="create-action-card text-purple-600 dark:text-purple-400"
        @click="pick('capture-video')"
      >
        <Video :size="34" :stroke-width="1.8" class="text-purple-600 dark:text-purple-400" />
        <span class="text-xs font-medium text-foreground">录像上传</span>
      </button>

      <button
        type="button"
        class="create-action-card text-pink-600 dark:text-pink-400"
        @click="pick('record-voice')"
      >
        <Mic :size="34" :stroke-width="1.8" class="text-pink-600 dark:text-pink-400" />
        <span class="text-xs font-medium text-foreground">语音备忘录</span>
      </button>
    </div>
  </BottomSheet>
</template>

<style scoped>
.create-action-card {
  display: flex;
  flex-direction: column;
  align-items: center;
  justify-content: center;
  gap: 10px;
  min-height: 92px;
  padding: 14px 8px;
  border: 1px solid color-mix(in srgb, currentColor 14%, transparent);
  border-radius: 16px;
  background: color-mix(in srgb, currentColor 9%, var(--card));
  transition: transform 220ms var(--motion-ease), background-color 180ms ease;
}
.create-action-card > svg {
  flex-shrink: 0;
}
.create-action-card > span {
  font-size: 13px;
  line-height: 18px;
  white-space: nowrap;
}
.create-action-card:active {
  transform: scale(0.97);
  background: color-mix(in srgb, currentColor 16%, var(--card));
}
</style>
