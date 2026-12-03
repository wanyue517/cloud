<script setup lang="ts">
import { useRouter } from 'vue-router'
import { ChevronLeft } from '@lucide/vue'
import { kPage } from 'konsta/vue'

const props = withDefaults(
  defineProps<{
    title?: string
    showBack?: boolean
    fallbackPath?: string
    padded?: boolean
  }>(),
  {
    title: '',
    showBack: true,
    fallbackPath: '/home',
    padded: false,
  },
)

const emit = defineEmits<{
  back: []
}>()

const router = useRouter()

function handleBack() {
  emit('back')
  if (window.history.length > 1) {
    router.back()
  } else {
    void router.replace(props.fallbackPath)
  }
}
</script>

<template>
  <k-page class="ios-page flex-1 min-h-dvh flex flex-col !bg-background text-foreground" :class="showBack ? 'm-shell-fixed' : 'm-root-page'">
    <header class="ios-navbar sticky top-0 z-20 safe-top">
      <div class="m-navbar-row flex items-center justify-between gap-2">
        <div class="flex items-center gap-2 min-w-0 flex-1">
          <slot name="left">
            <button
              v-if="showBack"
              type="button"
              class="ios-back inline-flex items-center justify-center w-11 h-11 -ml-2 rounded-full text-primary active:bg-accent transition-colors"
              aria-label="返回"
              @click="handleBack"
            >
              <ChevronLeft :size="20" />
            </button>
          </slot>
          <slot name="title">
            <h1 class="m-nav-title tracking-tight truncate">{{ title }}</h1>
          </slot>
        </div>
        <div class="flex items-center gap-1 shrink-0">
          <slot name="right" />
        </div>
      </div>
      <slot name="subheader" />
    </header>

    <main class="flex-1 min-h-0 flex flex-col" :class="padded ? 'm-page py-4' : ''" :data-page-scroll="showBack ? '' : undefined">
      <slot />
    </main>

    <div v-if="$slots.footer" class="m-page-footer ios-navbar sticky bottom-0 z-20 safe-bottom">
      <slot name="footer" />
    </div>
  </k-page>
</template>
