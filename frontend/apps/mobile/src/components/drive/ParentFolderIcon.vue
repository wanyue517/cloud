<script setup lang="ts">
import { useId } from 'vue'

withDefaults(
  defineProps<{
    variant?: 'list' | 'grid'
  }>(),
  { variant: 'list' },
)

const uid = useId().replace(/[^a-zA-Z0-9_-]/g, '')
const bgGradId = `pf-bg-${uid}`
const cardGradId = `pf-card-${uid}`
const arrowGradId = `pf-arrow-${uid}`
const glowGradId = `pf-glow-${uid}`
</script>

<template>
  <span
    class="inline-flex shrink-0 items-center justify-center select-none"
    :class="variant === 'grid' ? 'h-14 w-14' : 'h-10 w-10'"
    aria-hidden="true"
  >
    <svg
      viewBox="0 0 64 64"
      fill="none"
      xmlns="http://www.w3.org/2000/svg"
      class="h-full w-full"
    >
      <defs>
        <linearGradient :id="bgGradId" x1="8" y1="6" x2="56" y2="58" gradientUnits="userSpaceOnUse">
          <stop offset="0%" stop-color="#EEF4FF" />
          <stop offset="100%" stop-color="#DCE8FF" />
        </linearGradient>
        <linearGradient :id="cardGradId" x1="16" y1="16" x2="52" y2="54" gradientUnits="userSpaceOnUse">
          <stop offset="0%" stop-color="#FFFFFF" stop-opacity="0.96" />
          <stop offset="100%" stop-color="#EBF2FF" stop-opacity="0.9" />
        </linearGradient>
        <linearGradient :id="arrowGradId" x1="20" y1="17" x2="45" y2="44" gradientUnits="userSpaceOnUse">
          <stop offset="0%" stop-color="#2563EB" />
          <stop offset="55%" stop-color="#3B82F6" />
          <stop offset="100%" stop-color="#06B6D4" />
        </linearGradient>
        <radialGradient :id="glowGradId" cx="0" cy="0" r="1" gradientUnits="userSpaceOnUse" gradientTransform="translate(26 22) rotate(45) scale(24)">
          <stop offset="0%" stop-color="#60A5FA" stop-opacity="0.28" />
          <stop offset="100%" stop-color="#60A5FA" stop-opacity="0" />
        </radialGradient>
      </defs>

      <!-- 底层柔和圆角画布 -->
      <rect x="4" y="4" width="56" height="56" rx="16" :fill="`url(#${bgGradId})`" />
      <rect x="4" y="4" width="56" height="56" rx="16" :fill="`url(#${glowGradId})`" />
      <rect x="4.75" y="4.75" width="54.5" height="54.5" rx="15.25" stroke="#3B82F6" stroke-opacity="0.14" stroke-width="1.5" />

      <!-- 上层微倾叠片：象征“上一层目录” -->
      <rect
        x="15"
        y="14"
        width="28"
        height="19"
        rx="6"
        transform="rotate(-7 15 14)"
        fill="#93C5FD"
        fill-opacity="0.42"
      />

      <!-- 前景悬浮卡片 -->
      <rect
        x="14"
        y="21"
        width="36"
        height="29"
        rx="9"
        :fill="`url(#${cardGradId})`"
        stroke="#FFFFFF"
        stroke-width="1.5"
      />

      <!-- 卡片右下角轻装饰点，平衡视觉重心 -->
      <circle cx="42" cy="42" r="2.2" fill="#93C5FD" fill-opacity="0.65" />

      <!-- 原创弧形跃升返回箭头：从当前层向上回跳至上一级 -->
      <path
        d="M36 42H29.5C25.3579 42 22 38.6421 22 34.5V23.5"
        :stroke="`url(#${arrowGradId})`"
        stroke-width="4.2"
        stroke-linecap="round"
        stroke-linejoin="round"
      />
      <path
        d="M15.8 29.2L22 22.8L28.2 29.2"
        :stroke="`url(#${arrowGradId})`"
        stroke-width="4.2"
        stroke-linecap="round"
        stroke-linejoin="round"
      />
    </svg>
  </span>
</template>
