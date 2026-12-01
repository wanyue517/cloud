<script setup lang="ts">
import { computed, onBeforeUnmount, onMounted } from 'vue'
import { useRoute } from 'vue-router'
import { kApp, kPreloader } from 'konsta/vue'
import FeedbackHost from '@/components/ios/FeedbackHost.vue'
import { navigation, retryNavigation } from '@/router/navigation'
import { isDarkTheme } from '@/lib/theme-sync'
import { loadSiteConfig } from '@/composables/useSiteConfig'
import AppSecurityOverlay from '@/components/common/AppSecurityOverlay.vue'
import FloatingAudioBar from '@/components/common/FloatingAudioBar.vue'
import OfflineBanner from '@/components/common/OfflineBanner.vue'
import PwaInstallBanner from '@/components/common/PwaInstallBanner.vue'
import UndoToast from '@/components/common/UndoToast.vue'
import UploadProgressCapsule from '@/components/common/UploadProgressCapsule.vue'
import { startMessagesBridge, stopMessagesBridge } from '@/stores/messages'
import { initUploadNetworkBridge } from '@/stores/uploads'

import { startPhotoBackupRunner } from '@/native/photo-backup-runner'
let stopBackupRunner: (() => void) | undefined
const route = useRoute()
const hasTabs = computed(() => Boolean(route.meta.tab))
onMounted(() => {
  initUploadNetworkBridge()
  stopBackupRunner = startPhotoBackupRunner()
  startMessagesBridge()
  void loadSiteConfig()
})

onBeforeUnmount(() => {
  stopMessagesBridge()
  stopBackupRunner?.()
})
</script>

<template>
  <k-app
    theme="ios"
    :dark="isDarkTheme"
    :safe-areas="false"
    class="mobile-app"
    :class="{ 'has-tabs': hasTabs }"
  >
    <OfflineBanner />
    <RouterView v-slot="{ Component, route }">
      <KeepAlive :include="route.meta.guestOnly ? [] : ['MobileTabLayout']" :max="1">
          <component :is="Component" v-if="Component" :key="route.matched[0]?.path" />
      </KeepAlive>
      <div
        v-if="!Component && !navigation.error"
        class="fixed inset-0 flex items-center justify-center bg-background text-muted-foreground"
        role="status"
        aria-label="正在加载"
      >
        <k-preloader class="!h-7 !w-7" />
      </div>
    </RouterView>
    <div v-if="navigation.visible && route.matched.length > 0" class="ios-route-status" role="status" aria-live="polite">
      <k-preloader class="!h-5 !w-5" /><span>正在打开…</span>
    </div>
    <div v-if="navigation.error" class="ios-route-status" role="alert">
      <span>页面加载失败</span
      ><button class="text-primary min-h-11 px-2" @click="retryNavigation">重试</button>
    </div>
    <FloatingAudioBar />
    <UploadProgressCapsule />
    <PwaInstallBanner />
    <UndoToast />
    <FeedbackHost />
    <AppSecurityOverlay />
  </k-app>
</template>
