<script setup lang="ts">
import { computed, nextTick, onBeforeUnmount, onMounted, ref, watch } from 'vue'

type State = { livePhoto: boolean; status: string; errorMessage?: string | null }
const props = defineProps<{
  identity: string
  inspect: (retry?: boolean) => Promise<State>
  address: () => Promise<string>
  /** Optional cached full-video blob loader; when provided, downloads & caches complete video before enabling long-press. */
  loadVideoBlob?: () => Promise<Blob | null>
  controlsOffset?: string
  enabled?: boolean
  deferPlayback?: boolean
}>()
const emit = defineEmits<{ gesture: [suppressUntil: number] }>()

const anchor = ref<HTMLElement | null>(null)
const video = ref<HTMLVideoElement | null>(null)
const state = ref<State | null>(null)
const url = ref('')
const urlIsBlob = ref(false)
const playing = ref(false)
const videoLoading = ref(false)
const videoReady = ref(false)

let stage: HTMLElement | null = null
let generation = 0
let disposed = false
let held = false
let holdGeneration = 0
let preparing: Promise<void> | undefined
let timer: ReturnType<typeof setTimeout> | undefined
let holdTimer: ReturnType<typeof setTimeout> | undefined
let startX = 0
let startY = 0
let pointerId: number | undefined
let suppressUntil = 0
let attempts = 0

const isPreparingLive = computed(() => {
  if (!state.value?.livePhoto) return false
  if (['PENDING', 'PROCESSING'].includes(state.value.status)) return true
  if (state.value.status === 'READY' && (!videoReady.value || videoLoading.value)) return true
  return false
})

function revokeBlobUrl() {
  if (urlIsBlob.value && url.value) {
    URL.revokeObjectURL(url.value)
  }
  url.value = ''
  urlIsBlob.value = false
}

function stop() {
  held = false
  if (suppressUntil > Date.now() + 700) {
    suppressUntil = Date.now() + 700
    emit('gesture', suppressUntil)
  }
  video.value?.pause()
  playing.value = false
}

async function fetchFullVideoBlob(): Promise<Blob | null> {
  if (props.loadVideoBlob) {
    return props.loadVideoBlob()
  }
  const streamAddress = await props.address()
  if (!streamAddress) return null
  const res = await fetch(streamAddress, { credentials: 'include' })
  if (!res.ok) throw new Error(`HTTP ${res.status}`)
  const blob = await res.blob()
  return blob.size > 0 ? blob : null
}

async function prepareCompleteVideo() {
  if (videoReady.value && url.value) return
  if (preparing) return preparing
  const current = generation
  videoLoading.value = true
  videoReady.value = false
  const pending = (async () => {
    try {
      const blob = await fetchFullVideoBlob()
      if (current !== generation || disposed) return
      if (!blob || blob.size === 0) return
      revokeBlobUrl()
      url.value = URL.createObjectURL(blob)
      urlIsBlob.value = true
      await nextTick()
      if (current !== generation || disposed) return
      const el = video.value
      if (el) {
        await new Promise<void>((resolve) => {
          let done = false
          const finish = () => {
            if (done) return
            done = true
            clearTimeout(guard)
            el.removeEventListener('loadeddata', finish)
            el.removeEventListener('canplaythrough', finish)
            el.removeEventListener('error', finish)
            resolve()
          }
          const guard = setTimeout(finish, 1500)
          el.addEventListener('loadeddata', finish)
          el.addEventListener('canplaythrough', finish)
          el.addEventListener('error', finish)
          el.load()
          if (el.readyState >= 2) finish()
        })
      }
      if (current === generation && !disposed && url.value) {
        videoReady.value = true
      }
    } catch {
      // Keep videoReady false so user cannot trigger broken playback.
    } finally {
      if (current === generation && !disposed) {
        videoLoading.value = false
      }
    }
  })()
  preparing = pending
  try { await pending }
  finally { if (preparing === pending) preparing = undefined }
}

async function inspect(retry = false) {
  const current = generation
  try {
    const result = await props.inspect(retry)
    if (current !== generation || disposed) return
    state.value = result
    if (result.livePhoto && result.status === 'READY') {
      void prepareCompleteVideo()
    } else if (result.livePhoto && ['PENDING', 'PROCESSING'].includes(result.status) && attempts++ < 150) {
      timer = setTimeout(() => { void inspect() }, 2000)
    }
  } catch {
    // Keep the photo unobstructed when live-photo metadata cannot be loaded.
  }
}

async function playHeld() {
  const current = generation
  const hold = holdGeneration
  if (!videoReady.value || !url.value || !video.value) return
  try {
    const player = video.value
    player.currentTime = 0
    playing.value = true
    await nextTick()
    if (!held || hold !== holdGeneration || current !== generation || disposed || !video.value) return
    await player.play()
    if (!held || hold !== holdGeneration || current !== generation || disposed) {
      player.pause()
      return
    }
  } catch {
    if (current === generation && hold === holdGeneration && !disposed) {
      stop()
    }
  }
}

function pointerDown(event: PointerEvent) {
  clearTimeout(holdTimer)
  if (!event.isPrimary || event.button !== 0) { pointerUp(); return }
  // 只有实况视频完整加载就绪后才允许长按播放；加载中禁止长按查看。
  if (!state.value?.livePhoto || !videoReady.value || (event.target as Element).closest('button,input,a')) return
  pointerId = event.pointerId
  startX = event.clientX
  startY = event.clientY
  holdTimer = setTimeout(() => {
    if (!videoReady.value) return
    held = true
    suppressUntil = Date.now() + 60_000
    emit('gesture', suppressUntil)
    void playHeld()
  }, 360)
}
function pointerMove(event: PointerEvent) {
  if (event.pointerId === pointerId && Math.hypot(event.clientX - startX, event.clientY - startY) > 8) pointerUp()
}
function pointerUp() {
  holdGeneration++
  clearTimeout(holdTimer)
  pointerId = undefined
  if (held) {
    suppressUntil = Date.now() + 700
    emit('gesture', suppressUntil)
  }
  stop()
}
function suppressClick(event: Event) {
  if (Date.now() < suppressUntil) { event.preventDefault(); event.stopPropagation() }
}
function mediaError() {
  stop()
  videoReady.value = false
  revokeBlobUrl()
}

watch(() => [props.identity, props.enabled] as const, () => {
  generation++
  pointerUp()
  clearTimeout(timer)
  preparing = undefined
  videoLoading.value = false
  videoReady.value = false
  revokeBlobUrl()
  state.value = null
  attempts = 0
  suppressUntil = 0
  if (props.enabled !== false) void inspect()
}, { immediate: true })

onMounted(() => {
  stage = anchor.value?.parentElement ?? null
  stage?.addEventListener('pointerdown', pointerDown, true)
  stage?.addEventListener('pointermove', pointerMove, true)
  stage?.addEventListener('click', suppressClick, true)
  stage?.addEventListener('contextmenu', suppressClick, true)
  window.addEventListener('pointerup', pointerUp, true)
  window.addEventListener('pointercancel', pointerUp, true)
  window.addEventListener('blur', pointerUp)
})
onBeforeUnmount(() => {
  disposed = true
  generation++
  clearTimeout(timer)
  pointerUp()
  revokeBlobUrl()
  stage?.removeEventListener('pointerdown', pointerDown, true)
  stage?.removeEventListener('pointermove', pointerMove, true)
  stage?.removeEventListener('click', suppressClick, true)
  stage?.removeEventListener('contextmenu', suppressClick, true)
  window.removeEventListener('pointerup', pointerUp, true)
  window.removeEventListener('pointercancel', pointerUp, true)
  window.removeEventListener('blur', pointerUp)
})
</script>

<template>
  <video v-if="url" v-show="playing" ref="video" :src="url" muted playsinline preload="auto"
    disablepictureinpicture controlslist="nodownload noplaybackrate noremoteplayback"
    class="pointer-events-none absolute inset-0 z-20 h-full w-full bg-black object-contain"
    aria-label="实况照片" @ended="stop" @error="mediaError" />
  <div ref="anchor" :style="{ top: controlsOffset ?? '0.75rem' }"
    class="pointer-events-none absolute left-3 z-30 flex items-center gap-2 text-white">
    <span
      v-if="state?.livePhoto"
      class="inline-flex items-center gap-1.5 rounded-full border px-2.5 py-1 text-xs font-medium tracking-wide text-white backdrop-blur-md transition-colors"
      :class="playing ? 'border-white/40 bg-black/75' : 'border-white/15 bg-black/55'"
      role="status"
      :aria-label="isPreparingLive ? '实况照片加载中' : '实况照片'"
    >
      <svg
        class="h-3.5 w-3.5 shrink-0"
        :class="{ 'animate-pulse': playing }"
        viewBox="0 0 24 24"
        fill="none"
        stroke="currentColor"
        stroke-width="2"
        aria-hidden="true"
      >
        <circle cx="12" cy="12" r="9" stroke-dasharray="2.5 2.5" />
        <circle cx="12" cy="12" r="5" />
        <circle cx="12" cy="12" r="1.5" fill="currentColor" stroke="none" />
      </svg>
      <span>实况</span>
      <svg
        v-if="isPreparingLive"
        class="h-3 w-3 shrink-0 animate-spin text-white/85"
        viewBox="0 0 24 24"
        fill="none"
        aria-hidden="true"
      >
        <circle cx="12" cy="12" r="9" stroke="currentColor" stroke-opacity="0.28" stroke-width="3" />
        <path d="M21 12a9 9 0 0 0-9-9" stroke="currentColor" stroke-width="3" stroke-linecap="round" />
      </svg>
    </span>
  </div>
</template>
