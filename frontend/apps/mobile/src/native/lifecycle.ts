import { App as CapApp } from '@capacitor/app'
import { Network as CapNetwork } from '@capacitor/network'
import { StatusBar, Style } from '@capacitor/status-bar'
import { isNativeApp } from './platform'

const appStateSubscribers = new Set<(isActive: boolean) => void>()
let appStateInitialized = false
let appStatePrevious: boolean | undefined

function broadcastAppState(active: boolean) {
  if (appStatePrevious === active) return
  appStatePrevious = active
  for (const subscriber of appStateSubscribers) {
    try { subscriber(active) } catch { /* ignore */ }
  }
}

function ensureAppStateListeners() {
  if (appStateInitialized) return
  appStateInitialized = true

  if (!isNativeApp() && typeof document !== 'undefined') {
    const onVis = () => broadcastAppState(document.visibilityState === 'visible')
    const onFocus = () => { if (document.visibilityState === 'visible') broadcastAppState(true) }
    document.addEventListener('visibilitychange', onVis)
    window.addEventListener('focus', onFocus)
    window.addEventListener('pageshow', onFocus)
    return
  }

  if (isNativeApp()) {
    let checking = false
    const reconcile = () => {
      if (checking || appStatePrevious === true || (typeof document !== 'undefined' && document.visibilityState !== 'visible')) return
      checking = true
      void CapApp.getState().then(state => {
        if (appStatePrevious !== true && state.isActive) broadcastAppState(true)
      }).catch(() => undefined).finally(() => { checking = false })
    }
    if (typeof document !== 'undefined') {
      document.addEventListener('visibilitychange', reconcile)
      window.addEventListener('focus', reconcile)
    }
    void CapApp.addListener('appStateChange', ({ isActive }) => {
      broadcastAppState(isActive)
    }).catch(() => undefined)
    void CapApp.addListener('resume', () => {
      broadcastAppState(true)
    }).catch(() => undefined)
  }
}

/**
 * 统一监听前后台切换（全局单例监听器，避免多订阅者重复注册与轮询）：
 * - Capacitor 原生 App：订阅 App.addListener('appStateChange') / 'resume' + visibilitychange 兜底
 * - Web H5：监听 document.visibilitychange / focus / pageshow
 */
export function onAppStateChange(callback: (isActive: boolean) => void): () => void {
  ensureAppStateListeners()
  appStateSubscribers.add(callback)
  return () => {
    appStateSubscribers.delete(callback)
  }
}

export async function syncNativeStatusBar(isDark: boolean): Promise<void> {
  if (!isNativeApp()) return
  try {
    await StatusBar.setStyle({ style: isDark ? Style.Dark : Style.Light })
  } catch {
    // ignore on unsupported platforms
  }
}

export function subscribeNativeNetwork(
  callback: (connected: boolean, connectionType: string) => void,
): () => void {
  if (!isNativeApp()) return () => {}
  let removed = false
  let removeHandle: (() => Promise<void>) | null = null

  void CapNetwork.getStatus()
    .then((st) => {
      if (!removed) callback(st.connected, st.connectionType)
    })
    .catch(() => undefined)

  void CapNetwork.addListener('networkStatusChange', (st) => {
    if (!removed) callback(st.connected, st.connectionType)
  }).then((handle) => {
    if (removed) void handle.remove()
    else removeHandle = () => handle.remove()
  })

  return () => {
    removed = true
    if (removeHandle) void removeHandle()
  }
}
