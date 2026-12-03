import { App as CapApp } from '@capacitor/app'
import { Network as CapNetwork } from '@capacitor/network'
import { StatusBar, Style } from '@capacitor/status-bar'
import { isNativeApp } from './platform'

/**
 * 统一监听前后台切换：
 * - Capacitor 原生 App：订阅 App.addListener('appStateChange')
 * - Web H5：监听 document.visibilitychange
 */
export function onAppStateChange(callback: (isActive: boolean) => void): () => void {
  const cleanups: Array<() => void> = []
  let previous: boolean | undefined
  const notify = (active: boolean) => {
    if (previous === active) return
    previous = active
    callback(active)
  }

  if (!isNativeApp() && typeof document !== 'undefined') {
    const onVis = () => {
      notify(document.visibilityState === 'visible')
    }
    document.addEventListener('visibilitychange', onVis)
    const onFocus = () => { if (document.visibilityState === 'visible') notify(true) }
    window.addEventListener('focus', onFocus)
    window.addEventListener('pageshow', onFocus)
    cleanups.push(() => { window.removeEventListener('focus', onFocus); window.removeEventListener('pageshow', onFocus) })
    cleanups.push(() => document.removeEventListener('visibilitychange', onVis))
  }

  if (isNativeApp()) {
    let removed = false
    let checking = false
    const reconcile = () => {
      if (removed || checking || previous === true || document.visibilityState !== 'visible') return
      checking = true
      void CapApp.getState().then(state => {
        if (!removed && previous !== true && state.isActive && document.visibilityState === 'visible') notify(true)
      }).catch(() => undefined).finally(() => { checking = false })
    }
    const reconcileTimer = setInterval(reconcile, 1000)
    cleanups.push(() => clearInterval(reconcileTimer))
    void CapApp.addListener('appStateChange', ({ isActive }) => {
      if (!removed) notify(isActive)
    }).then((handle) => {
      if (removed) {
        void handle.remove()
      } else {
        cleanups.push(() => {
          void handle.remove()
        })
      }
    }).catch(() => undefined)
    void CapApp.addListener('resume', () => { if (!removed) notify(true) }).then(handle => {
      if (removed) void handle.remove()
      else cleanups.push(() => { void handle.remove() })
    }).catch(() => undefined)
    cleanups.push(() => {
      removed = true
    })
  }

  return () => {
    for (const fn of cleanups) {
      try {
        fn()
      } catch {
        // ignore
      }
    }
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
