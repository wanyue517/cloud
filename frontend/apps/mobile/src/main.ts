import { createApp, watch } from 'vue'
import '@/styles/index.css'
import '@/styles/design-system.css'
import App from './App.vue'
import router from './router'
import { initMobileTheme, isDarkTheme } from '@/lib/theme-sync'
import { initNetworkGuard } from '@/lib/network'
import { setupSession } from '@repo/session/session'
import { mobileLoginUrl } from '@repo/session/navigation'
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
      window.location.replace(mobileLoginUrl(window.location.pathname + window.location.search + window.location.hash))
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
  createApp(App).use(router).mount('#app')
}

void bootstrap()
