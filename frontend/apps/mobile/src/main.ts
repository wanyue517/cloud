import { createApp, watch } from 'vue'
import '@/styles/index.css'
import '@/styles/design-system.css'
import App from './App.vue'
import router from './router'
import { initMobileTheme, isDarkTheme } from '@/lib/theme-sync'
import { initNetworkGuard } from '@/lib/network'
import { setupSession } from '@repo/session/session'
import { mobileLoginUrl, safeMobileReturnPath } from '@repo/session/navigation'
import {
  buildApiBaseUrl,
  createNativeTokenStorage,
  getDefaultDeviceName,
  getSessionClientType,
  hydrateNativeTokenStorage,
  hydrateServerOriginFromNative,
  isNativeApp,
  syncNativeStatusBar,
} from '@/native'

import { clearPersistentCache, mobileThumbCache } from '@/lib/thumb-cache'
import { clearImagePreviewCaches } from '@/lib/image-preview-cache'
import { clearAllOfflineFiles } from '@/native/offline-cache'
import { stopAndCloseAudioPlayer } from '@/stores/audio-player'
import { onPrivateSessionChange } from '@repo/session/private-session'
import { clearPageScroll } from '@/lib/page-scroll'
import { clearUserProfile } from '@/stores/user'
import { clearAccountSettings, prepareMobileAccount } from '@/stores/account-settings'
import { clearVaultEnrollment, invalidateVaultAttempt } from '@/native/vault-biometric'
window.addEventListener('cloudlane-native-background', invalidateVaultAttempt)

window.addEventListener('cloudlane-session-reset', () => {
  void clearVaultEnrollment().catch(() => {})
  clearPageScroll(); clearUserProfile(); clearAccountSettings()
  mobileThumbCache.clear(); clearImagePreviewCaches(); stopAndCloseAudioPlayer(); void clearAllOfflineFiles()
})
onPrivateSessionChange(event => { if (event.reason === 'lock' || event.reason === 'expired') { mobileThumbCache.clear(); clearImagePreviewCaches(); clearPageScroll() } })
async function bootstrap() {
  await clearPersistentCache()
  await hydrateNativeTokenStorage()
  const serverOrigin = await hydrateServerOriginFromNative()

  setupSession(
    () => {
      const currentPath =
        router.currentRoute.value.fullPath ||
        window.location.pathname + window.location.search + window.location.hash
      const prefixed = currentPath.startsWith('/m')
        ? currentPath
        : `/m${currentPath.startsWith('/') ? currentPath : `/${currentPath}`}`
      if (isNativeApp()) {
        if (router.currentRoute.value.name !== 'mobile-login') {
          void router.replace({
            name: 'mobile-login',
            query: { redirect: safeMobileReturnPath(prefixed) },
          })
        }
        return
      }
      window.location.replace(mobileLoginUrl(prefixed))
    },
    {
      clientType: getSessionClientType(),
      deviceName: getDefaultDeviceName(),
      useHeaderRefresh: isNativeApp(),
      storage: createNativeTokenStorage(),
      baseURL: buildApiBaseUrl(serverOrigin),
    },
  )

  initMobileTheme()
  void syncNativeStatusBar(isDarkTheme.value)
  watch(isDarkTheme, dark => { void syncNativeStatusBar(dark) })
  initNetworkGuard()

  // Start account bootstrap before the router renders the first authenticated view.
  // The route guard and background runner share the same in-flight profile request.
  void prepareMobileAccount()
  const app = createApp(App).use(router)
  // Keep index.html boot-screen visible until the initial route resolves (bounded
  // so slow networks still render the app shell cleanly without double spinners).
  await Promise.race([
    router.isReady(),
    new Promise<void>(resolve => setTimeout(resolve, 1500)),
  ])
  app.mount('#app')
}

void bootstrap()
