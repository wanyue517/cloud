<script setup lang="ts">
import { kStepper } from 'konsta/vue'
withDefaults(defineProps<{ modelValue: number; min?: number; max?: number; integer?: boolean }>(), {
  min: 0,
  max: Number.MAX_SAFE_INTEGER,
})
const emit = defineEmits<{ 'update:modelValue': [value: number] }>()
</script>
<template>
  <k-stepper
    :value="modelValue"
    :min="min"
    :max="max"
    :input="false"
    @plus="emit('update:modelValue', Math.min(max, modelValue + 1))"
    @minus="emit('update:modelValue', Math.max(min, modelValue - 1))"
  />
</template>
