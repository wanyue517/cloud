<script setup lang="ts">
import { onMounted } from 'vue'
import { useRoute } from 'vue-router'
import { Cloud, Monitor } from '@lucide/vue'
import { loadSiteConfig, siteConfig } from '@/composables/useSiteConfig'
import { mapMobilePathToWeb, saveClientModePreference } from '@repo/drive-core/client-mode'
import { resolveServerAssetUrl } from '@/native/server-config'

defineProps<{
  title: string
  subtitle?: string
}>()

const route = useRoute()

onMounted(() => {
  void loadSiteConfig()
})

function switchToDesktop() {
  saveClientModePreference('desktop')
  window.location.assign(resolveServerAssetUrl(mapMobilePathToWeb(`/m${route.fullPath}`)))
}
</script>

<template>
  <main class="ios-auth min-h-dvh flex flex-col bg-background text-foreground px-6 safe-top safe-bottom">
    <div class="w-full max-w-sm mx-auto flex flex-col pt-14">
      <header class="mb-8 text-left">
        <div class="mb-6 flex h-16 w-16 items-center justify-center rounded-2xl bg-primary text-primary-foreground shadow-sm overflow-hidden">
          <img
            v-if="siteConfig.siteLogoUrl"
            :src="siteConfig.siteLogoUrl"
            :alt="siteConfig.siteName"
            class="h-full w-full object-contain"
          />
          <Cloud v-else :size="26" aria-hidden="true" />
        </div>
        <p class="text-xs font-medium tracking-wide text-muted-foreground">{{ siteConfig.siteName }}</p>
        <h1 class="mt-2 text-[34px] font-bold tracking-tight text-foreground">{{ title }}</h1>
        <p v-if="subtitle" class="mt-1.5 text-xs text-muted-foreground leading-relaxed">{{ subtitle }}</p>
      </header>

      <section class="ios-card ios-auth-form rounded-[28px] bg-card p-5">
        <slot />
      </section>

      <div v-if="$slots.footer" class="min-h-16 mt-6 text-center text-xs text-muted-foreground">
        <slot name="footer" />
      </div>
    </div>

    <footer class="mt-auto pt-10 pb-6 flex justify-center">
      <button
        type="button"
        class="inline-flex items-center gap-1.5 rounded-full px-3 py-1.5 text-xs text-muted-foreground active:bg-accent"
        @click="switchToDesktop"
      >
        <Monitor :size="14" />
        <span>切换到桌面版</span>
      </button>
    </footer>
  </main>
</template>
