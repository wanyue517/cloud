import { reactive } from 'vue'
import { request } from '@repo/session/request'
import { DEFAULT_LOGO_URL, resolveSiteName } from '@repo/ui/lib/brand'

export interface PublicOAuthProvider {
  providerCode: string
  displayName: string
}

export interface PublicSiteConfig {
  siteName: string
  siteDescription: string
  siteLogoUrl: string
  siteAnnouncement: string
  allowRegister: boolean
  requireEmailVerify: boolean
  allowPasswordLogin: boolean
  uploadChunkSizeMb: number
  uploadMaxFileMb: number
  clientUploadConcurrency: number
  clientDownloadConcurrency: number
  oauthProviders: PublicOAuthProvider[]
  loaded: boolean
}

const state = reactive<PublicSiteConfig>({
  siteName: '挽月云盘',
  siteDescription: '个人云端工作台',
  siteLogoUrl: DEFAULT_LOGO_URL,
  siteAnnouncement: '',
  allowRegister: true,
  requireEmailVerify: true,
  allowPasswordLogin: true,
  uploadChunkSizeMb: 4,
  uploadMaxFileMb: 10240,
  clientUploadConcurrency: 3,
  clientDownloadConcurrency: 3,
  oauthProviders: [],
  loaded: false,
})

let inflight: Promise<PublicSiteConfig> | null = null

export function useSiteConfig() {
  async function loadSiteConfig(force = false): Promise<PublicSiteConfig> {
    if (state.loaded && !force) return state
    if (!inflight) {
      inflight = request
        .get<Partial<PublicSiteConfig>>('/v1/public/site-config')
        .then(res => {
          state.siteName = resolveSiteName(res.siteName)
          state.siteDescription = res.siteDescription ?? '个人云端工作台'
          state.siteLogoUrl = res.siteLogoUrl || DEFAULT_LOGO_URL
          state.siteAnnouncement = res.siteAnnouncement || ''
          state.allowRegister = res.allowRegister ?? true
          state.requireEmailVerify = res.requireEmailVerify ?? true
          state.allowPasswordLogin = res.allowPasswordLogin ?? true
          state.uploadChunkSizeMb = Number(res.uploadChunkSizeMb) || 4
          state.uploadMaxFileMb = Number(res.uploadMaxFileMb) || 10240
          state.clientUploadConcurrency = Number(res.clientUploadConcurrency) || 3
          state.clientDownloadConcurrency = Number(res.clientDownloadConcurrency) || 3
          state.oauthProviders = Array.isArray(res.oauthProviders) ? res.oauthProviders : []
          state.loaded = true
          if (typeof document !== 'undefined' && state.siteName) {
            document.title = state.siteName
          }
          return state
        })
        .catch(() => {
          state.loaded = true
          return state
        })
        .finally(() => {
          inflight = null
        })
    }
    return inflight
  }

  return { siteConfig: state, loadSiteConfig }
}
