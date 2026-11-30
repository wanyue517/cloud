import { createApp } from 'vue'
import '@/styles/index.css'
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

async function loadStartupState() {
  let timer: ReturnType<typeof setTimeout> | undefined
  try {
    return await Promise.race([
      (async () => {
        await hydrateNativeTokenStorage()
        return hydrateServerOriginFromNative()
      })(),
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
  initNetworkGuard()

  createApp(App).use(router).mount('#app')
}

void bootstrap().catch(() => {
  const root = document.getElementById('app')
  if (!root) return
  const panel = document.createElement('main')
  panel.className = 'min-h-dvh flex flex-col items-center justify-center gap-4 px-6 bg-background text-foreground'
  const message = document.createElement('p')
  message.textContent = 'Cloudlane 启动失败，请重试'
  const retry = document.createElement('button')
  retry.className = 'rounded-xl bg-primary px-5 py-2.5 text-primary-foreground'
  retry.textContent = '重新启动'
  retry.onclick = () => window.location.reload()
  panel.append(message, retry)
  root.replaceChildren(panel)
})
