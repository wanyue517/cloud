import { createApp, watch } from 'vue'
import '@/styles/index.css'
import '@/styles/design-system.css'
import App from './App.vue'
import router from './router'
import { initMobileTheme, isDarkTheme } from '@/lib/theme-sync'
import { initNetworkGuard } from '@/lib/network'
import { keepSessionAlive, setupSession } from '@repo/session/session'
import { mobileLoginUrl, safeMobileReturnPath } from '@repo/session/navigation'
import {
  buildApiBaseUrl,
  createNativeTokenStorage,
  flushNativeTokenStorage,
  getDefaultDeviceName,
  getSessionClientType,
  hydrateNativeTokenStorage,
  hydrateServerOriginFromNative,
  isNativeApp,
  onAppStateChange,
  syncNativeStatusBar,
} from '@/native'
import { mergeNativeBackgroundCompletions } from '@/native/photo-backup-runner'

import { clearPersistentCache, mobileThumbCache, setDefaultPersistentThumbStore } from '@/lib/thumb-cache'
import { mobileMediaCache } from '@/lib/media-cache'
import { clearImagePreviewCaches } from '@/lib/image-preview-cache'
import { clearAllOfflineFiles } from '@/native/offline-cache'
import { stopAndCloseAudioPlayer } from '@/stores/audio-player'
import { onPrivateSessionChange } from '@repo/session/private-session'
import { clearPageScroll } from '@/lib/page-scroll'
import { clearUserProfile } from '@/stores/user'
import { clearAccountSettings, prepareMobileAccount } from '@/stores/account-settings'
import { clearVaultEnrollment, invalidateVaultAttempt } from '@/native/vault-biometric'
import { clearAllNativeManualUploads } from '@/native/live-photo'
window.addEventListener('cloudlane-native-background', invalidateVaultAttempt)

window.addEventListener('cloudlane-session-reset', () => {
  void clearVaultEnrollment().catch(() => {})
  void clearAllNativeManualUploads().catch(() => {})
  // 先清空离线缓存再清除用户 profile/scope，确保清理命中当前用户的 scoped key
  void clearAllOfflineFiles().catch(() => {})
  clearPageScroll(); clearUserProfile(); clearAccountSettings()
  mobileThumbCache.clear(); clearImagePreviewCaches(); stopAndCloseAudioPlayer()
})
onPrivateSessionChange(event => { if (event.reason === 'lock' || event.reason === 'expired') { mobileThumbCache.clear(); clearImagePreviewCaches(); clearPageScroll() } })
setDefaultPersistentThumbStore({
  get: (key) => mobileMediaCache.get('thumb', key),
  set: (key, blob) => mobileMediaCache.set('thumb', key, blob),
  clear: () => mobileMediaCache.clearCategory('thumb'),
})

const LEGACY_THUMB_MIGRATION_KEY = 'cloudlane:legacy-thumb-cache-migrated-v1'

async function loadStartupState() {
  let timer: ReturnType<typeof setTimeout> | undefined
  try {
    // Only clear legacy Cache Storage / v1 thumb DB once per device, non-blocking.
    try {
      if (!localStorage.getItem(LEGACY_THUMB_MIGRATION_KEY)) {
        localStorage.setItem(LEGACY_THUMB_MIGRATION_KEY, '1')
        void clearPersistentCache().catch(() => {})
      }
    } catch {
      // ignore storage errors
    }
    return await Promise.race([
      Promise.all([
        hydrateNativeTokenStorage(),
        hydrateServerOriginFromNative(),
      ]).then(([, origin]) => origin),
      new Promise<never>((_, reject) => {
        timer = setTimeout(() => reject(new Error('启动初始化超时')), 12000)
      }),
    ])
  } finally {
    if (timer) clearTimeout(timer)
  }
}

async function bootstrap() {
  const serverOrigin = await loadStartupState()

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
      syncTokensBeforeRefresh: isNativeApp() ? mergeNativeBackgroundCompletions : undefined,
      flushTokensAfterRefresh: isNativeApp() ? flushNativeTokenStorage : undefined,
    },
  )

  initMobileTheme()
  void syncNativeStatusBar(isDarkTheme.value)
  watch(isDarkTheme, dark => { void syncNativeStatusBar(dark) })
  initNetworkGuard()

  // 移动端 7 天滑动续登保活：冷启动与每次切回前台时先同步原生后台可能轮换的新令牌，
  // 再按需静默续登（6 小时节流），保证 1 周内使用过持续续期、永不下线。
  const renewMobileSession = async () => {
    if (!isNativeApp()) return
    await mergeNativeBackgroundCompletions()
    await keepSessionAlive()
  }
  if (isNativeApp()) {
    // Wait for any native background token rotation to sync into JS storage BEFORE the first
    // authenticated API request (/v1/me) fires, so we never send a revoked refresh token.
    await Promise.race([
      mergeNativeBackgroundCompletions(),
      new Promise<void>(resolve => setTimeout(resolve, 2000)),
    ])
    void keepSessionAlive()
    onAppStateChange(active => {
      if (active) void renewMobileSession()
    })
  }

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

void bootstrap().catch(() => {
  const root = document.getElementById('app')
  if (!root) return
  const panel = document.createElement('main')
  panel.className = 'min-h-dvh flex flex-col items-center justify-center gap-4 px-6 bg-background text-foreground'
  const message = document.createElement('p')
  message.textContent = '挽月云盘启动失败，请重试'
  const retry = document.createElement('button')
  retry.className = 'rounded-xl bg-primary px-5 py-2.5 text-primary-foreground'
  retry.textContent = '重新启动'
  retry.onclick = () => window.location.reload()
  panel.append(message, retry)
  root.replaceChildren(panel)
})
