<script setup lang="ts">
import { nextTick, ref, watch } from 'vue'
import IosButton from '@/components/ios/IosButton.vue'
import { mainFilenameRange } from '@repo/drive-core/path'
import { BottomSheet } from '@/components/common'

const props = withDefaults(
  defineProps<{
    open: boolean
    mode: 'create-folder' | 'rename'
    initialName?: string
    isFolder?: boolean
    submitting?: boolean
  }>(),
  {
    initialName: '',
    isFolder: true,
    submitting: false,
  },
)

const emit = defineEmits<{
  'update:open': [value: boolean]
  submit: [name: string]
}>()

const inputRef = ref<HTMLInputElement | null>(null)
const name = ref('')
const localError = ref('')
let selectionPending = false
function selectInitialName() {
  if (!selectionPending || !inputRef.value) return
  selectionPending = false
  const [start, end] = mainFilenameRange(name.value, props.isFolder)
  inputRef.value.setSelectionRange(start, end)
}

watch(
  () => props.open,
  async opened => {
    selectionPending = opened && props.mode === 'rename'
    if (!opened) return
    name.value = props.mode === 'rename' ? props.initialName : ''
    localError.value = ''
    await nextTick()
    // BottomSheet owns initial focus. If WebKit delays focusing, select on its first focus event.
    if (document.activeElement === inputRef.value) selectInitialName()
  },
)

function handleSubmit() {
  const trimmed = name.value.trim()
  if (!trimmed) {
    localError.value = props.mode === 'create-folder' ? '请输入文件夹名称' : '名称不能为空'
    return
  }
  if (/[/\\]/.test(trimmed)) {
    localError.value = '名称不能包含 / 或 \\ 字符'
    return
  }
  localError.value = ''
  emit('submit', trimmed)
}
</script>

<template>
  <BottomSheet
    :open="props.open"
    :title="props.mode === 'create-folder' ? '新建文件夹' : '重命名'"
    @update:open="emit('update:open', $event)"
    initial-focus="[data-rename-input]"
  >
    <form class="space-y-4 pb-2" @submit.prevent="handleSubmit">
      <div>
        <input
          ref="inputRef"
          data-rename-input
          @focus="selectInitialName"
          v-model="name"
          type="text"
          maxlength="255"
          :placeholder="props.mode === 'create-folder' ? '输入新文件夹名称' : '输入新名称'"
          class="w-full rounded-xl border border-input bg-background px-3.5 py-2.5 text-sm text-foreground focus:outline-none"
        />
        <p v-if="localError" class="text-xs text-destructive mt-1.5">{{ localError }}</p>
      </div>

      <div class="flex gap-2">
        <IosButton
          block
          round
          plain
          native-type="button"
          :disabled="props.submitting"
          @click="emit('update:open', false)"
        >
          取消
        </IosButton>
        <IosButton
          block
          round
          type="primary"
          native-type="submit"
          :loading="props.submitting"
        >
          {{ props.mode === 'create-folder' ? '创建' : '保存' }}
        </IosButton>
      </div>
    </form>
  </BottomSheet>
</template>
