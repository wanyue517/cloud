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
const message = ref('')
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
  } catch (error) {
    if (current === generation && !disposed) message.value = error instanceof Error ? error.message : '实况暂时无法加载，请长按重试'
  }
}

async function playHeld() {
  const current = generation
  const hold = holdGeneration
  message.value = ''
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
      message.value = '实况暂时无法播放，请长按重试'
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
  message.value = '实况视频加载失败，请长按重试'
}

watch(() => [props.identity, props.enabled] as const, () => {
  generation++
  pointerUp()
  clearTimeout(timer)
  preparing = undefined
  url.value = ''
  ticketUntil = 0
  state.value = null
  message.value = ''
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
    class="pointer-events-none absolute left-3 z-30 max-w-xs text-white">
    <p v-if="message || state?.status === 'FAILED'" role="status" class="rounded-lg bg-black/75 p-2 text-xs">
      {{ message || state?.errorMessage || '实况处理失败，请长按重试' }}
    </p>
    <p v-else-if="state?.livePhoto && ['PENDING', 'PROCESSING'].includes(state.status)"
      role="status" class="rounded-lg bg-black/65 px-3 py-2 text-xs">正在准备实况…</p>
  </div>
</template>
