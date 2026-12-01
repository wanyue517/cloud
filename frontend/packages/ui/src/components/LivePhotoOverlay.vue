<script setup lang="ts">
import { nextTick, onBeforeUnmount, onMounted, ref, watch } from 'vue'

type State = { livePhoto: boolean; status: string; errorMessage?: string | null }
const props = defineProps<{
  identity: string
  inspect: (retry?: boolean) => Promise<State>
  address: () => Promise<string>
  controlsOffset?: string
  enabled?: boolean
  deferPlayback?: boolean
}>()
const emit = defineEmits<{ gesture: [suppressUntil: number] }>()
const anchor = ref<HTMLElement | null>(null)
const video = ref<HTMLVideoElement | null>(null)
const state = ref<State | null>(null)
const url = ref('')
const playing = ref(false)
let stage: HTMLElement | null = null
let generation = 0
let disposed = false
let held = false
let holdGeneration = 0
let ticketUntil = 0
let preparing: Promise<void> | undefined
let timer: ReturnType<typeof setTimeout> | undefined
let holdTimer: ReturnType<typeof setTimeout> | undefined
let startX = 0
let startY = 0
let pointerId: number | undefined
let suppressUntil = 0
let attempts = 0

function stop() {
  held = false
  if (suppressUntil > Date.now() + 700) {
    suppressUntil = Date.now() + 700
    emit('gesture', suppressUntil)
  }
  video.value?.pause()
  playing.value = false
}

async function prepare() {
  if (url.value && Date.now() < ticketUntil) return
  if (preparing) return preparing
  const current = generation
  const pending = (async () => {
    const address = await props.address()
    if (current !== generation || disposed) return
    url.value = address
    ticketUntil = Date.now() + 25 * 60_000
    await nextTick()
    if (current === generation && !disposed) video.value?.load()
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
    if (result.status === 'READY') {
      if (!props.deferPlayback) await prepare()
    } else if (['PENDING', 'PROCESSING'].includes(result.status) && attempts++ < 150) {
      timer = setTimeout(() => { void inspect() }, 2000)
    }
  } catch {
    // Keep the photo unobstructed when live-photo metadata cannot be loaded.
  }
}

async function playHeld() {
  const current = generation
  const hold = holdGeneration
  try {
    if (state.value?.status !== 'READY') {
      clearTimeout(timer)
      attempts = 0
      await inspect(state.value?.status === 'FAILED')
    }
    if (!held || hold !== holdGeneration || current !== generation || disposed || state.value?.status !== 'READY') return
    if (!url.value || Date.now() >= ticketUntil) await prepare()
    if (!held || hold !== holdGeneration || current !== generation || disposed || !video.value) return
    const player = video.value
    player.currentTime = 0
    playing.value = true
    await nextTick()
    if (!held || hold !== holdGeneration || current !== generation || disposed || !video.value) return
    await player.play()
    if (!held || hold !== holdGeneration || current !== generation || disposed) { player.pause(); return }
  } catch {
    if (current === generation && hold === holdGeneration && !disposed) {
      stop()
      url.value = ''
      ticketUntil = 0
    }
  }
}

function pointerDown(event: PointerEvent) {
  clearTimeout(holdTimer)
  if (!event.isPrimary || event.button !== 0) { pointerUp(); return }
  if (!state.value?.livePhoto || (event.target as Element).closest('button,input,a')) return
  pointerId = event.pointerId
  startX = event.clientX
  startY = event.clientY
  holdTimer = setTimeout(() => {
    held = true
    suppressUntil = Date.now() + 60_000
    emit('gesture', suppressUntil)
    void playHeld()
  }, 400)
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
  ticketUntil = 0
  url.value = ''
}

watch(() => [props.identity, props.enabled] as const, () => {
  generation++
  pointerUp()
  clearTimeout(timer)
  preparing = undefined
  url.value = ''
  ticketUntil = 0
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
      aria-label="实况照片"
    >
      <svg
        class="h-3.5 w-3.5 shrink-0"
        :class="{ 'animate-pulse': playing || state.status === 'PENDING' || state.status === 'PROCESSING' }"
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
    </span>
  </div>
</template>
