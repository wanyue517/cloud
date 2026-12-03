import { refreshSessionSingleFlight, request, setApiBaseUrl, setupRequest } from './request'
import { resetPrivateSession } from './private-session'

const LAST_REFRESH_AT_KEY = 'cloudlane.lastSessionRefreshAt'
let lastRefreshAtMemory = 0

function readLastRefreshAt(): number {
  if (lastRefreshAtMemory > 0) return lastRefreshAtMemory
  try {
    const raw = Number(globalThis.localStorage?.getItem(LAST_REFRESH_AT_KEY) ?? 0)
    if (Number.isFinite(raw) && raw > 0) {
      lastRefreshAtMemory = raw
      return raw
    }
  } catch { /* ignore */ }
  return 0
}

function markSessionRefreshed(now = Date.now()) {
  lastRefreshAtMemory = now
  try { globalThis.localStorage?.setItem(LAST_REFRESH_AT_KEY, String(now)) } catch { /* ignore */ }
  if (typeof window !== 'undefined') window.dispatchEvent(new Event('cloudlane-token-refreshed'))
}

function clearLastRefreshAt() {
  lastRefreshAtMemory = 0
  try { globalThis.localStorage?.removeItem(LAST_REFRESH_AT_KEY) } catch { /* ignore */ }
}

export function clearLocalSession() {
  clearAccessToken()
  clearRefreshToken()
  clearLastRefreshAt()
  clearSessionState()
}

function clearSessionState() {
  resetPrivateSession()
  if (typeof window !== 'undefined') window.dispatchEvent(new Event('cloudlane-session-reset'))
}
import {
  clearAccessToken,
  clearRefreshToken,
  configureTokenStorage,
  getAccessToken,
  getRefreshToken,
  saveAccessToken,
  saveRefreshToken,
  type TokenStorage,
} from './auth'

export type ClientType = 'WEB' | 'MOBILE_H5' | 'IOS' | 'ANDROID'

export interface SetupSessionOptions {
  clientType?: ClientType
  deviceName?: string
  storage?: TokenStorage
  useHeaderRefresh?: boolean
  baseURL?: string
  /**
   * Optional hook invoked inside the single-flight refresh lock before calling /v1/auth/refresh.
   * Native shells (e.g. iOS background photo backup) may have already rotated the refresh token;
   * syncing those tokens first prevents sending a revoked refresh token and getting logged out.
   */
  syncTokensBeforeRefresh?: () => Promise<boolean | void>
}

export function setupSession(onUnauthorized: () => void, options: SetupSessionOptions = {}) {
  if (options.storage) {
    configureTokenStorage(options.storage)
  }
  if (options.baseURL) {
    setApiBaseUrl(options.baseURL)
  }
  const defaultHeaders: Record<string, string> = {}
  if (options.clientType) defaultHeaders['X-Client-Type'] = options.clientType
  if (options.deviceName) defaultHeaders['X-Device-Name'] = options.deviceName

  setupRequest({
    defaultHeaders,
    getAccessToken,
    refreshAccessToken: async () => {
      const prevAccess = getAccessToken()
      if (options.syncTokensBeforeRefresh) {
        try {
          await options.syncTokensBeforeRefresh()
        } catch {
          // Best-effort sync from native background runner
        }
        const syncedAccess = getAccessToken()
        if (syncedAccess && syncedAccess !== prevAccess) {
          markSessionRefreshed()
          return syncedAccess
        }
      }
      const headers: Record<string, string> = { 'X-Requested-With': 'Cloudlane' }
      if (options.useHeaderRefresh) {
        const refreshToken = getRefreshToken()
        if (!refreshToken) return null
        headers['X-Refresh-Token'] = refreshToken
      }
      const result = await request.post<{ accessToken: string; refreshToken?: string }>('/v1/auth/refresh', undefined, {
        skipAuth: true,
        skipRefresh: true,
        silent: true,
        withCredentials: !options.useHeaderRefresh,
        headers,
      })
      saveAccessToken(result.accessToken)
      if (options.useHeaderRefresh && result.refreshToken) {
        saveRefreshToken(result.refreshToken)
      }
      markSessionRefreshed()
      return result.accessToken
    },
    onUnauthorized: () => {
      clearAccessToken()
      clearRefreshToken()
      clearLastRefreshAt()
      clearSessionState()
      onUnauthorized()
    },
  })
}

/**
 * 移动端主动静默续登：
 * 只要用户在 7 天滑动窗口内打开或切回前台，距离上次续登超过 minIntervalMs（默认 6 小时）
 * 或本地 Access Token 缺失时，通过单飞刷新锁静默刷新令牌，自动顺延 7 天有效期。
 * 遇到断网或服务端 5xx 时静默忽略，绝不踢下线。
 */
export async function keepSessionAlive(minIntervalMs = 6 * 60 * 60 * 1000): Promise<boolean> {
  const refreshToken = getRefreshToken()
  if (!refreshToken) return false
  const accessToken = getAccessToken()
  const elapsed = Date.now() - readLastRefreshAt()
  if (accessToken && elapsed < minIntervalMs) return true
  try {
    const token = await refreshSessionSingleFlight()
    return Boolean(token)
  } catch {
    return false
  }
}

export async function logout() {
  try {
    await request.post('/v1/auth/logout')
  } finally {
    clearAccessToken()
    clearRefreshToken()
    clearSessionState()
  }
}
