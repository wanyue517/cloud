import { Preferences } from '@capacitor/preferences'
import type { TokenStorage } from '@repo/session/auth'
import { isNativeApp } from './platform'

const ACCESS_KEY = 'cloudlane.accessToken'
const REFRESH_KEY = 'cloudlane.refreshToken'
const UPDATED_AT_KEY = 'cloudlane.tokenUpdatedAt'

const memoryCache = new Map<string, string>()
const pendingNativeWrites = new Set<Promise<void>>()

function trackNativeWrite(task: Promise<unknown>): void {
  const tracked = task.then(() => undefined, () => undefined).finally(() => {
    pendingNativeWrites.delete(tracked)
  })
  pendingNativeWrites.add(tracked)
}

export async function flushNativeTokenStorage(): Promise<void> {
  if (!isNativeApp() || pendingNativeWrites.size === 0) return
  await Promise.allSettled([...pendingNativeWrites])
}

function readLocalFallback(key: string): string | null {
  try {
    return globalThis.localStorage?.getItem(key) ?? null
  } catch {
    return null
  }
}

function writeLocalFallback(key: string, value: string): void {
  try {
    globalThis.localStorage?.setItem(key, value)
  } catch {
    // ignore storage quota errors
  }
}

function removeLocalFallback(key: string): void {
  try {
    globalThis.localStorage?.removeItem(key)
  } catch {
    // ignore storage errors
  }
}

function parseTimestamp(raw: string | null | undefined): number {
  const num = Number(raw ?? 0)
  return Number.isFinite(num) && num > 0 ? num : 0
}

async function readPreferenceWithRetry(key: string): Promise<string | null> {
  for (let attempt = 0; attempt < 2; attempt++) {
    try {
      const { value } = await Preferences.get({ key })
      return value ?? null
    } catch {
      if (attempt === 0) {
        await new Promise<void>(resolve => setTimeout(resolve, 60))
      }
    }
  }
  return null
}

/**
 * 在 Capacitor 原生 App 启动挂载 Vue 前调用，将持久化在原生 Preferences 中的
 * Access / Refresh Token 与 localStorage 按单调时间戳 `cloudlane.tokenUpdatedAt` 对齐：
 * 始终以时间戳更新的一对令牌为准，防止异步 Preferences.set 未落盘时旧原生令牌反向覆盖新令牌。
 */
export async function hydrateNativeTokenStorage(): Promise<void> {
  if (!isNativeApp()) return
  const localAccess = readLocalFallback(ACCESS_KEY)
  const localRefresh = readLocalFallback(REFRESH_KEY)
  const localUpdatedAt = parseTimestamp(readLocalFallback(UPDATED_AT_KEY))

  if (localAccess) memoryCache.set(ACCESS_KEY, localAccess)
  if (localRefresh) memoryCache.set(REFRESH_KEY, localRefresh)

  const [nativeAccess, nativeRefresh, nativeUpdatedAtRaw] = await Promise.all([
    readPreferenceWithRetry(ACCESS_KEY),
    readPreferenceWithRetry(REFRESH_KEY),
    readPreferenceWithRetry(UPDATED_AT_KEY),
  ])
  const nativeUpdatedAt = parseTimestamp(nativeUpdatedAtRaw)

  const hasLocal = Boolean(localAccess || localRefresh)
  const hasNative = Boolean(nativeAccess || nativeRefresh)

  if (!hasLocal && !hasNative) return

  // Prefer native pair when local is empty OR native has a strictly newer timestamp
  // (e.g. Swift background photo backup rotated tokens while app was suspended).
  // Otherwise preserve local pair (which was written synchronously before app kill)
  // and repair native Preferences to match.
  const useNative = hasNative && (!hasLocal || nativeUpdatedAt > localUpdatedAt)

  if (useNative) {
    if (nativeAccess) {
      memoryCache.set(ACCESS_KEY, nativeAccess)
      if (nativeAccess !== localAccess) writeLocalFallback(ACCESS_KEY, nativeAccess)
    }
    if (nativeRefresh) {
      memoryCache.set(REFRESH_KEY, nativeRefresh)
      if (nativeRefresh !== localRefresh) writeLocalFallback(REFRESH_KEY, nativeRefresh)
    }
    if (nativeUpdatedAt > 0) {
      writeLocalFallback(UPDATED_AT_KEY, String(nativeUpdatedAt))
    }
  } else {
    const syncTs = String(localUpdatedAt || Date.now())
    if (localAccess) {
      memoryCache.set(ACCESS_KEY, localAccess)
      if (localAccess !== nativeAccess) trackNativeWrite(Preferences.set({ key: ACCESS_KEY, value: localAccess }))
    }
    if (localRefresh) {
      memoryCache.set(REFRESH_KEY, localRefresh)
      if (localRefresh !== nativeRefresh) trackNativeWrite(Preferences.set({ key: REFRESH_KEY, value: localRefresh }))
    }
    writeLocalFallback(UPDATED_AT_KEY, syncTs)
    trackNativeWrite(Preferences.set({ key: UPDATED_AT_KEY, value: syncTs }))
  }
}

/**
 * 原生环境：同步读写内存镜像 + localStorage 同步兜底 + 可等待落盘的 @capacitor/preferences（无 Cookie Refresh 模式）。
 * Web H5 环境：继续使用 sessionStorage / localStorage 默认行为，零 Web 回归。
 */
export function createNativeTokenStorage(): TokenStorage | undefined {
  if (!isNativeApp()) return undefined
  return {
    getItem(key: string): string | null {
      const cached = memoryCache.get(key)
      if (cached) return cached
      const fallback = readLocalFallback(key)
      if (fallback) memoryCache.set(key, fallback)
      return fallback
    },
    setItem(key: string, value: string): void {
      const now = String(Date.now())
      memoryCache.set(key, value)
      writeLocalFallback(key, value)
      writeLocalFallback(UPDATED_AT_KEY, now)
      trackNativeWrite(Preferences.set({ key, value }))
      trackNativeWrite(Preferences.set({ key: UPDATED_AT_KEY, value: now }))
    },
    removeItem(key: string): void {
      memoryCache.delete(key)
      removeLocalFallback(key)
      trackNativeWrite(Preferences.remove({ key }))
      if (!memoryCache.has(ACCESS_KEY) && !memoryCache.has(REFRESH_KEY)) {
        removeLocalFallback(UPDATED_AT_KEY)
        trackNativeWrite(Preferences.remove({ key: UPDATED_AT_KEY }))
      }
    },
  }
}
