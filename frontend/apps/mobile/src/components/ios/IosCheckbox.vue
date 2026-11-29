<script setup lang="ts">
import { kCheckbox } from 'konsta/vue'
defineOptions({ inheritAttrs: false })
defineProps<{ modelValue?: boolean; disabled?: boolean; shape?: string; iconSize?: string | number }>()
const emit = defineEmits<{ 'update:modelValue': [value: boolean]; change: [value: boolean] }>()
function change(event: Event) {
  const value = (event.target as HTMLInputElement).checked
  emit('update:modelValue', value)
  emit('change', value)
}
</script>
<template>
  <k-checkbox v-bind="$attrs" :checked="modelValue" :disabled="disabled" @change="change"
    ><slot
  /></k-checkbox>
</template>
