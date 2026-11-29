<script setup lang="ts">
import { nextTick, onBeforeUnmount, onMounted, ref } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import IosButton from '@/components/ios/IosButton.vue'
import { showToast } from '@/lib/feedback'
import { Camera, CheckCircle2, Loader2, Monitor } from '@lucide/vue'
import { normalizeErrorMessage } from '@repo/drive-core/errors'
import { request } from '@repo/session/request'
import { MobileShell } from '@/components/common'
import { isNativeApp } from '@/native/platform'

const route = useRoute()
const router = useRouter()

const qrId = ref('')
const markingScanned = ref(false)
const confirming = ref(false)
const confirmed = ref(false)
const errorText = ref('')

// Decode camera frames locally; WKWebView does not provide BarcodeDetector.
const scanning = ref(false)
const startingCamera = ref(false)
const cameraError = ref('')
const videoRef = ref<HTMLVideoElement | null>(null)
let mediaStream: MediaStream | null = null
let scanRaf = 0
let cameraSeq = 0
let disposed = false

function extractQrIdFromText(raw: string): string {
  const trimmed = raw.trim()
  if (!trimmed) return ''
  try {
    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      const url = new URL(trimmed)
      const q = url.searchParams.get('qrId')
      if (q) return q.trim()
    }
  } catch {
    // not a URL, treat as raw code
  }
  const match = /qrId=([A-Za-z0-9_-]+)/.exec(trimmed)
  if (match?.[1]) return match[1]
  return trimmed
}

function stopCamera() {
  cameraSeq += 1
  scanning.value = false
  startingCamera.value = false
  if (scanRaf) {
    cancelAnimationFrame(scanRaf)
    scanRaf = 0
  }
  if (mediaStream) {
    for (const track of mediaStream.getTracks()) track.stop()
    mediaStream = null
  }
  if (videoRef.value) videoRef.value.srcObject = null
}

async function markScanned(id: string) {
  errorText.value = ''
  markingScanned.value = true
  try {
    await request.post<void>(`/v1/auth/qr/${encodeURIComponent(id)}/scan`, undefined, { silent: true })
  } catch (err) {
    errorText.value = normalizeErrorMessage(err, '二维码已过期或无效，请在 PC 端刷新二维码')
  } finally {
    markingScanned.value = false
  }
}

onMounted(() => {
  const fromQuery = typeof route.query.qrId === 'string' ? route.query.qrId.trim() : ''
  if (fromQuery) {
    qrId.value = fromQuery
    void markScanned(fromQuery)
  } else if (isNativeApp()) {
    void startCameraScan()
  } else {
    void router.replace('/me')
  }
  document.addEventListener('visibilitychange', onVisibilityChange)
})

onBeforeUnmount(() => {
  disposed = true
  document.removeEventListener('visibilitychange', onVisibilityChange)
  stopCamera()
})

async function startCameraScan() {
  stopCamera()
  const seq = cameraSeq
  if (disposed || !isNativeApp()) return
  cameraError.value = ''
  scanning.value = true
  startingCamera.value = true
  try {
    const { default: decodeQr } = await import('jsqr')
    if (seq !== cameraSeq || disposed) return
    if (!navigator.mediaDevices?.getUserMedia) throw new Error('CAMERA_UNAVAILABLE')
    const stream = await navigator.mediaDevices.getUserMedia({
      video: { facingMode: { ideal: 'environment' }, width: { ideal: 1280 }, height: { ideal: 720 } },
      audio: false,
    })
    if (seq !== cameraSeq || disposed) {
      stream.getTracks().forEach(track => track.stop())
      return
    }
    mediaStream = stream
    await nextTick()
    const video = videoRef.value
    if (seq !== cameraSeq || disposed || !video) return
    video.srcObject = stream
    await video.play()
    if (seq !== cameraSeq || disposed) return
    startingCamera.value = false
    const canvas = document.createElement('canvas')
    const context = canvas.getContext('2d', { willReadFrequently: true })
    if (!context) throw new Error('CAMERA_UNAVAILABLE')
    let lastFrame = 0
    const tick = (now: number) => {
      if (!scanning.value || seq !== cameraSeq || disposed) return
      if (now - lastFrame >= 120 && video.readyState >= 2 && video.videoWidth && video.videoHeight) {
        lastFrame = now
        const scale = Math.min(1, 640 / Math.max(video.videoWidth, video.videoHeight))
        canvas.width = Math.round(video.videoWidth * scale)
        canvas.height = Math.round(video.videoHeight * scale)
        context.drawImage(video, 0, 0, canvas.width, canvas.height)
        const frame = context.getImageData(0, 0, canvas.width, canvas.height)
        const raw = decodeQr(frame.data, frame.width, frame.height, { inversionAttempts: 'dontInvert' })?.data
        if (raw) {
          const parsed = extractQrIdFromText(raw)
          if (parsed) {
            stopCamera()
            qrId.value = parsed
            void markScanned(parsed)
            return
          }
        }
      }
      scanRaf = requestAnimationFrame(tick)
    }
    scanRaf = requestAnimationFrame(tick)
  } catch (err) {
    if (seq !== cameraSeq || disposed) return
    stopCamera()
    const name = (err as { name?: string }).name
    cameraError.value = name === 'NotAllowedError' || name === 'PermissionDeniedError'
      ? '相机权限未开启，请在系统设置中允许 Cloudlane 使用相机后重试'
      : '无法打开相机，请检查相机权限，或关闭正在使用相机的其他应用后重试'
  }
}

function onVisibilityChange() {
  if (qrId.value || confirmed.value || !isNativeApp()) return
  if (document.hidden) stopCamera()
  else void startCameraScan()
}

async function confirmPcLogin() {
  if (!qrId.value || confirming.value || markingScanned.value) return
  confirming.value = true
  errorText.value = ''
  try {
    await request.post<void>(`/v1/auth/qr/${encodeURIComponent(qrId.value)}/confirm`)
    confirmed.value = true
    showToast('已授权 PC 端登录')
  } catch (err) {
    errorText.value = normalizeErrorMessage(err, '授权失败，二维码可能已过期')
  } finally {
    confirming.value = false
  }
}
</script>

<template>
  <MobileShell title="扫一扫" fallback-path="/me">
    <div class="flex-1 flex flex-col items-center justify-center px-5 py-8">
      <!-- 授权成功 -->
      <div
        v-if="confirmed"
        class="w-full max-w-sm rounded-3xl border border-border bg-card p-6 text-center space-y-4 shadow-xs"
      >
        <span class="mx-auto flex h-14 w-14 items-center justify-center rounded-2xl bg-emerald-500/10 text-emerald-600 dark:text-emerald-400">
          <CheckCircle2 :size="30" />
        </span>
        <h2 class="text-base font-semibold text-foreground">PC 端已确认登录</h2>
        <p class="text-xs text-muted-foreground">电脑浏览器将在 2 秒内自动进入 Cloudlane 网盘。</p>
        <IosButton block round type="primary" @click="router.replace('/home')">返回首页</IosButton>
      </div>

      <!-- 已识别 qrId：确认授权页 -->
      <div
        v-else-if="qrId"
        class="w-full max-w-sm rounded-3xl border border-border bg-card p-6 text-center space-y-4 shadow-xs"
      >
        <span class="mx-auto flex h-14 w-14 items-center justify-center rounded-2xl bg-primary/10 text-primary">
          <Monitor :size="28" />
        </span>
        <div class="space-y-1">
          <h2 class="text-base font-semibold text-foreground">确认登录 PC 端 Cloudlane？</h2>
          <p class="text-xs text-muted-foreground">请确认正在登录的电脑为您本人操作</p>
        </div>

        <p v-if="errorText" class="rounded-xl bg-destructive/10 px-3 py-2 text-xs text-destructive">
          {{ errorText }}
        </p>

        <div class="space-y-2 pt-1">
          <IosButton
            block
            round
            type="primary"
            :loading="confirming || markingScanned"
            :disabled="Boolean(errorText) || markingScanned"
            @click="confirmPcLogin"
          >
            确认登录 PC 端
          </IosButton>
          <IosButton
            block
            round
            plain
            @click="router.replace('/me')"
          >
            取消
          </IosButton>
        </div>
      </div>

      <!-- 进入页面即打开相机，不再经过输入确认码的中间步骤。 -->
      <div
        v-else
        class="w-full max-w-sm space-y-4"
      >
        <div class="text-center space-y-1.5">
          <h2 class="text-base font-semibold text-foreground">扫一扫登录电脑端</h2>
          <p class="text-xs text-muted-foreground">
            将电脑端 Cloudlane 登录二维码放入取景框
          </p>
        </div>

        <div class="relative overflow-hidden rounded-3xl bg-black aspect-[3/4]">
          <video v-if="scanning" ref="videoRef" autoplay playsinline muted class="h-full w-full object-cover" />
          <div v-if="startingCamera" class="absolute inset-0 flex flex-col items-center justify-center gap-3 text-white/80" role="status">
            <Loader2 :size="28" class="animate-spin" />
            <span class="text-sm">正在打开相机…</span>
          </div>
          <div v-else-if="scanning" class="pointer-events-none absolute inset-x-8 top-1/2 -translate-y-1/2 aspect-square rounded-2xl border-2 border-white/75 shadow-[0_0_0_999px_#00000040]" />
          <div v-else class="absolute inset-0 flex flex-col items-center justify-center gap-3 px-6 text-center text-white/80" role="status">
            <Camera :size="32" />
            <p class="text-sm leading-relaxed">{{ cameraError || '相机已暂停' }}</p>
          </div>
        </div>
        <IosButton v-if="!scanning && !startingCamera" block round type="primary" @click="startCameraScan">
          <span class="inline-flex items-center gap-1.5">
            <Camera :size="16" />
            <span>重新打开相机</span>
          </span>
        </IosButton>

      </div>
    </div>
  </MobileShell>
</template>
