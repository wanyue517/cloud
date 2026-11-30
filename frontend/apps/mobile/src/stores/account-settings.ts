import { reactive } from 'vue'
import { getAccessToken } from '@repo/session/auth'
import { fetchUserProfile, userState } from './user'
import { getServerOrigin } from '@/native/server-config'
import { loadPhotoBackupConfig, savePhotoBackupConfig, type PhotoBackupConfig } from '@/native/photo-backup'

export const accountBackupScope = (userId: string) => JSON.stringify([getServerOrigin(), userId])
export const backupSettings = reactive<{ scope: string; config: PhotoBackupConfig | null }>({ scope: '', config: null })
export function hydrateBackupSettings(userId: string) {
  const scope = accountBackupScope(userId)
  if (backupSettings.scope === scope && backupSettings.config) return backupSettings.config
  backupSettings.scope = scope
  backupSettings.config = loadPhotoBackupConfig(scope)
  return backupSettings.config
}
export function clearAccountSettings() { backupSettings.scope = ''; backupSettings.config = null }
export async function prepareMobileAccount() {
  if (!getAccessToken()) return null
  const server = getServerOrigin()
  const profile = userState.profile ?? await fetchUserProfile()
  if (!profile || !getAccessToken() || server !== getServerOrigin() || userState.profile?.id !== profile.id) return null
  hydrateBackupSettings(profile.id)
  return profile
}
export function updateBackupSettings(patch: Partial<PhotoBackupConfig>, scope = backupSettings.scope) {
  if (!scope) throw new Error('备份账号尚未初始化')
  const next = savePhotoBackupConfig(patch, scope)
  if (backupSettings.scope === scope) backupSettings.config = next
  return next
}
