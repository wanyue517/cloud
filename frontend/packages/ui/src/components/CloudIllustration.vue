<script setup lang="ts">
import { computed, useId } from 'vue'
const props = withDefaults(defineProps<{ kind?: string; name?: string; mimeType?: string }>(), { kind: 'file', name: '', mimeType: '' })
const uid = useId()
const type = computed(() => {
  if (props.kind !== 'file') return props.kind
  const ext = props.name.split('.').pop()?.toLowerCase() || ''
  const mime = props.mimeType.toLowerCase()
  if (mime.startsWith('image/') || /^(png|jpe?g|gif|webp|heic|heif|avif|bmp|svg)$/.test(ext)) return 'image'
  if (mime.startsWith('video/') || /^(mp4|mov|mkv|avi|webm|m4v|flv|wmv|ogv)$/.test(ext)) return 'video'
  if (mime.startsWith('audio/') || /^(mp3|aac|flac|m4a|ogg|wav|opus)$/.test(ext)) return 'audio'
  if (ext === 'pdf' || mime === 'application/pdf') return 'pdf'
  if (/^(xls|xlsx|csv|ods)$/.test(ext) || mime.includes('spreadsheet')) return 'sheet'
  if (/^(ppt|pptx|odp)$/.test(ext) || mime.includes('presentation')) return 'slides'
  if (/^(zip|rar|7z|tar|gz|tgz|bz2|xz)$/.test(ext) || mime.includes('zip')) return 'archive'
  if (/^(js|ts|tsx|jsx|vue|java|py|go|rs|json|xml|yaml|yml|html|css|sql|sh|c|cpp|kt|php)$/.test(ext)) return 'code'
  if (/^(doc|docx|txt|md|rtf|odt|log)$/.test(ext) || mime.startsWith('text/')) return 'document'
  return 'generic'
})

// Vibrant, youthful soft-gradient palettes [topLeft, bottomRight, fold/accent]
const palettes: Record<string, [string, string, string]> = {
  image: ['#34D399', '#0EA5E9', '#E0F7FA'],
  video: ['#818CF8', '#EC4899', '#FCE7F3'],
  audio: ['#FB7185', '#F97316', '#FFEDD5'],
  document: ['#60A5FA', '#4F46E5', '#DBEAFE'],
  sheet: ['#34D399', '#059669', '#D1FAE5'],
  slides: ['#FBBF24', '#F97316', '#FEF3C7'],
  pdf: ['#F87171', '#E11D48', '#FFE4E6'],
  archive: ['#FBBF24', '#D97706', '#FEF3C7'],
  code: ['#22D3EE', '#6366F1', '#E0E7FF'],
  generic: ['#94A3B8', '#64748B', '#E2E8F0'],
}
const palette = computed(() => palettes[type.value] || palettes.generic!)
const gradId = computed(() => `ci-g-${uid}`)
const accentGradId = computed(() => `ci-a-${uid}`)
</script>
<template>
  <svg viewBox="0 0 96 96" fill="none" aria-hidden="true" focusable="false" class="cloud-illustration">
    <defs>
      <linearGradient :id="gradId" x1="12" y1="8" x2="84" y2="88" gradientUnits="userSpaceOnUse">
        <stop offset="0%" :stop-color="palette[0]" />
        <stop offset="100%" :stop-color="palette[1]" />
      </linearGradient>
      <linearGradient :id="accentGradId" x1="16" y1="12" x2="80" y2="84" gradientUnits="userSpaceOnUse">
        <stop offset="0%" stop-color="#6366F1" />
        <stop offset="100%" stop-color="#38BDF8" />
      </linearGradient>
    </defs>

    <!-- 私密保险箱 / 安全盾牌 -->
    <g v-if="type === 'vault' || type === 'shield'">
      <path d="M48 7C61 16 73 19 83 21V45C83 66 68 80 48 89C28 80 13 66 13 45V21C23 19 35 16 48 7Z" :fill="`url(#${accentGradId})`" />
      <path d="M48 15C58 22 66 25 75 27V45C75 61 63 72 48 80C33 72 21 61 21 45V27C30 25 38 22 48 15Z" fill="#FFFFFF" fill-opacity="0.22" />
      <rect x="33" y="43" width="30" height="25" rx="8" fill="#FFFFFF" />
      <path d="M40 43V37A8 8 0 0 1 56 37V43" stroke="#FFFFFF" stroke-width="5.5" stroke-linecap="round" />
      <circle cx="48" cy="54" r="3.5" fill="#4F46E5" />
      <path d="M48 56V61.5" stroke="#4F46E5" stroke-width="3" stroke-linecap="round" />
    </g>

    <!-- 空状态 / 搜索 / 回收站 / 离线 / 错误 / 不支持 -->
    <g v-else-if="type === 'empty' || type === 'search' || type === 'trash' || type === 'offline' || type === 'error' || type === 'unsupported'">
      <ellipse cx="48" cy="83" rx="30" ry="4" fill="#64748B" opacity=".14" />
      <g v-if="type === 'empty'">
        <path d="M10 28Q10 22 16 22H35L43 30H80Q86 30 86 36V71Q86 77 80 77H16Q10 77 10 71Z" fill="#60A5FA" />
        <rect x="30" y="13" width="36" height="38" rx="6" fill="#EFF6FF" />
        <path d="M39 24H57M39 31H53" stroke="#93C5FD" stroke-width="3.5" stroke-linecap="round" />
        <path d="M9 44Q9 39 14 39H82Q88 39 86 45L80 74Q79 78 74 78H20Q15 78 14 74Z" fill="#3B82F6" />
        <path d="M16 43H80" stroke="#93C5FD" stroke-width="2" stroke-linecap="round" opacity=".7" />
      </g>
      <g v-else-if="type === 'search'">
        <rect x="16" y="10" width="48" height="63" rx="10" fill="#E0E7FF" />
        <path d="M26 25H54M26 36H54M26 47H44" stroke="#818CF8" stroke-width="4" stroke-linecap="round" />
        <circle cx="62" cy="53" r="19" fill="#FFFFFF" fill-opacity=".9" stroke="#6366F1" stroke-width="5" />
        <path d="M76 67L87 78" stroke="#6366F1" stroke-width="7.5" stroke-linecap="round" />
      </g>
      <g v-else-if="type === 'trash'">
        <path d="M24 31H72L67 77Q66 80 62 80H34Q30 80 29 77Z" fill="#94A3B8" />
        <rect x="18" y="22" width="60" height="9" rx="4.5" fill="#64748B" />
        <path d="M39 22V16Q39 13 42 13H54Q57 13 57 16V22" stroke="#64748B" stroke-width="4" stroke-linejoin="round" />
        <path d="M38 43L40 66M48 43V66M58 43L56 66" stroke="#F1F5F9" stroke-width="4" stroke-linecap="round" />
      </g>
      <g v-else-if="type === 'offline'">
        <path d="M20 64C2 63 2 38 22 36C29 15 58 14 69 36C91 33 99 61 78 64Z" fill="#CBD5E1" />
        <path d="M36 42L64 70M64 42L36 70" stroke="#64748B" stroke-width="6.5" stroke-linecap="round" />
      </g>
      <g v-else-if="type === 'error'">
        <path d="M43 13Q48 5 53 13L86 70Q91 79 81 79H15Q5 79 10 70Z" fill="#F59E0B" />
        <path d="M48 33V52" stroke="#FFFBEB" stroke-width="6.5" stroke-linecap="round" />
        <circle cx="48" cy="65" r="4" fill="#FFFBEB" />
      </g>
      <g v-else>
        <rect x="16" y="10" width="64" height="76" rx="16" fill="#CBD5E1" />
        <path d="M38 40C38 29 58 29 58 40C58 49 48 48 48 56" stroke="#FFFFFF" stroke-width="5.5" stroke-linecap="round" />
        <circle cx="48" cy="67" r="3.5" fill="#FFFFFF" />
      </g>
    </g>

    <!-- 设备 / 手机 / 服务器 / 备份 -->
    <g v-else-if="type === 'device' || type === 'phone' || type === 'server' || type === 'backup'">
      <g v-if="type === 'device'">
        <rect x="8" y="16" width="80" height="52" rx="10" fill="#6366F1" />
        <rect x="14" y="22" width="68" height="40" rx="5" fill="#EEF2FF" />
        <path d="M40 68H56L60 79H70V83H26V79H36Z" fill="#6366F1" />
        <path d="M31 37H65M31 46H54" stroke="#818CF8" stroke-width="4" stroke-linecap="round" />
      </g>
      <g v-else-if="type === 'phone'">
        <rect x="26" y="7" width="44" height="82" rx="12" fill="#4F46E5" />
        <rect x="31" y="14" width="34" height="64" rx="6" fill="#EEF2FF" />
        <path d="M43 10.5H53" stroke="#C7D2FE" stroke-width="2.5" stroke-linecap="round" />
        <circle cx="48" cy="83" r="2.5" fill="#EEF2FF" />
      </g>
      <g v-else-if="type === 'server'">
        <rect x="15" y="12" width="66" height="72" rx="12" fill="#475569" />
        <g v-for="y in [19,40,61]" :key="y">
          <rect x="21" :y="y" width="54" height="15" rx="5" fill="#E2E8F0" />
          <circle cx="30" :cy="y+7.5" r="3" fill="#10B981" />
          <path :d="'M44 '+(y+7.5)+'H66'" stroke="#94A3B8" stroke-width="3" stroke-linecap="round" />
        </g>
      </g>
      <g v-else>
        <rect x="11" y="19" width="56" height="60" rx="14" fill="#34D399" />
        <path d="M17 58L32 40L44 51L53 42L62 58V71Q62 74 59 74H20Q17 74 17 71Z" fill="#ECFDF5" />
        <circle cx="49" cy="32" r="5.5" fill="#FDE047" />
        <path d="M49 60C36 58 36 42 51 40C55 26 75 26 80 40C95 40 96 60 82 60Z" fill="#60A5FA" />
        <path d="M65 65V46M57 54L65 46L73 54" stroke="#FFFFFF" stroke-width="4.5" stroke-linecap="round" stroke-linejoin="round" />
      </g>
    </g>

    <!-- 年轻化图片未加载插画：圆角渐变相框 + 山峦 + 暖阳 + 柔光 -->
    <g v-else-if="type === 'image'">
      <rect x="10" y="12" width="76" height="72" rx="20" :fill="`url(#${gradId})`" />
      <rect x="16" y="18" width="64" height="60" rx="14" fill="#FFFFFF" fill-opacity="0.16" />
      <circle cx="63" cy="34" r="9" fill="#FEF08A" />
      <circle cx="63" cy="34" r="13" fill="#FEF08A" fill-opacity="0.25" />
      <path d="M16 68L36 44Q40 39 45 44L57 56L65 47Q69 43 73 47L80 56V66Q80 78 68 78H28Q16 78 16 68Z" fill="#FFFFFF" fill-opacity="0.92" />
      <path d="M48 62L63 46Q67 42 71 46L80 57V66Q80 78 68 78H42Z" fill="#BAE6FD" fill-opacity="0.65" />
    </g>

    <!-- 年轻化视频未加载插画：圆角流光影院卡片 + 居中播放胶囊 + 胶片点缀 -->
    <g v-else-if="type === 'video'">
      <rect x="10" y="14" width="76" height="68" rx="20" :fill="`url(#${gradId})`" />
      <rect x="16" y="20" width="64" height="56" rx="14" fill="#FFFFFF" fill-opacity="0.14" />
      <!-- 顶部胶片微装饰 -->
      <circle cx="24" cy="27" r="2.2" fill="#FFFFFF" fill-opacity="0.7" />
      <circle cx="32" cy="27" r="2.2" fill="#FFFFFF" fill-opacity="0.45" />
      <rect x="60" y="24.5" width="14" height="5" rx="2.5" fill="#FFFFFF" fill-opacity="0.35" />
      <!-- 中心播放圆钮 -->
      <circle cx="48" cy="50" r="17" fill="#FFFFFF" fill-opacity="0.94" />
      <path d="M43.5 42.5L57 50L43.5 57.5Z" :fill="palette[1]" />
    </g>

    <!-- 年轻化音频插画：圆角渐变卡片 + 跃动音符波形 -->
    <g v-else-if="type === 'audio'">
      <rect x="12" y="12" width="72" height="72" rx="22" :fill="`url(#${gradId})`" />
      <circle cx="48" cy="48" r="24" fill="#FFFFFF" fill-opacity="0.16" />
      <path d="M44 61V34L64 29V55" stroke="#FFFFFF" stroke-width="5" stroke-linecap="round" stroke-linejoin="round" />
      <circle cx="37" cy="61" r="7" fill="#FFFFFF" />
      <circle cx="57" cy="55" r="7" fill="#FFFFFF" />
    </g>

    <!-- 其余文件类型：现代圆角渐变卡片 + 折角高光 + 极简居中图标 -->
    <g v-else>
      <path d="M24 10H56L78 32V76Q78 86 68 86H24Q14 86 14 76V20Q14 10 24 10Z" :fill="`url(#${gradId})`" />
      <path d="M56 10V24Q56 32 64 32H78Z" fill="#FFFFFF" fill-opacity="0.42" />
      <g stroke="#FFFFFF" stroke-linecap="round" stroke-linejoin="round" stroke-width="4">
        <g v-if="type === 'sheet'">
          <rect x="28" y="42" width="36" height="28" rx="6" fill="#FFFFFF" fill-opacity="0.16" />
          <path d="M28 52H64M28 61H64M44 42V70" />
        </g>
        <g v-else-if="type === 'slides'">
          <rect x="26" y="40" width="40" height="26" rx="6" fill="#FFFFFF" fill-opacity="0.16" />
          <path d="M46 66V74M37 74H55M34 49H56M34 57H48" />
        </g>
        <g v-else-if="type === 'pdf'">
          <rect x="26" y="44" width="40" height="24" rx="7" fill="#FFFFFF" fill-opacity="0.22" stroke="none" />
          <path d="M33 62V50H39A3.5 3.5 0 0 1 39 57H33M46 62V50H50A5.5 5.5 0 0 1 50 62ZM59 62V50H65M59 56H64" stroke-width="3" />
        </g>
        <g v-else-if="type === 'archive'">
          <path d="M46 20V56M51 26H55M41 33H45M51 40H55M41 47H45" stroke-width="3.5" />
          <rect x="38" y="57" width="16" height="15" rx="5" fill="#FFFFFF" fill-opacity="0.25" />
        </g>
        <g v-else-if="type === 'code'">
          <path d="M38 46L28 56L38 66M54 46L64 56L54 66M49 42L43 70" />
        </g>
        <g v-else>
          <path d="M28 45H62M28 56H62M28 67H48" />
        </g>
      </g>
    </g>
  </svg>
</template>
<style scoped>.cloud-illustration{display:block;flex-shrink:0;object-fit:contain;overflow:visible}</style>
