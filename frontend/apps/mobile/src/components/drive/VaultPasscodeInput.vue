<script setup lang="ts">
import { computed, nextTick, onMounted, ref, watch } from 'vue'

const props = withDefaults(
  defineProps<{
    modelValue: string
    placeholder?: string
    disabled?: boolean
    autofocus?: boolean
    shakeKey?: number
    maxlength?: number
    ariaLabel?: string
  }>(),
  {
    placeholder: '输入私密密码',
    disabled: false,
    autofocus: true,
    shakeKey: 0,
    maxlength: 32,
    ariaLabel: '私密空间密码',
  },
)

const emit = defineEmits<{
  'update:modelValue': [value: string]
  submit: []
}>()

const inputRef = ref<HTMLInputElement | null>(null)
const focused = ref(false)
const shaking = ref(false)

const dotCount = computed(() => Math.min(props.modelValue.length, props.maxlength))

function focus() {
  if (props.disabled) return
  void nextTick(() => {
    inputRef.value?.focus({ preventScroll: true })
  })
}

function onInput(event: Event) {
  const target = event.target as HTMLInputElement
  emit('update:modelValue', target.value.slice(0, props.maxlength))
}

watch(
  () => props.shakeKey,
  (next, prev) => {
    if (!next || next === prev) return
    shaking.value = false
    requestAnimationFrame(() => {
      shaking.value = true
      setTimeout(() => {
        shaking.value = false
      }, 420)
    })
  },
)

watch(
  () => props.autofocus,
  (shouldFocus) => {
    if (shouldFocus) focus()
  },
)

onMounted(() => {
  if (props.autofocus) focus()
})

defineExpose({ focus })
</script>

<template>
  <div
    class="vault-passcode-stage relative flex min-h-[64px] w-full flex-col items-center justify-center px-3 py-3 select-none cursor-text"
    :class="{ 'vault-passcode-shake': shaking, 'opacity-60 pointer-events-none': disabled }"
    @click="focus"
  >
    <!-- 居中向两侧展开的圆点输入视觉层（非普通输入框形态） -->
    <div class="relative flex min-h-[30px] w-full items-center justify-center">
      <template v-if="dotCount > 0">
        <div class="flex max-w-full flex-wrap items-center justify-center gap-2.5 px-2" aria-hidden="true">
          <span
            v-for="idx in dotCount"
            :key="idx"
            class="vault-passcode-dot inline-block h-3 w-3 rounded-full bg-foreground"
          />
        </div>
      </template>
      <template v-else>
        <span class="inline-flex items-center justify-center gap-1 text-sm text-muted-foreground/75" aria-hidden="true">
          <span
            v-if="focused"
            class="vault-passcode-caret inline-block h-5 w-0.5 rounded-full bg-primary"
          />
          <span>{{ placeholder }}</span>
        </span>
      </template>
    </div>

    <!-- 底部居中扩散光条 -->
    <div class="relative mt-3 h-[2px] w-44 overflow-hidden rounded-full bg-border/60">
      <div
        class="mx-auto h-full rounded-full bg-primary transition-all duration-200"
        :style="{ width: focused ? (dotCount > 0 ? `${Math.min(100, 28 + dotCount * 10)}%` : '36%') : (dotCount > 0 ? '28%' : '0%') }"
      />
    </div>

    <!-- 透明原生输入层：承接系统键盘、自动聚焦、粘贴与回车，不显示普通输入框边框 -->
    <input
      ref="inputRef"
      :value="modelValue"
      type="password"
      :maxlength="maxlength"
      :disabled="disabled"
      :aria-label="ariaLabel"
      autocomplete="off"
      autocapitalize="off"
      autocorrect="off"
      spellcheck="false"
      enterkeyhint="go"
      class="absolute inset-0 h-full w-full cursor-text opacity-0 text-center text-[16px]"
      @input="onInput"
      @focus="focused = true"
      @blur="focused = false"
      @keydown.enter.prevent="emit('submit')"
    />
  </div>
</template>

<style scoped>
.vault-passcode-dot {
  animation: vault-dot-pop 160ms cubic-bezier(0.22, 1, 0.36, 1) both;
}

.vault-passcode-caret {
  animation: vault-caret-blink 1.05s ease-in-out infinite;
}

.vault-passcode-shake {
  animation: vault-shake 380ms cubic-bezier(0.36, 0.07, 0.19, 0.97) both;
}

@keyframes vault-dot-pop {
  0% {
    opacity: 0;
    transform: scale(0.35);
  }
  70% {
    opacity: 1;
    transform: scale(1.18);
  }
  100% {
    opacity: 1;
    transform: scale(1);
  }
}

@keyframes vault-caret-blink {
  0%, 100% {
    opacity: 1;
  }
  50% {
    opacity: 0.15;
  }
}

@keyframes vault-shake {
  10%, 90% {
    transform: translateX(-3px);
  }
  20%, 80% {
    transform: translateX(5px);
  }
  30%, 50%, 70% {
    transform: translateX(-6px);
  }
  40%, 60% {
    transform: translateX(6px);
  }
}
</style>
