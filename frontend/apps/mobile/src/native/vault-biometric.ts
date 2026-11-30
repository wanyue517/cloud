import { registerPlugin, Capacitor } from '@capacitor/core'
import { getAccessToken } from '@repo/session/auth'
import { mobileDriveApi, type UnlockPrivateResult } from '@/api/drive'
import { getServerOrigin } from './server-config'
import { loadSecurityLockPrefs } from './biometric'
import { userState } from '@/stores/user'
import { prepareMobileAccount } from '@/stores/account-settings'
import { showToast } from '@/lib/feedback'

interface VaultBridge {
  vaultDevice(): Promise<{ deviceId: string }>
  vaultStore(options: { scope: string; credential: string }): Promise<void>
  vaultRead(options: { scope: string }): Promise<{ credential: string }>
  vaultRemove(options: { scope: string }): Promise<void>
  vaultClear(): Promise<void>
}
const bridge = registerPlugin<VaultBridge>('LivePhoto')
let epoch = 0
export function supportsVaultBiometric() {
  return Capacitor.getPlatform() === 'ios' && getServerOrigin().startsWith('https://')
}
function scope() {
  const user = userState.profile?.id
  return user && getAccessToken() ? JSON.stringify([getServerOrigin(), user]) : ''
}
function guard(current: string, generation: number) {
  if (!current || current !== scope() || generation !== epoch) throw new Error('账号或安全状态已变化，请重新验证')
}
export function invalidateVaultAttempt() { epoch++ }
export async function clearVaultEnrollment() {
  epoch++
  if (Capacitor.getPlatform() === 'ios') await bridge.vaultClear()
}
export async function revokeVaultEnrollment() {
  epoch++
  const current = scope()
  if (Capacitor.getPlatform() !== 'ios' || !current) return
  // Always delete the local copy first; network revocation is additional.
  await bridge.vaultRemove({ scope: current })
  const { deviceId } = await bridge.vaultDevice()
  if (current === scope()) await mobileDriveApi.revokeVaultBiometric(deviceId)
}
export async function unlockVaultWithPassword(password: string, idle: number): Promise<UnlockPrivateResult> {
  if (!scope()) await prepareMobileAccount()
  const current = scope(), generation = epoch
  guard(current, generation)
  if (!supportsVaultBiometric() || !loadSecurityLockPrefs().biometricVaultEnabled || !current) {
    const result = await mobileDriveApi.unlockVault(password, idle)
    guard(current, generation)
    return result
  }
  let deviceId: string
  try { ({ deviceId } = await bridge.vaultDevice()) }
  catch {
    guard(current, generation)
    const result = await mobileDriveApi.unlockVault(password, idle)
    guard(current, generation)
    showToast('当前版本不支持面容凭证，已使用密码解锁')
    return result
  }
  guard(current, generation)
  const result = await mobileDriveApi.enrollVaultBiometric(password, deviceId, idle)
  guard(current, generation)
  try {
    await bridge.vaultStore({ scope: current, credential: result.credential })
    guard(current, generation)
    if (!loadSecurityLockPrefs().biometricVaultEnabled) throw new Error('面容解锁已关闭')
  } catch {
    await bridge.vaultRemove({ scope: current }).catch(() => {})
    if (current === scope()) await mobileDriveApi.revokeVaultBiometric(deviceId).catch(() => {})
    guard(current, generation)
    showToast('面容凭证保存失败，本次仍可使用密码解锁')
  }
  return result.session
}
export async function unlockVaultWithBiometric(idle: number): Promise<UnlockPrivateResult> {
  if (!supportsVaultBiometric() || !loadSecurityLockPrefs().biometricVaultEnabled) throw new Error('请先开启面容解锁，并使用密码完成一次授权')
  if (!scope()) await prepareMobileAccount()
  const current = scope(), generation = epoch
  guard(current, generation)
  const { deviceId } = await bridge.vaultDevice()
  guard(current, generation)
  const { credential } = await bridge.vaultRead({ scope: current })
  guard(current, generation)
  if (!loadSecurityLockPrefs().biometricVaultEnabled) throw new Error('面容解锁已关闭')
  try {
    const result = await mobileDriveApi.unlockVaultBiometric(credential, deviceId, idle)
    guard(current, generation)
    return result
  } catch (error) {
    if ((error as { httpStatus?: number }).httpStatus === 403) await bridge.vaultRemove({ scope: current }).catch(() => {})
    throw error
  }
}
