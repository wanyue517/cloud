import { Preferences } from '@capacitor/preferences'
import type { TokenStorage } from '@repo/session/auth'
import { isNativeApp } from './platform'

const MANAGED_KEYS = ['cloudlane.accessToken', 'cloudlane.refreshToken'] as const

const memoryCache = new Map<string, string>()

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

/**
 * 在 Capacitor 原生 App 启动挂载 Vue 前调用，将持久化在原生 Preferences 中的
 * Access / Refresh Token 预热到同步内存镜像，并与 localStorage 双向兜底，
 * 避免 iOS 冷启动桥接尚未就绪时读取失败而误跳登录页。
 */
export async function hydrateNativeTokenStorage(): Promise<void> {
  if (!isNativeApp()) return
  for (const key of MANAGED_KEYS) {
    const localVal = readLocalFallback(key)
    if (localVal) {
      memoryCache.set(key, localVal)
    }
    let nativeVal: string | null = null
    for (let attempt = 0; attempt < 2; attempt++) {
      try {
        const { value } = await Preferences.get({ key })
        if (value) {
          nativeVal = value
          break
        }
      } catch {
        if (attempt === 0) {
          await new Promise<void>(resolve => setTimeout(resolve, 60))
        }
      }
    }
    if (nativeVal) {
      memoryCache.set(key, nativeVal)
      if (nativeVal !== localVal) writeLocalFallback(key, nativeVal)
    } else if (localVal) {
      void Preferences.set({ key, value: localVal }).catch(() => undefined)
    }
  }
}

/**
 * 原生环境：同步读写内存镜像 + localStorage 同步兜底 + 异步落盘 @capacitor/preferences（无 Cookie Refresh 模式）。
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
      memoryCache.set(key, value)
      writeLocalFallback(key, value)
      void Preferences.set({ key, value }).catch(() => undefined)
    },
    removeItem(key: string): void {
      memoryCache.delete(key)
      removeLocalFallback(key)
      void Preferences.remove({ key }).catch(() => undefined)
    },
  }
}
