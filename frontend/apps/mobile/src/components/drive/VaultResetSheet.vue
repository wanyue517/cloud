<script setup lang="ts">
import { reactive, ref, watch } from 'vue'
import { Eye, EyeOff } from '@lucide/vue'
import { normalizeErrorMessage } from '@repo/drive-core/errors'
import { mobileDriveApi } from '@/api/drive'
import { BottomSheet } from '@/components/common'
import IosButton from '@/components/ios/IosButton.vue'
import { toast } from '@/lib/feedback'
import { revokeVaultEnrollment } from '@/native/vault-biometric'

const props = withDefaults(
  defineProps<{
    open: boolean
    title?: string
  }>(),
  {
    title: '重置私密空间密码',
  },
)

const emit = defineEmits<{
  'update:open': [value: boolean]
  'reset-success': [newPassword: string]
}>()

const form = reactive({
  loginPassword: '',
  newPassword: '',
  confirmPassword: '',
})
const showPwd = ref(false)
const saving = ref(false)
const error = ref('')

watch(
  () => props.open,
  (opened) => {
    if (opened) {
      form.loginPassword = ''
      form.newPassword = ''
      form.confirmPassword = ''
      error.value = ''
      showPwd.value = false
    }
  },
)

async function handleSubmit() {
  if (saving.value) return
  error.value = ''
  if (!form.loginPassword) {
    error.value = '请输入账号登录密码'
    return
  }
  if (form.newPassword.length < 4 || form.newPassword.length > 32) {
    error.value = '私密空间密码长度须为 4–32 位'
    return
  }
  if (form.newPassword !== form.confirmPassword) {
    error.value = '两次输入的新私密密码不一致'
    return
  }
  saving.value = true
  try {
    await mobileDriveApi.resetVaultPassword(form.loginPassword, form.newPassword)
    void revokeVaultEnrollment().catch(() => {})
    const nextPassword = form.newPassword
    emit('update:open', false)
    toast.success('私密空间密码已重置')
    emit('reset-success', nextPassword)
  } catch (err) {
    error.value = normalizeErrorMessage(err, '重置私密空间密码失败')
  } finally {
    saving.value = false
  }
}
</script>

<template>
  <BottomSheet :open="open" :title="title" initial-focus="input" max-height="86dvh" @update:open="emit('update:open', $event)">
    <form class="m-panel space-y-3.5" @submit.prevent="handleSubmit">
      <div class="flex items-center justify-between gap-2">
        <p class="text-xs text-muted-foreground">验证账号登录密码后可重新设置私密空间密码，并解除错误次数限制。</p>
        <button
          type="button"
          class="inline-flex shrink-0 items-center gap-1 text-xs text-muted-foreground"
          @click="showPwd = !showPwd"
        >
          <EyeOff v-if="showPwd" :size="14" />
          <Eye v-else :size="14" />
          <span>{{ showPwd ? '隐藏' : '显示' }}</span>
        </button>
      </div>

      <input
        v-model="form.loginPassword"
        aria-label="账号登录密码"
        :type="showPwd ? 'text' : 'password'"
        autocomplete="current-password"
        placeholder="请输入账号登录密码"
        class="w-full h-12 rounded-2xl border border-input bg-muted/40 px-3.5 text-sm text-foreground outline-none"
      />
      <input
        v-model="form.newPassword"
        aria-label="新的私密空间密码"
        :type="showPwd ? 'text' : 'password'"
        autocomplete="new-password"
        placeholder="新的私密空间密码（4–32 位）"
        class="w-full h-12 rounded-2xl border border-input bg-muted/40 px-3.5 text-sm text-foreground outline-none"
      />
      <input
        v-model="form.confirmPassword"
        aria-label="确认新的私密空间密码"
        :type="showPwd ? 'text' : 'password'"
        autocomplete="new-password"
        placeholder="再次输入新的私密空间密码"
        class="w-full h-12 rounded-2xl border border-input bg-muted/40 px-3.5 text-sm text-foreground outline-none"
      />

      <p v-if="error" role="alert" class="text-xs text-destructive">{{ error }}</p>

      <IosButton
        type="primary"
        block
        round
        native-type="submit"
        :loading="saving"
        loading-text="正在重置…"
        class="!h-11 !text-sm"
      >
        验证并重置私密密码
      </IosButton>
    </form>
  </BottomSheet>
</template>
