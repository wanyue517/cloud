import type { CapacitorConfig } from '@capacitor/cli'

const config: CapacitorConfig = {
  appId: 'com.wanyue.cloudlane',
  appName: 'Cloudlane',
  webDir: 'dist',
  ios: { contentInset: 'never', backgroundColor: '#f2f2f7' },
  backgroundColor: '#f2f2f7',
  server: {
    androidScheme: 'https',
    cleartext: true,
    allowNavigation: ['*'],
  },
  plugins: {
    StatusBar: {
      overlaysWebView: true,
    },
    SystemBars: { insetsHandling: 'css', initialViewportFitValueHint: 'cover' },
  },
}

export default config
