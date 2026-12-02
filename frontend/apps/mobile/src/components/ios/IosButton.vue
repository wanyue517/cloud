<script setup lang="ts">
import { kButton, kPreloader } from 'konsta/vue'
import { useRouter, type RouteLocationRaw } from 'vue-router'
defineOptions({ inheritAttrs: false })
const props = withDefaults(
  defineProps<{
    type?: string
    nativeType?: 'button' | 'submit' | 'reset'
    loading?: boolean
    disabled?: boolean
    block?: boolean
    plain?: boolean
    round?: boolean
    size?: string
    variant?: string
    to?: RouteLocationRaw
  }>(),
  { nativeType: 'button' },
)
const router = useRouter()
function navigate() {
  if (props.to && !props.disabled && !props.loading) void router.push(props.to)
}
</script>
<template>
  <k-button
    v-bind="$attrs"
    :type="nativeType"
    :disabled="disabled || loading"
    :aria-busy="loading || undefined"
    :inline="!block"
    @click="navigate"
    :outline="plain || variant === 'outline'"
    :clear="variant === 'ghost'"
    :rounded="true"
    :small="size === 'mini' || size === 'small' || size === 'sm' || size === 'icon-sm'"
    class="ios-button"
    :class="[
      {
        'ios-button-primary': !plain && variant !== 'outline' && variant !== 'ghost' && type !== 'danger' && variant !== 'destructive',
        'ios-button-outline': plain || variant === 'outline',
        'ios-button-ghost': variant === 'ghost',
        'w-full': block,
        'ios-button-compact': size === 'mini' || size === 'small' || size === 'sm' || size === 'icon-sm',
        'ios-button-danger': type === 'danger' || variant === 'destructive',
        'ios-button-danger-fill':
          (type === 'danger' || variant === 'destructive') &&
          !plain &&
          variant !== 'ghost' &&
          variant !== 'outline',
      },
    ]"
  >
    <span class="inline-flex items-center justify-center gap-2" :class="{ 'opacity-0': loading }"
      ><slot
    /></span>
    <span v-if="loading" class="absolute inset-0 flex items-center justify-center"
      ><k-preloader class="!h-5 !w-5"
    /></span>
  </k-button>
</template>
