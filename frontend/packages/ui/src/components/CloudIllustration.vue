<script setup lang="ts">
import { computed, useId } from 'vue'

const props = withDefaults(
  defineProps<{
    kind?: string
    name?: string
    mimeType?: string
    livePhoto?: boolean
    /** 'icon' for compact square icons (list/empty states); 'card' for 4:3 content-first grid previews */
    variant?: 'icon' | 'card'
  }>(),
  { kind: 'file', name: '', mimeType: '', livePhoto: false, variant: 'icon' },
)

const uid = useId()

const ext = computed(() => {
  const n = props.name || ''
  return n.includes('.') ? n.split('.').pop()?.toLowerCase() || '' : ''
})

const type = computed(() => {
  if (props.kind !== 'file') return props.kind
  if (props.livePhoto) return 'live'
  const e = ext.value
  const mime = props.mimeType.toLowerCase()
  if (mime.startsWith('image/') || /^(png|jpe?g|gif|webp|heic|heif|avif|bmp|svg)$/.test(e)) return 'image'
  if (mime.startsWith('video/') || /^(mp4|mov|mkv|avi|webm|m4v|flv|wmv|ogv)$/.test(e)) return 'video'
  if (mime.startsWith('audio/') || /^(mp3|aac|flac|m4a|ogg|wav|opus)$/.test(e)) return 'audio'
  if (e === 'pdf' || mime === 'application/pdf') return 'pdf'
  if (/^(doc|docx|rtf|odt)$/.test(e) || mime.includes('wordprocessingml') || mime === 'application/msword') return 'word'
  if (/^(xls|xlsx|csv|tsv|ods)$/.test(e) || mime.includes('spreadsheet')) return 'sheet'
  if (/^(ppt|pptx|odp)$/.test(e) || mime.includes('presentation')) return 'slides'
  if (/^(md|markdown)$/.test(e)) return 'markdown'
  if (/^(txt|log|ini|conf|cfg|env)$/.test(e)) return 'text'
  if (/^(json|xml|yaml|yml|toml)$/.test(e) || mime.includes('json') || mime.includes('xml')) return 'json'
  if (/^(js|ts|tsx|jsx|vue|java|py|go|rs|html|css|scss|less|sql|sh|bat|c|cpp|h|kt|swift|php|rb)$/.test(e)) return 'code'
  if (/^(zip|rar|7z|tar|gz|tgz|bz2|xz)$/.test(e) || mime.includes('zip') || mime.includes('archive')) return 'archive'
  if (/^(ttf|otf|woff|woff2)$/.test(e) || mime.startsWith('font/')) return 'font'
  if (/^(apk|ipa|aab|dmg|exe|msi|deb|rpm)$/.test(e)) return 'package'
  if (mime.startsWith('text/')) return 'text'
  return 'generic'
})

const iconType = computed(() => {
  if (type.value === 'word' || type.value === 'markdown' || type.value === 'text') return 'document'
  if (type.value === 'json') return 'code'
  return type.value
})

const displayTitle = computed(() => {
  const n = (props.name || '').trim()
  if (!n) return '文档内容'
  const dot = n.lastIndexOf('.')
  const base = dot > 0 ? n.slice(0, dot) : n
  return base.length > 10 ? `${base.slice(0, 10)}…` : base
})

const badgeLabel = computed(() => {
  const e = ext.value.toUpperCase()
  if (type.value === 'package') return e === 'IPA' ? 'IPA' : e === 'APK' ? 'APK' : (e.slice(0, 3) || 'APP')
  if (type.value === 'generic') return e ? e.slice(0, 4) : 'FILE'
  return e.slice(0, 4) || 'FILE'
})

// Vibrant, youthful soft-gradient palettes [topLeft, bottomRight, fold/accent]
const palettes: Record<string, [string, string, string]> = {
  live: ['#FBBF24', '#F97316', '#FEF3C7'],
  image: ['#34D399', '#0EA5E9', '#E0F7FA'],
  video: ['#818CF8', '#EC4899', '#FCE7F3'],
  audio: ['#A855F7', '#EC4899', '#F3E8FF'],
  document: ['#60A5FA', '#2563EB', '#DBEAFE'],
  sheet: ['#34D399', '#059669', '#D1FAE5'],
  slides: ['#FB923C', '#EA580C', '#FFEDD5'],
  pdf: ['#F87171', '#DC2626', '#FFE4E6'],
  archive: ['#FBBF24', '#D97706', '#FEF3C7'],
  code: ['#6366F1', '#4F46E5', '#E0E7FF'],
  font: ['#64748B', '#334155', '#E2E8F0'],
  package: ['#22C55E', '#16A34A', '#DCFCE7'],
  generic: ['#94A3B8', '#64748B', '#E2E8F0'],
}
const palette = computed(() => palettes[iconType.value] || palettes.generic!)
const gradId = computed(() => `ci-g-${uid}`)
const accentGradId = computed(() => `ci-a-${uid}`)
const bgGradId = computed(() => `ci-bg-${uid}`)
</script>

<template>
  <!-- Content-first 4:3 miniature preview for file grid cards -->
  <svg
    v-if="props.variant === 'card' && props.kind === 'file'"
    viewBox="0 0 160 120"
    preserveAspectRatio="xMidYMid slice"
    fill="none"
    aria-hidden="true"
    focusable="false"
    class="cloud-illustration cloud-illustration-card"
  >
    <defs>
      <linearGradient :id="gradId" x1="16" y1="10" x2="144" y2="112" gradientUnits="userSpaceOnUse">
        <stop offset="0%" :stop-color="palette[0]" />
        <stop offset="100%" :stop-color="palette[1]" />
      </linearGradient>
      <linearGradient :id="bgGradId" x1="0" y1="0" x2="160" y2="120" gradientUnits="userSpaceOnUse">
        <stop offset="0%" stop-color="#F8FAFC" />
        <stop offset="100%" stop-color="#EEF2F7" />
      </linearGradient>
    </defs>

    <!-- 1. Word / DOC / DOCX -->
    <g v-if="type === 'word'">
      <rect width="160" height="120" fill="#EFF4FB" />
      <rect x="20" y="14" width="120" height="106" rx="8" fill="#FFFFFF" stroke="#DCE5F2" stroke-width="1" />
      <text x="80" y="42" text-anchor="middle" fill="#1E293B" font-size="11.5" font-weight="700" font-family="system-ui, -apple-system, sans-serif">{{ displayTitle }}</text>
      <rect x="34" y="54" width="38" height="4.5" rx="2.25" fill="#94A3B8" />
      <rect x="34" y="66" width="92" height="5" rx="2.5" fill="#CBD5E1" />
      <rect x="34" y="77" width="84" height="5" rx="2.5" fill="#CBD5E1" />
      <rect x="34" y="88" width="90" height="5" rx="2.5" fill="#DCE4EE" />
      <rect x="34" y="99" width="60" height="5" rx="2.5" fill="#DCE4EE" />
      <!-- Top-left W badge -->
      <rect x="8" y="8" width="22" height="22" rx="6" fill="#2563EB" />
      <text x="19" y="23" text-anchor="middle" fill="#FFFFFF" font-size="12" font-weight="700" font-family="system-ui, -apple-system, sans-serif">W</text>
    </g>

    <!-- 2. Excel / XLSX / CSV -->
    <g v-else-if="type === 'sheet'">
      <rect width="160" height="120" fill="#ECFDF5" />
      <rect x="14" y="14" width="132" height="106" rx="8" fill="#FFFFFF" stroke="#D1FAE5" stroke-width="1" />
      <!-- Table header -->
      <rect x="14" y="14" width="132" height="16" rx="8" fill="#D1FAE5" />
      <rect x="14" y="24" width="132" height="6" fill="#D1FAE5" />
      <!-- Grid lines -->
      <path d="M14 44H84M14 58H84M14 72H84M14 86H84M14 100H84M38 30V114M62 30V114M84 30V114" stroke="#E2E8F0" stroke-width="1" />
      <rect x="20" y="36" width="12" height="3.5" rx="1.75" fill="#94A3B8" />
      <rect x="44" y="36" width="12" height="3.5" rx="1.75" fill="#CBD5E1" />
      <rect x="68" y="36" width="10" height="3.5" rx="1.75" fill="#CBD5E1" />
      <rect x="20" y="50" width="14" height="3.5" rx="1.75" fill="#94A3B8" />
      <rect x="44" y="50" width="10" height="3.5" rx="1.75" fill="#CBD5E1" />
      <rect x="20" y="64" width="11" height="3.5" rx="1.75" fill="#94A3B8" />
      <rect x="44" y="64" width="13" height="3.5" rx="1.75" fill="#CBD5E1" />
      <rect x="20" y="78" width="13" height="3.5" rx="1.75" fill="#94A3B8" />
      <!-- Mini bar chart on right -->
      <rect x="94" y="84" width="8" height="22" rx="2" fill="#A7F3D0" />
      <rect x="107" y="70" width="8" height="36" rx="2" fill="#6EE7B7" />
      <rect x="120" y="56" width="8" height="50" rx="2" fill="#34D399" />
      <rect x="133" y="44" width="8" height="62" rx="2" fill="#10B981" />
      <!-- Top-left X badge -->
      <rect x="8" y="8" width="22" height="22" rx="6" fill="#16A34A" />
      <text x="19" y="23" text-anchor="middle" fill="#FFFFFF" font-size="12" font-weight="700" font-family="system-ui, -apple-system, sans-serif">X</text>
    </g>

    <!-- 3. PPT / Slides -->
    <g v-else-if="type === 'slides'">
      <rect width="160" height="120" fill="#FFF7ED" />
      <!-- Editorial diagonal architectural block -->
      <path d="M98 0H160V120H72L98 0Z" fill="#FED7AA" fill-opacity="0.55" />
      <path d="M116 0H160V120H96L116 0Z" fill="#FDBA74" fill-opacity="0.45" />
      <path d="M108 32L152 16V98L94 114Z" fill="#EA580C" fill-opacity="0.16" />
      <text x="20" y="56" fill="#431407" font-size="13" font-weight="700" font-family="system-ui, -apple-system, sans-serif">{{ displayTitle }}</text>
      <rect x="20" y="67" width="56" height="4" rx="2" fill="#9A3412" fill-opacity="0.45" />
      <rect x="20" y="76" width="40" height="4" rx="2" fill="#9A3412" fill-opacity="0.25" />
      <!-- Top-left P badge -->
      <rect x="8" y="8" width="22" height="22" rx="6" fill="#EA580C" />
      <text x="19" y="23" text-anchor="middle" fill="#FFFFFF" font-size="12" font-weight="700" font-family="system-ui, -apple-system, sans-serif">P</text>
    </g>

    <!-- 4. PDF -->
    <g v-else-if="type === 'pdf'">
      <rect width="160" height="120" fill="#FEF2F2" />
      <rect x="14" y="10" width="132" height="106" rx="8" fill="#FFFFFF" stroke="#FECACA" stroke-width="1" />
      <!-- Soft abstract wave -->
      <path d="M14 90C46 72 86 104 146 76V116H14V90Z" fill="#E2E8F0" fill-opacity="0.6" />
      <path d="M14 98C56 84 96 108 146 88V116H14V98Z" fill="#CBD5E1" fill-opacity="0.45" />
      <text x="80" y="50" text-anchor="middle" fill="#1E293B" font-size="12" font-weight="700" font-family="system-ui, -apple-system, sans-serif">{{ displayTitle }}</text>
      <rect x="52" y="60" width="56" height="4" rx="2" fill="#94A3B8" />
      <rect x="44" y="70" width="72" height="3.5" rx="1.75" fill="#CBD5E1" />
      <!-- Top-left PDF badge -->
      <rect x="8" y="8" width="26" height="20" rx="6" fill="#DC2626" />
      <text x="21" y="21.5" text-anchor="middle" fill="#FFFFFF" font-size="8.5" font-weight="700" font-family="system-ui, -apple-system, sans-serif">PDF</text>
    </g>

    <!-- 5. Markdown -->
    <g v-else-if="type === 'markdown'">
      <rect width="160" height="120" fill="#EEF2FF" />
      <rect x="16" y="14" width="128" height="102" rx="8" fill="#FFFFFF" stroke="#E0E7FF" stroke-width="1" />
      <text x="36" y="42" fill="#1E293B" font-size="11" font-weight="700" font-family="system-ui, -apple-system, sans-serif"># {{ displayTitle }}</text>
      <circle cx="40" cy="58" r="2" fill="#6366F1" />
      <rect x="48" y="55.5" width="58" height="4.5" rx="2.25" fill="#94A3B8" />
      <circle cx="40" cy="72" r="2" fill="#6366F1" />
      <rect x="48" y="69.5" width="72" height="4.5" rx="2.25" fill="#94A3B8" />
      <circle cx="40" cy="86" r="2" fill="#6366F1" />
      <rect x="48" y="83.5" width="48" height="4.5" rx="2.25" fill="#CBD5E1" />
      <!-- Top-left M↓ badge -->
      <rect x="8" y="8" width="24" height="22" rx="6" fill="#6366F1" />
      <text x="20" y="22.5" text-anchor="middle" fill="#FFFFFF" font-size="10.5" font-weight="700" font-family="system-ui, -apple-system, sans-serif">M↓</text>
    </g>

    <!-- 6. Text / Log -->
    <g v-else-if="type === 'text'">
      <rect width="160" height="120" fill="#F1F5F9" />
      <rect x="14" y="10" width="132" height="104" rx="8" fill="#FFFFFF" stroke="#E2E8F0" stroke-width="1" />
      <text x="38" y="28" fill="#334155" font-size="8.5" font-weight="700" font-family="ui-monospace, monospace">{{ displayTitle }}</text>
      <text x="24" y="44" fill="#64748B" font-size="7.5" font-family="ui-monospace, monospace">[INFO] service ready</text>
      <text x="24" y="58" fill="#475569" font-size="7.5" font-family="ui-monospace, monospace">[OK]   sync complete</text>
      <text x="24" y="72" fill="#64748B" font-size="7.5" font-family="ui-monospace, monospace">[INFO] index updated</text>
      <rect x="24" y="84" width="84" height="4" rx="2" fill="#CBD5E1" />
      <rect x="24" y="94" width="62" height="4" rx="2" fill="#E2E8F0" />
      <!-- Top-left T badge -->
      <rect x="8" y="8" width="22" height="22" rx="6" fill="#64748B" />
      <text x="19" y="23" text-anchor="middle" fill="#FFFFFF" font-size="12" font-weight="700" font-family="system-ui, -apple-system, sans-serif">T</text>
    </g>

    <!-- 7. JSON / Code -->
    <g v-else-if="type === 'json' || type === 'code'">
      <rect width="160" height="120" fill="#F3F4FA" />
      <rect x="14" y="10" width="132" height="104" rx="8" fill="#FFFFFF" stroke="#E2E8F0" stroke-width="1" />
      <text x="36" y="30" fill="#6366F1" font-size="8.5" font-weight="700" font-family="ui-monospace, monospace">{</text>
      <text x="44" y="45" fill="#DB2777" font-size="7.8" font-family="ui-monospace, monospace">"name": <tspan fill="#059669">"cloudlane"</tspan>,</text>
      <text x="44" y="60" fill="#DB2777" font-size="7.8" font-family="ui-monospace, monospace">"version": <tspan fill="#059669">"2.0"</tspan>,</text>
      <text x="44" y="75" fill="#DB2777" font-size="7.8" font-family="ui-monospace, monospace">"private": <tspan fill="#2563EB">true</tspan>,</text>
      <text x="44" y="90" fill="#DB2777" font-size="7.8" font-family="ui-monospace, monospace">"ready": <tspan fill="#2563EB">true</tspan></text>
      <text x="36" y="104" fill="#6366F1" font-size="8.5" font-weight="700" font-family="ui-monospace, monospace">}</text>
      <!-- Top-left {} badge -->
      <rect x="8" y="8" width="24" height="22" rx="6" fill="#7C3AED" />
      <text x="20" y="22.5" text-anchor="middle" fill="#FFFFFF" font-size="10.5" font-weight="700" font-family="ui-monospace, monospace">{{ type === 'json' ? '{}' : '&lt;/&gt;' }}</text>
    </g>

    <!-- 8. Archive (ZIP / RAR / 7Z) -->
    <g v-else-if="type === 'archive'">
      <rect width="160" height="120" fill="#FEFCE8" />
      <rect x="14" y="10" width="132" height="104" rx="8" fill="#FFFFFF" stroke="#FEF08A" stroke-width="1" />
      <!-- Directory structure preview -->
      <rect x="44" y="24" width="12" height="9" rx="2" fill="#F59E0B" />
      <text x="62" y="31.5" fill="#334155" font-size="8.5" font-family="ui-monospace, monospace">dist/</text>
      <rect x="44" y="42" width="12" height="9" rx="2" fill="#F59E0B" />
      <text x="62" y="49.5" fill="#334155" font-size="8.5" font-family="ui-monospace, monospace">src/</text>
      <rect x="44" y="60" width="10" height="11" rx="2" fill="#93C5FD" />
      <text x="62" y="68.5" fill="#475569" font-size="8.5" font-family="ui-monospace, monospace">package.json</text>
      <rect x="44" y="79" width="10" height="11" rx="2" fill="#CBD5E1" />
      <text x="62" y="87.5" fill="#475569" font-size="8.5" font-family="ui-monospace, monospace">README.md</text>
      <!-- Top-left zipper badge -->
      <rect x="8" y="8" width="22" height="24" rx="6" fill="#EAB308" />
      <path d="M19 10V26" stroke="#713F12" stroke-width="2" stroke-dasharray="2 2" />
      <rect x="16" y="23" width="6" height="6" rx="1.5" fill="#FFFFFF" />
    </g>

    <!-- 9. Audio (Waveform + Play button) -->
    <g v-else-if="type === 'audio'">
      <rect width="160" height="120" fill="#F5F3FF" />
      <!-- Play circle -->
      <circle cx="28" cy="68" r="14" fill="#FFFFFF" stroke="#E9D5FF" stroke-width="1.5" />
      <path d="M25 62.5L34 68L25 73.5Z" fill="#1E293B" />
      <!-- Audio waveform bars -->
      <rect x="50" y="61" width="3" height="14" rx="1.5" fill="#8B5CF6" />
      <rect x="57" y="54" width="3" height="28" rx="1.5" fill="#A855F7" />
      <rect x="64" y="60" width="3" height="16" rx="1.5" fill="#8B5CF6" />
      <rect x="71" y="48" width="3" height="40" rx="1.5" fill="#7C3AED" />
      <rect x="78" y="56" width="3" height="24" rx="1.5" fill="#A855F7" />
      <rect x="85" y="42" width="3" height="52" rx="1.5" fill="#C084FC" />
      <rect x="92" y="50" width="3" height="36" rx="1.5" fill="#EC4899" />
      <rect x="99" y="58" width="3" height="20" rx="1.5" fill="#A855F7" />
      <rect x="106" y="46" width="3" height="44" rx="1.5" fill="#8B5CF6" />
      <rect x="113" y="55" width="3" height="26" rx="1.5" fill="#C084FC" />
      <rect x="120" y="50" width="3" height="36" rx="1.5" fill="#A855F7" />
      <rect x="127" y="59" width="3" height="18" rx="1.5" fill="#C4B5FD" />
      <rect x="134" y="63" width="3" height="10" rx="1.5" fill="#DDD6FE" />
      <!-- Top-left Audio badge -->
      <rect x="8" y="8" width="22" height="22" rx="6" fill="#8B5CF6" />
      <path d="M14 19V22M17.5 15V24M21 17V22M24.5 19V21" stroke="#FFFFFF" stroke-width="2" stroke-linecap="round" />
    </g>

    <!-- 10. Font (Typography specimen) -->
    <g v-else-if="type === 'font'">
      <rect width="160" height="120" fill="#F8FAFC" />
      <text x="80" y="64" text-anchor="middle" fill="#0F172A" font-size="34" font-weight="700" font-family="system-ui, -apple-system, sans-serif">Aa</text>
      <text x="80" y="84" text-anchor="middle" fill="#475569" font-size="10.5" font-weight="600" font-family="system-ui, -apple-system, sans-serif">{{ displayTitle }}</text>
      <text x="80" y="99" text-anchor="middle" fill="#94A3B8" font-size="8.5" font-family="system-ui, -apple-system, sans-serif">ABCDEFGHIJKLM</text>
      <!-- Top-left Aa badge -->
      <rect x="8" y="8" width="24" height="22" rx="6" fill="#475569" />
      <text x="20" y="22.5" text-anchor="middle" fill="#FFFFFF" font-size="10.5" font-weight="700" font-family="system-ui, -apple-system, sans-serif">Aa</text>
    </g>

    <!-- 11. Package (APK / IPA / Installer) -->
    <g v-else-if="type === 'package'">
      <rect width="160" height="120" :fill="badgeLabel === 'IPA' ? '#EFF6FF' : '#ECFDF5'" />
      <!-- Android / App emblem -->
      <g v-if="badgeLabel !== 'IPA'" transform="translate(56, 30)">
        <path d="M12 10L8 3M36 10L40 3" stroke="#22C55E" stroke-width="3" stroke-linecap="round" />
        <path d="M10 26C10 16 17 10 24 10C31 10 38 16 38 26H10Z" fill="#4ADE80" />
        <circle cx="18" cy="19" r="2" fill="#FFFFFF" />
        <circle cx="30" cy="19" r="2" fill="#FFFFFF" />
        <rect x="10" y="29" width="28" height="24" rx="5" fill="#22C55E" />
        <rect x="2" y="29" width="5.5" height="18" rx="2.75" fill="#4ADE80" />
        <rect x="40.5" y="29" width="5.5" height="18" rx="2.75" fill="#4ADE80" />
        <rect x="16" y="53" width="5.5" height="10" rx="2.75" fill="#16A34A" />
        <rect x="26.5" y="53" width="5.5" height="10" rx="2.75" fill="#16A34A" />
      </g>
      <g v-else transform="translate(56, 32)">
        <rect x="4" y="4" width="40" height="40" rx="11" fill="#2563EB" />
        <path d="M24 13L15 33M24 13L33 33M17.5 27H30.5" stroke="#FFFFFF" stroke-width="3.2" stroke-linecap="round" stroke-linejoin="round" />
      </g>
      <!-- Top-left APK / IPA badge -->
      <rect x="8" y="8" width="28" height="20" rx="6" :fill="badgeLabel === 'IPA' ? '#2563EB' : '#22C55E'" />
      <text x="22" y="21.5" text-anchor="middle" fill="#FFFFFF" font-size="8.5" font-weight="700" font-family="system-ui, -apple-system, sans-serif">{{ badgeLabel }}</text>
    </g>

    <!-- 12. Live Photo placeholder (when thumbnail is still loading or unavailable) -->
    <g v-else-if="type === 'live'">
      <rect width="160" height="120" :fill="`url(#${gradId})`" />
      <circle cx="80" cy="60" r="42" fill="#FFFFFF" fill-opacity="0.14" />
      <circle cx="80" cy="60" r="29" stroke="#FFFFFF" stroke-opacity="0.92" stroke-width="3.2" stroke-dasharray="4.5 4.8" stroke-linecap="round" />
      <circle cx="80" cy="60" r="18" stroke="#FFFFFF" stroke-opacity="0.96" stroke-width="3" />
      <circle cx="80" cy="60" r="6.5" fill="#FFFFFF" />
      <!-- Top-left LIVE badge -->
      <rect x="8" y="8" width="34" height="20" rx="10" fill="#111827" fill-opacity="0.34" />
      <text x="25" y="21" text-anchor="middle" fill="#FFFFFF" font-size="8.5" font-weight="700" letter-spacing="0.4" font-family="system-ui, -apple-system, sans-serif">实况</text>
    </g>

    <!-- 13. Image placeholder (when thumbnail is still loading or unavailable) -->
    <g v-else-if="type === 'image'">
      <rect width="160" height="120" :fill="`url(#${gradId})`" />
      <circle cx="114" cy="34" r="14" fill="#FEF08A" fill-opacity="0.92" />
      <path d="M0 98L48 52Q56 44 65 52L94 78L114 58Q122 50 130 58L160 88V120H0Z" fill="#FFFFFF" fill-opacity="0.88" />
      <path d="M72 90L110 56Q118 48 126 56L160 90V120H64Z" fill="#BAE6FD" fill-opacity="0.65" />
    </g>

    <!-- 13. Video placeholder (when thumbnail is still loading or unavailable) -->
    <g v-else-if="type === 'video'">
      <rect width="160" height="120" :fill="`url(#${gradId})`" />
      <circle cx="80" cy="60" r="22" fill="#FFFFFF" fill-opacity="0.92" />
      <path d="M74 50L92 60L74 70Z" :fill="palette[1]" />
    </g>

    <!-- 14. Generic / Unknown file -->
    <g v-else>
      <rect width="160" height="120" :fill="`url(#${bgGradId})`" />
      <rect x="24" y="16" width="112" height="96" rx="8" fill="#FFFFFF" stroke="#E2E8F0" stroke-width="1" />
      <rect x="40" y="42" width="80" height="5" rx="2.5" fill="#CBD5E1" />
      <rect x="40" y="55" width="66" height="5" rx="2.5" fill="#E2E8F0" />
      <rect x="40" y="68" width="74" height="5" rx="2.5" fill="#E2E8F0" />
      <rect x="40" y="81" width="48" height="5" rx="2.5" fill="#F1F5F9" />
      <!-- Top-left generic extension badge -->
      <rect x="8" y="8" width="32" height="20" rx="6" fill="#64748B" />
      <text x="24" y="21.5" text-anchor="middle" fill="#FFFFFF" font-size="8" font-weight="700" font-family="system-ui, -apple-system, sans-serif">{{ badgeLabel }}</text>
    </g>
  </svg>

  <!-- Compact square icon mode (list views, dialogs, empty states) -->
  <svg v-else viewBox="0 0 96 96" fill="none" aria-hidden="true" focusable="false" class="cloud-illustration">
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
    <g v-if="iconType === 'vault' || iconType === 'shield'">
      <path d="M48 7C61 16 73 19 83 21V45C83 66 68 80 48 89C28 80 13 66 13 45V21C23 19 35 16 48 7Z" :fill="`url(#${accentGradId})`" />
      <path d="M48 15C58 22 66 25 75 27V45C75 61 63 72 48 80C33 72 21 61 21 45V27C30 25 38 22 48 15Z" fill="#FFFFFF" fill-opacity="0.22" />
      <rect x="33" y="43" width="30" height="25" rx="8" fill="#FFFFFF" />
      <path d="M40 43V37A8 8 0 0 1 56 37V43" stroke="#FFFFFF" stroke-width="5.5" stroke-linecap="round" />
      <circle cx="48" cy="54" r="3.5" fill="#4F46E5" />
      <path d="M48 56V61.5" stroke="#4F46E5" stroke-width="3" stroke-linecap="round" />
    </g>

    <!-- 空状态 / 搜索 / 回收站 / 离线 / 错误 / 不支持 -->
    <g v-else-if="iconType === 'empty' || iconType === 'search' || iconType === 'trash' || iconType === 'offline' || iconType === 'error' || iconType === 'unsupported'">
      <ellipse cx="48" cy="83" rx="30" ry="4" fill="#64748B" opacity=".14" />
      <g v-if="iconType === 'empty'">
        <path d="M10 28Q10 22 16 22H35L43 30H80Q86 30 86 36V71Q86 77 80 77H16Q10 77 10 71Z" fill="#60A5FA" />
        <rect x="30" y="13" width="36" height="38" rx="6" fill="#EFF6FF" />
        <path d="M39 24H57M39 31H53" stroke="#93C5FD" stroke-width="3.5" stroke-linecap="round" />
        <path d="M9 44Q9 39 14 39H82Q88 39 86 45L80 74Q79 78 74 78H20Q15 78 14 74Z" fill="#3B82F6" />
        <path d="M16 43H80" stroke="#93C5FD" stroke-width="2" stroke-linecap="round" opacity=".7" />
      </g>
      <g v-else-if="iconType === 'search'">
        <rect x="16" y="10" width="48" height="63" rx="10" fill="#E0E7FF" />
        <path d="M26 25H54M26 36H54M26 47H44" stroke="#818CF8" stroke-width="4" stroke-linecap="round" />
        <circle cx="62" cy="53" r="19" fill="#FFFFFF" fill-opacity=".9" stroke="#6366F1" stroke-width="5" />
        <path d="M76 67L87 78" stroke="#6366F1" stroke-width="7.5" stroke-linecap="round" />
      </g>
      <g v-else-if="iconType === 'trash'">
        <path d="M24 31H72L67 77Q66 80 62 80H34Q30 80 29 77Z" fill="#94A3B8" />
        <rect x="18" y="22" width="60" height="9" rx="4.5" fill="#64748B" />
        <path d="M39 22V16Q39 13 42 13H54Q57 13 57 16V22" stroke="#64748B" stroke-width="4" stroke-linejoin="round" />
        <path d="M38 43L40 66M48 43V66M58 43L56 66" stroke="#F1F5F9" stroke-width="4" stroke-linecap="round" />
      </g>
      <g v-else-if="iconType === 'offline'">
        <path d="M20 64C2 63 2 38 22 36C29 15 58 14 69 36C91 33 99 61 78 64Z" fill="#CBD5E1" />
        <path d="M36 42L64 70M64 42L36 70" stroke="#64748B" stroke-width="6.5" stroke-linecap="round" />
      </g>
      <g v-else-if="iconType === 'error'">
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
    <g v-else-if="iconType === 'device' || iconType === 'phone' || iconType === 'server' || iconType === 'backup'">
      <g v-if="iconType === 'device'">
        <rect x="8" y="16" width="80" height="52" rx="10" fill="#6366F1" />
        <rect x="14" y="22" width="68" height="40" rx="5" fill="#EEF2FF" />
        <path d="M40 68H56L60 79H70V83H26V79H36Z" fill="#6366F1" />
        <path d="M31 37H65M31 46H54" stroke="#818CF8" stroke-width="4" stroke-linecap="round" />
      </g>
      <g v-else-if="iconType === 'phone'">
        <rect x="26" y="7" width="44" height="82" rx="12" fill="#4F46E5" />
        <rect x="31" y="14" width="34" height="64" rx="6" fill="#EEF2FF" />
        <path d="M43 10.5H53" stroke="#C7D2FE" stroke-width="2.5" stroke-linecap="round" />
        <circle cx="48" cy="83" r="2.5" fill="#EEF2FF" />
      </g>
      <g v-else-if="iconType === 'server'">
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

    <!-- 实况照片 -->
    <g v-else-if="iconType === 'live'">
      <rect x="10" y="12" width="76" height="72" rx="20" :fill="`url(#${gradId})`" />
      <rect x="16" y="18" width="64" height="60" rx="14" fill="#FFFFFF" fill-opacity="0.16" />
      <circle cx="48" cy="48" r="22" stroke="#FFFFFF" stroke-opacity="0.95" stroke-width="3.4" stroke-dasharray="4.2 4.6" stroke-linecap="round" />
      <circle cx="48" cy="48" r="13.5" stroke="#FFFFFF" stroke-width="3.2" />
      <circle cx="48" cy="48" r="5" fill="#FFFFFF" />
    </g>

    <!-- 图片 -->
    <g v-else-if="iconType === 'image'">
      <rect x="10" y="12" width="76" height="72" rx="20" :fill="`url(#${gradId})`" />
      <rect x="16" y="18" width="64" height="60" rx="14" fill="#FFFFFF" fill-opacity="0.16" />
      <circle cx="63" cy="34" r="9" fill="#FEF08A" />
      <path d="M16 68L36 44Q40 39 45 44L57 56L65 47Q69 43 73 47L80 56V66Q80 78 68 78H28Q16 78 16 68Z" fill="#FFFFFF" fill-opacity="0.92" />
    </g>

    <!-- 视频 -->
    <g v-else-if="iconType === 'video'">
      <rect x="10" y="14" width="76" height="68" rx="20" :fill="`url(#${gradId})`" />
      <circle cx="48" cy="48" r="17" fill="#FFFFFF" fill-opacity="0.94" />
      <path d="M43.5 40.5L57 48L43.5 55.5Z" :fill="palette[1]" />
    </g>

    <!-- 音频 -->
    <g v-else-if="iconType === 'audio'">
      <rect x="12" y="12" width="72" height="72" rx="22" :fill="`url(#${gradId})`" />
      <path d="M30 50V56M39 40V60M48 32V64M57 42V58M66 48V54" stroke="#FFFFFF" stroke-width="5.5" stroke-linecap="round" />
    </g>

    <!-- 其余文件类型 -->
    <g v-else>
      <path d="M24 10H56L78 32V76Q78 86 68 86H24Q14 86 14 76V20Q14 10 24 10Z" :fill="`url(#${gradId})`" />
      <path d="M56 10V24Q56 32 64 32H78Z" fill="#FFFFFF" fill-opacity="0.42" />
      <g stroke="#FFFFFF" stroke-linecap="round" stroke-linejoin="round" stroke-width="4">
        <g v-if="iconType === 'sheet'">
          <rect x="28" y="42" width="36" height="28" rx="6" fill="#FFFFFF" fill-opacity="0.16" />
          <path d="M28 52H64M28 61H64M44 42V70" />
        </g>
        <g v-else-if="iconType === 'slides'">
          <rect x="26" y="40" width="40" height="26" rx="6" fill="#FFFFFF" fill-opacity="0.16" />
          <path d="M46 66V74M37 74H55M34 49H56M34 57H48" />
        </g>
        <g v-else-if="iconType === 'pdf'">
          <rect x="26" y="44" width="40" height="24" rx="7" fill="#FFFFFF" fill-opacity="0.22" stroke="none" />
          <path d="M33 62V50H39A3.5 3.5 0 0 1 39 57H33M46 62V50H50A5.5 5.5 0 0 1 50 62ZM59 62V50H65M59 56H64" stroke-width="3" />
        </g>
        <g v-else-if="iconType === 'archive'">
          <path d="M46 20V56M51 26H55M41 33H45M51 40H55M41 47H45" stroke-width="3.5" />
          <rect x="38" y="57" width="16" height="15" rx="5" fill="#FFFFFF" fill-opacity="0.25" />
        </g>
        <g v-else-if="iconType === 'code'">
          <path d="M38 46L28 56L38 66M54 46L64 56L54 66M49 42L43 70" />
        </g>
        <g v-else-if="iconType === 'font'">
          <text x="46" y="64" text-anchor="middle" fill="#FFFFFF" stroke="none" font-size="26" font-weight="700" font-family="system-ui, sans-serif">Aa</text>
        </g>
        <g v-else-if="iconType === 'package'">
          <rect x="30" y="42" width="32" height="28" rx="7" fill="#FFFFFF" fill-opacity="0.2" />
          <path d="M46 49V63M39 56H53" />
        </g>
        <g v-else>
          <path d="M28 45H62M28 56H62M28 67H48" />
        </g>
      </g>
    </g>
  </svg>
</template>

<style scoped>
.cloud-illustration { display: block; flex-shrink: 0; object-fit: contain; overflow: visible; }
.cloud-illustration-card { width: 100%; height: 100%; object-fit: cover; overflow: hidden; }
</style>
