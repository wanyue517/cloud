export interface PrivateSessionMeta { expiresAt: string; idleMinutes: number }
interface Session { token: string; scope?: string; expiresAt: number; idleMs: number; timer?: ReturnType<typeof setTimeout> }
export interface PrivateSessionChange { reason: 'unlock' | 'lock' | 'expired' | 'touch'; scope?: string }
const scopes = new Map<string, Session>()
const privateSpaces = new Set<string>()
const listeners = new Set<(event: PrivateSessionChange) => void>()
let vault: Session | undefined

const SYNC_CHANNEL = 'cloudlane-private-session'
const SYNC_STORAGE_KEY = 'cloudlane.private.lock.sync'
const bc = typeof window !== 'undefined' && typeof window.BroadcastChannel === 'function'
  ? new window.BroadcastChannel(SYNC_CHANNEL)
  : null

function broadcastLock(scope?: string) {
  try { bc?.postMessage({ type: 'lock', scope: scope ?? null }) } catch { /* ignore */ }
  try {
    if (typeof localStorage !== 'undefined') {
      localStorage.setItem(SYNC_STORAGE_KEY, JSON.stringify({ scope: scope ?? null, ts: Date.now() }))
    }
  } catch { /* ignore */ }
}

function applyRemoteLock(scope?: string | null) {
  if (scope) {
    const session = scopes.get(scope)
    if (session) remove(session, 'lock')
    // 跨标签页锁定时同步清理全局 vault 令牌，防止其他标签页回退到 vault 形成“假锁定”
    if (vault) remove(vault, 'lock')
  } else {
    clearTimeout(vault?.timer)
    vault = undefined
    for (const session of scopes.values()) clearTimeout(session.timer)
    scopes.clear()
    notify('lock')
  }
}

if (bc) {
  bc.onmessage = event => {
    if (event.data?.type === 'lock') applyRemoteLock(event.data.scope)
  }
}
if (typeof window !== 'undefined') {
  window.addEventListener('storage', event => {
    if (event.key !== SYNC_STORAGE_KEY || !event.newValue) return
    try {
      const parsed = JSON.parse(event.newValue) as { scope?: string | null }
      applyRemoteLock(parsed.scope)
    } catch { /* ignore */ }
  })
}

function notify(reason: PrivateSessionChange['reason'], scope?: string) {
  for (const listener of listeners) listener({ reason, scope })
}
function remove(session: Session, reason: 'lock' | 'expired') {
  clearTimeout(session.timer)
  if (session.scope) {
    if (scopes.get(session.scope) !== session) return
    scopes.delete(session.scope)
  } else {
    if (vault !== session) return
    vault = undefined
  }
  notify(reason, session.scope)
}
function arm(session: Session) {
  clearTimeout(session.timer)
  if (!Number.isFinite(session.expiresAt)) return
  session.timer = setTimeout(() => remove(session, 'expired'), Math.max(0, session.expiresAt - Date.now()))
}
function make(token: string, scope?: string, meta?: PrivateSessionMeta): Session {
  const idleMs = meta && meta.idleMinutes > 0 ? meta.idleMinutes * 60_000 : 0
  const parsed = meta ? Date.parse(meta.expiresAt) : NaN
  return { token, scope, idleMs, expiresAt: Number.isFinite(parsed) ? parsed : idleMs ? Date.now() + idleMs : Infinity }
}
function valid(session?: Session): Session | undefined {
  if (session && session.expiresAt <= Date.now()) { remove(session, 'expired'); return }
  return session
}
export function onPrivateSessionChange(listener: (event: PrivateSessionChange) => void) {
  listeners.add(listener)
  return () => { listeners.delete(listener) }
}
export function trackPrivateSpace(spaceId: string) { if (spaceId) privateSpaces.add(spaceId) }
export function setVaultToken(token: string | null, meta?: PrivateSessionMeta) {
  clearTimeout(vault?.timer)
  vault = undefined
  if (token) {
    for (const session of scopes.values()) clearTimeout(session.timer)
    scopes.clear()
    vault = make(token, undefined, meta)
    arm(vault)
  }
  notify(token ? 'unlock' : 'lock')
}
export function setPrivateSpaceToken(spaceId: string, token: string, meta?: PrivateSessionMeta) {
  clearTimeout(scopes.get(spaceId)?.timer)
  const session = make(token, spaceId, meta)
  scopes.set(spaceId, session)
  trackPrivateSpace(spaceId)
  arm(session)
  notify('unlock', spaceId)
}
export function clearPrivateSpaceToken(spaceId?: string) {
  if (spaceId) {
    const session = scopes.get(spaceId)
    if (session) remove(session, 'lock')
    // 同步清理全局 vault 令牌，避免锁定私密空间后仍自动回退到全局令牌产生“假锁定”
    if (vault) remove(vault, 'lock')
    broadcastLock(spaceId)
  } else {
    clearTimeout(vault?.timer)
    vault = undefined
    for (const session of scopes.values()) clearTimeout(session.timer)
    scopes.clear()
    notify('lock')
    broadcastLock()
  }
}
export function getPrivateSpaceToken(spaceId?: string): string | undefined {
  return (spaceId ? valid(scopes.get(spaceId)) : undefined)?.token ?? valid(vault)?.token
}
export function hasVaultToken() { return !!valid(vault) }
export function isTrackedPrivateSpace(spaceId: string) { return privateSpaces.has(spaceId) }
export function resetPrivateSession() { clearPrivateSpaceToken(); privateSpaces.clear() }
export function hasPrivateSpaceToken(spaceId: string) { return !!getPrivateSpaceToken(spaceId) }
export function invalidatePrivateToken(token: string) {
  if (vault?.token === token) remove(vault, 'expired')
  for (const session of scopes.values()) if (session.token === token) remove(session, 'expired')
}
/** Match the server's sliding idle timeout; ordinary background polling must not keep a vault open. */
export function touchPrivateToken(token: string, spaceId: string | undefined, vaultAccess: boolean, startedAt: number) {
  const session = [...scopes.values(), ...(vault ? [vault] : [])].find(item => item.token === token)
  if (!session?.idleMs || (!vaultAccess && !(spaceId && privateSpaces.has(spaceId)))) return
  if (session.scope && session.scope !== spaceId) return
  const deadline = startedAt + session.idleMs
  if (deadline <= session.expiresAt) return
  session.expiresAt = deadline
  arm(session)
  notify('touch', session.scope)
}
