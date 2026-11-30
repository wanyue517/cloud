import { Capacitor, registerPlugin } from '@capacitor/core'
import { hasVaultToken } from '@repo/session/private-session'
interface PrivacyBridge {
  setPrivacyProtection(options: { enabled: boolean }): Promise<void>
  privacyReady(): Promise<void>
}
const ios = registerPlugin<PrivacyBridge>('LivePhoto')
const android = registerPlugin<PrivacyBridge>('FileExport')
function bridge() { return Capacitor.getPlatform() === 'ios' ? ios : android }
export async function syncNativePrivacy(enabled: boolean) {
  if (Capacitor.isNativePlatform()) await bridge().setPrivacyProtection({ enabled: enabled || hasVaultToken() }).catch(() => {})
}
export async function acknowledgeNativePrivacy() {
  if (Capacitor.isNativePlatform()) await bridge().privacyReady().catch(() => {})
}
