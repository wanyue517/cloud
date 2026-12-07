import { reactive } from 'vue'
import { accountApi, type UserProfile } from '@/api/account'
import { normalizeErrorMessage } from '@repo/drive-core/errors'
import { setOfflineCacheScope } from '@/native/offline-cache'
export { computeQuotaState, type QuotaState } from '@/lib/quota'

export const userState = reactive<{
  profile: UserProfile | null
  loading: boolean
  error: string
}>({
  profile: null,
  loading: false,
  error: '',
})

let inflight: Promise<UserProfile | null> | null = null
let profileEpoch = 0

export async function fetchUserProfile(force = false): Promise<UserProfile | null> {
  if (userState.profile && !force) return userState.profile
  if (inflight) return inflight
  const epoch = profileEpoch

  userState.loading = true
  userState.error = ''
  inflight = accountApi
    .me()
    .then(profile => {
      if (epoch !== profileEpoch) return null
      userState.profile = profile
      setOfflineCacheScope(profile.id || '')
      return profile
    })
    .catch(err => {
      if (epoch !== profileEpoch) return null
      userState.error = normalizeErrorMessage(err, '获取用户信息失败')
      return userState.profile
    })
    .finally(() => {
      if (epoch === profileEpoch) { userState.loading = false; inflight = null }
    })

  return inflight
}

export function updateLocalProfile(patch: Partial<UserProfile>) {
  if (!userState.profile) return
  userState.profile = { ...userState.profile, ...patch }
}

export function clearUserProfile() {
  profileEpoch++
  inflight = null
  userState.loading = false
  userState.profile = null
  userState.error = ''
  setOfflineCacheScope('')
}
