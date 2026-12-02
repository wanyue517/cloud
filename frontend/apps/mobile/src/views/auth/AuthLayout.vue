<script setup lang="ts">
import { onMounted } from 'vue'
import { useRoute } from 'vue-router'
import { Cloud, Monitor } from '@lucide/vue'
import { loadSiteConfig, siteConfig } from '@/composables/useSiteConfig'
import { mapMobilePathToWeb, saveClientModePreference } from '@repo/drive-core/client-mode'
import { resolveServerAssetUrl } from '@/native/server-config'
import moonlightCloud from '@/assets/illustrations/moonlight-cloud.webp'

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
  <main class="ios-auth min-h-dvh flex flex-col text-foreground px-5 safe-top safe-bottom">
    <div class="w-full max-w-sm mx-auto flex flex-col pt-10">
      <header class="m-auth-header mb-7 text-left relative">
        <div class="mb-5 flex h-14 w-14 items-center justify-center rounded-2xl bg-card shadow-sm overflow-hidden">
          <img
            v-if="siteConfig.siteLogoUrl"
            :src="siteConfig.siteLogoUrl"
            :alt="siteConfig.siteName"
            class="h-full w-full object-contain"
          />
          <Cloud v-else :size="26" aria-hidden="true" />
        </div>
        <p class="text-xs font-medium tracking-wide text-muted-foreground">{{ siteConfig.siteName }} · 私人的云端</p>
        <h1 class="mt-2 text-[28px] font-bold tracking-tight text-foreground">{{ title }}</h1>
        <div class="m-auth-intro">
          <p class="text-xs text-muted-foreground leading-relaxed">{{ subtitle || '照片、文件与每一次灵感，都在这里，安心等你。' }}</p>
          <img :src="moonlightCloud" alt="" class="m-auth-art" width="120" height="120" />
        </div>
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
