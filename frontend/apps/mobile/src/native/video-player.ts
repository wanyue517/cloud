import { Capacitor, registerPlugin } from '@capacitor/core'

export interface NativeVideoPlayOptions {
  url: string
  title?: string
  mimeType?: string
  startPosition?: number
  resumePosition?: number
  playbackRate?: number
  originalUrl?: string
  originalMimeType?: string
}

export interface NativeVideoPlayResult {
  currentTime: number
  duration: number
  ended: boolean
  failed: boolean
  error?: string
}

interface NativeVideoBridge {
  playVideo(options: NativeVideoPlayOptions): Promise<NativeVideoPlayResult>
}

const nativeVideo = registerPlugin<NativeVideoBridge>('LivePhoto')

export function supportsNativeVideoPlayer(): boolean {
  return Capacitor.isNativePlatform() && Capacitor.getPlatform() === 'ios'
}

export async function openNativeVideoPlayer(
  options: NativeVideoPlayOptions,
): Promise<NativeVideoPlayResult> {
  return nativeVideo.playVideo(options)
}
