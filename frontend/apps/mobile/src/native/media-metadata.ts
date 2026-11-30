// Platform-neutral source metadata: IDs are scoped to the originating device.
export interface NativeMediaMetadata {
  platform: 'IOS' | 'ANDROID' | 'WEB' | 'DESKTOP'
  deviceId: string
  assetId: string
  originalFilename?: string
  takenAtMs?: number
  modifiedAtMs?: number
  width?: number
  height?: number
  durationMs?: number
  latitude?: number
  longitude?: number
  altitude?: number
  favorite?: boolean
  mediaSubtype?: 'PHOTO' | 'VIDEO' | 'LIVE' | 'SCREENSHOT' | 'PANORAMA' | 'OTHER'
  nativeFlags?: number
  albums?: { id: string; title: string }[]
}
export interface MediaSourceInput extends NativeMediaMetadata {
  spaceId: string
  nodeId: string
  versionId?: string
  sha256: string
}
