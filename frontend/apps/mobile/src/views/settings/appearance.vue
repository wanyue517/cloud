<script setup lang="ts">
import IosSwitch from '@/components/ios/IosSwitch.vue'
import { Check, Moon, Sun, SunMoon } from '@lucide/vue'
import { accentColors, theme, type ColorMode } from '@repo/ui/theme'
import { MobileShell } from '@/components/common'

const colorModes: { id: ColorMode; label: string; icon: typeof Sun }[] = [
  { id: 'system', label: '跟随系统', icon: SunMoon },
  { id: 'light', label: '浅色', icon: Sun },
  { id: 'dark', label: '深色', icon: Moon },
]

const accentOptions: { key: keyof typeof accentColors; name: string; color: string }[] = [
  { key: 'blue', name: '海蓝', color: accentColors.blue },
  { key: 'violet', name: '紫罗兰', color: accentColors.violet },
  { key: 'green', name: '森林', color: accentColors.green },
  { key: 'rose', name: '玫瑰', color: accentColors.rose },
  { key: 'orange', name: '暖橙', color: accentColors.orange },
]

function setMode(mode: ColorMode) {
  theme.mode = mode
}

function setAccent(key: keyof typeof accentColors) {
  theme.accent = key
}
</script>

<template>
  <MobileShell title="主题与外观" fallback-path="/me" padded>
    <div class="space-y-5">
      <!-- 明暗模式 -->
      <section class="m-panel space-y-3">
        <h2 class="text-sm font-semibold text-foreground">颜色模式</h2>
        <div class="grid grid-cols-3 gap-2.5">
          <button
            v-for="item in colorModes"
            :key="item.id"
            :aria-pressed="theme.mode === item.id"
            type="button"
            class="mobile-option-control gap-1 rounded-lg border px-1 text-xs font-medium transition-colors"
            :class="
              theme.mode === item.id
                ? 'border-primary bg-primary/10 text-primary'
                : 'border-border bg-background text-muted-foreground'
            "
            @click="setMode(item.id)"
          >
            <component :is="item.icon" :size="16" />
            <span>{{ item.label }}</span>
          </button>
        </div>
        <div class="m-appearance-preview" aria-label="主题效果预览">
          <button type="button" class="m-theme-light" :aria-pressed="theme.mode === 'light'" @click="setMode('light')">
            <span>月光 · 浅色</span><span class="m-theme-sample" aria-hidden="true" />
          </button>
          <button type="button" class="m-theme-dark" :aria-pressed="theme.mode === 'dark'" @click="setMode('dark')">
            <span>静夜 · 深色</span><span class="m-theme-sample" aria-hidden="true" />
          </button>
        </div>
      </section>

      <!-- 强调色 -->
      <section class="m-panel space-y-3">
        <h2 class="text-sm font-semibold text-foreground">主题强调色</h2>
        <div class="grid grid-cols-5 gap-2">
          <button
            v-for="opt in accentOptions"
            :key="opt.key"
            :aria-pressed="theme.accent === opt.key"
            type="button"
            class="flex flex-col items-center gap-1.5 py-1"
            @click="setAccent(opt.key)"
          >
            <span
              class="flex h-10 w-10 items-center justify-center rounded-full text-white transition-transform"
              :class="theme.accent === opt.key ? 'scale-110 ring-2 ring-offset-2 ring-primary ring-offset-card' : ''"
              :style="{ backgroundColor: opt.color }"
            >
              <Check v-if="theme.accent === opt.key" :size="16" :stroke-width="2.5" />
            </span>
            <span class="text-xs" :class="theme.accent === opt.key ? 'text-foreground font-medium' : 'text-muted-foreground'">
              {{ opt.name }}
            </span>
          </button>
        </div>
      </section>

      <!-- 界面密度 -->
      <section class="ios-card rounded-2xl border border-border bg-card px-4 py-3.5 flex items-center justify-between gap-3">
        <div>
          <p class="text-sm font-medium text-foreground">紧凑布局</p>
          <p class="text-xs text-muted-foreground mt-0.5">缩小列表间距以在单屏展示更多文件</p>
        </div>
        <IosSwitch v-model="theme.compact" size="22px" />
      </section>
    </div>
  </MobileShell>
</template>
