<script setup lang="ts">
import { nextTick, onMounted, ref } from 'vue'
const props = defineProps<{ unlock: (password: string, minutes: number) => Promise<void>; leave: () => void }>()
const password = ref('')
const minutes = ref(15)
const busy = ref(false)
const error = ref('')
const input = ref<HTMLInputElement>()
const form = ref<HTMLFormElement>()
async function submit() {
  if (busy.value) return
  if (!password.value) { error.value = '请输入账号登录密码'; return }
  busy.value = true
  error.value = ''
  try { await props.unlock(password.value, minutes.value); password.value = '' }
  catch (cause) { error.value = cause instanceof Error ? cause.message : '解锁失败，请重试' }
  finally { busy.value = false }
}
function trapFocus(event: KeyboardEvent) {
  if (event.key !== 'Tab') return
  const controls = [...(form.value?.querySelectorAll<HTMLElement>('input:not(:disabled),select:not(:disabled),button:not(:disabled)') ?? [])]
  const first = controls[0], last = controls.at(-1)
  if (event.shiftKey && event.target === first) { event.preventDefault(); last?.focus() }
  else if (!event.shiftKey && event.target === last) { event.preventDefault(); first?.focus() }
}
onMounted(async () => { await nextTick(); input.value?.focus({ preventScroll: true }) })
</script>
<template>
  <form ref="form" class="private-lock-panel" role="dialog" aria-modal="true" aria-label="解锁私密空间" @submit.prevent="submit" @keydown.stop="trapFocus">
    <div class="private-lock-symbol" aria-hidden="true">
      <svg width="28" height="28" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7"><rect x="4" y="10" width="16" height="11" rx="3"/><path d="M8 10V6a4 4 0 0 1 8 0v4"/><path d="M12 14v3"/></svg>
    </div>
    <h2>私密内容已锁定</h2>
    <p class="private-lock-description">请验证当前账号的登录密码，解锁后继续访问。</p>
    <label>账号密码<input ref="input" v-model="password" type="password" autocomplete="current-password" placeholder="输入登录密码" :disabled="busy" /></label>
    <label>空闲自动锁定时间<select v-model.number="minutes" :disabled="busy"><option :value="15">15 分钟</option><option :value="30">30 分钟</option><option :value="60">60 分钟</option></select></label>
    <p v-if="error" class="private-lock-error" role="alert">{{ error }}</p>
    <button class="private-lock-unlock" type="submit" :disabled="busy">{{ busy ? '正在验证…' : '验证并解锁' }}</button>
    <button class="private-lock-leave" type="button" @click="props.leave">返回普通空间</button>
  </form>
</template>
