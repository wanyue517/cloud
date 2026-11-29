<script setup lang="ts">
import { kToggle } from 'konsta/vue'
defineOptions({ inheritAttrs: false })
defineProps<{ modelValue?: boolean; disabled?: boolean; size?: string | number; loading?: boolean }>()
const emit = defineEmits<{ 'update:modelValue': [value: boolean]; change: [value: boolean] }>()
function change(event: Event) {
  const value = (event.target as HTMLInputElement).checked
  emit('update:modelValue', value)
  emit('change', value)
}
</script>
<template>
  <k-toggle
    v-bind="$attrs"
    :checked="modelValue"
    :disabled="disabled || loading"
    class="shrink-0"
    @change="change"
  />
</template>
