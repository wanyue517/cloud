/** The built-in identity is bundled locally, including in offline native builds. */
export const BRAND_NAME = '挽月云盘'
export const DEFAULT_LOGO_URL = new URL('../assets/wanyue-logo.png', import.meta.url).href

export function resolveSiteName(value?: string | null): string {
  const name = value?.trim()
  return !name || /^(Cloudlane|Cloudlane 云端网盘|Cloudlane 个人云盘)$/i.test(name) ? BRAND_NAME : name
}
