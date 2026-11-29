import { createApp, h, ref } from 'vue'
import LivePhotoOverlay from '@repo/ui/LivePhotoOverlay.vue'

// Deterministic browser fixture: exercise the real shared component without a login or database.
const identity = ref('photo-1')
let mode = 'ready'
let addressCalls = 0
let pendingAddress: ((value: string) => void) | undefined
Object.assign(window, {
  liveQA: {
    setMode(value: string) { mode = value; identity.value = `photo-${Date.now()}` },
    changePhoto() { identity.value = 'photo-next' },
    resolveAddress() { pendingAddress?.('/qa-live.mp4') },
    get addressCalls() { return addressCalls },
  },
})

createApp({
  setup() {
    return () => h('div', { style: 'position:relative;width:600px;height:500px;background:#222' }, [
      h(LivePhotoOverlay, {
        identity: identity.value,
        inspect: async () => ({ livePhoto: mode !== 'none', status: mode === 'none' ? 'NONE' : mode === 'pending' ? 'PROCESSING' : 'READY' }),
        address: async () => {
          addressCalls++
          if (mode === 'deferred') return new Promise<string>(resolve => { pendingAddress = resolve })
          if (mode === 'network') throw new Error('Fixture network failure')
          return '/qa-live.mp4'
        },
      }),
    ])
  },
}).mount('#app')
