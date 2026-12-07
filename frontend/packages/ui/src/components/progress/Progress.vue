<script setup lang="ts">
import type { HTMLAttributes } from 'vue'
import { computed } from 'vue'
import { ProgressIndicator, ProgressRoot } from 'reka-ui'
import { cn } from '../../lib/utils'

const props = withDefaults(
  defineProps<{
    modelValue?: number
    max?: number
    indicatorClass?: HTMLAttributes['class']
    class?: HTMLAttributes['class']
  }>(),
  {
    modelValue: 0,
    max: 100,
  },
)

const percent = computed(() => {
  const safeMax = Math.max(1, props.max)
  return Math.min(100, Math.max(0, (Number(props.modelValue || 0) / safeMax) * 100))
})
</script>

<template>
  <ProgressRoot
    data-slot="progress"
    :model-value="modelValue"
    :max="max"
    :class="cn('relative h-1.5 w-full overflow-hidden rounded-full bg-muted', props.class)"
  >
    <ProgressIndicator
      data-slot="progress-indicator"
      :class="cn('h-full rounded-full bg-primary transition-[width] duration-200', props.indicatorClass)"
      :style="{ width: `${percent}%` }"
    />
  </ProgressRoot>
</template>
