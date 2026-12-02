<script setup lang="ts">
import { useId } from 'vue'

withDefaults(
  defineProps<{
    variant?: 'list' | 'grid'
  }>(),
  { variant: 'list' },
)

const uid = useId().replace(/[^a-zA-Z0-9_-]/g, '')
const backGradId = `pf-back-${uid}`
const frontGradId = `pf-front-${uid}`
const rimGradId = `pf-rim-${uid}`
const shadowGradId = `pf-shadow-${uid}`
</script>

<template>
  <span
    class="inline-flex shrink-0 items-center justify-center select-none"
    :class="variant === 'grid' ? 'h-[94%] w-[94%]' : 'h-10 w-10'"
    aria-hidden="true"
  >
    <svg
      viewBox="0 0 120 96"
      fill="none"
      xmlns="http://www.w3.org/2000/svg"
      class="h-full w-full object-contain"
    >
      <defs>
        <linearGradient :id="backGradId" x1="18" y1="12" x2="98" y2="82" gradientUnits="userSpaceOnUse">
          <stop offset="0%" stop-color="#C7D6EE" />
          <stop offset="100%" stop-color="#94ACC9" />
        </linearGradient>
        <linearGradient :id="frontGradId" x1="16" y1="26" x2="104" y2="88" gradientUnits="userSpaceOnUse">
          <stop offset="0%" stop-color="#F4F7FC" />
          <stop offset="52%" stop-color="#E2ECFB" />
          <stop offset="100%" stop-color="#CBDDF6" />
        </linearGradient>
        <linearGradient :id="rimGradId" x1="14" y1="29" x2="106" y2="29" gradientUnits="userSpaceOnUse">
          <stop offset="0%" stop-color="#FFFFFF" stop-opacity="0.92" />
          <stop offset="50%" stop-color="#FFFFFF" stop-opacity="0.45" />
          <stop offset="100%" stop-color="#FFFFFF" stop-opacity="0.78" />
        </linearGradient>
        <radialGradient :id="shadowGradId" cx="0" cy="0" r="1" gradientUnits="userSpaceOnUse" gradientTransform="translate(60 88) scale(46 6)">
          <stop offset="0%" stop-color="#334155" stop-opacity="0.14" />
          <stop offset="100%" stop-color="#334155" stop-opacity="0" />
        </radialGradient>
      </defs>

      <!-- 与系统文件夹一致的柔光投影与外壳骨架 -->
      <ellipse cx="60" cy="88" rx="46" ry="5.5" :fill="`url(#${shadowGradId})`" />
      <path
        d="M12 24C12 16.8203 17.8203 11 25 11H43.4C46.55 11 49.52 12.46 51.45 14.95L54.9 19.4C56.45 21.4 58.84 22.58 61.37 22.58H95C102.18 22.58 108 28.4 108 35.58V73C108 80.1797 102.18 86 95 86H25C17.8203 86 12 80.1797 12 73V24Z"
        :fill="`url(#${backGradId})`"
      />
      <rect x="19" y="26.5" width="82" height="5" rx="2.5" fill="#64748B" fill-opacity="0.16" />
      <rect x="12" y="29" width="96" height="57" rx="13" :fill="`url(#${frontGradId})`" />
      <path
        d="M25 29.75H95C101.765 29.75 107.25 35.2345 107.25 42V43.5C107.25 36.7345 101.765 31.25 95 31.25H25C18.2345 31.25 12.75 36.7345 12.75 43.5V42C12.75 35.2345 18.2345 29.75 25 29.75Z"
        :fill="`url(#${rimGradId})`"
      />

      <!-- 居中柔和跃升返回箭头：与 Soft Minimalism 品牌蓝统一 -->
      <path
        d="M71 67H58.5C52.701 67 48 62.299 48 56.5V45"
        stroke="#2563EB"
        stroke-width="6.5"
        stroke-linecap="round"
        stroke-linejoin="round"
      />
      <path
        d="M39.5 53.5L48 44.5L56.5 53.5"
        stroke="#2563EB"
        stroke-width="6.5"
        stroke-linecap="round"
        stroke-linejoin="round"
      />
    </svg>
  </span>
</template>
