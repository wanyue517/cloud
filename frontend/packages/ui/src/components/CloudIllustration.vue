<script setup lang="ts">
import { computed } from 'vue'
const props = withDefaults(defineProps<{ kind?: string; name?: string; mimeType?: string }>(), { kind: 'file', name: '', mimeType: '' })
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
const colors: Record<string, [string, string, string]> = {
  document: ['#477AC5','#79A6E2','#DDEBFC'], sheet: ['#28896A','#60B99A','#D5F3E6'],
  slides: ['#C96C38','#EEA471','#FCE4D3'], pdf: ['#C85558','#E88180','#FCE1E1'],
  archive: ['#9C764E','#C9A577','#F4E6CE'], audio: ['#8964BE','#AE92E0','#EEE3FC'],
  video: ['#586AC0','#8798E1','#E3E7FC'], image: ['#388B8A','#74BCB6','#D8F3ED'],
  code: ['#3B849E','#73B6CA','#DFF0F7'], generic: ['#8496AF','#B4C2D4','#E9EFF6'],
}
const palette = computed(() => colors[type.value] || colors.generic!)
</script>
<template>
  <svg viewBox="0 0 96 96" fill="none" aria-hidden="true" focusable="false" class="cloud-illustration">
    <g v-if="type === 'vault' || type === 'shield'">
      <path d="M48 7C61 17 72 20 83 22V45C83 65 68 79 48 89C28 79 13 65 13 45V22C24 20 35 17 48 7Z" fill="#688CB9"/>
      <path d="M48 16C59 24 66 27 75 29V45C75 61 63 72 48 80C33 72 21 61 21 45V29C30 27 37 24 48 16Z" fill="#B5CDE7"/>
      <rect x="32" y="42" width="32" height="28" rx="7" fill="#486E9A"/>
      <path d="M39 43V36A9 9 0 0 1 57 36V43" stroke="#486E9A" stroke-width="6"/>
      <circle cx="48" cy="53" r="4" fill="#E9F2FB"/><path d="M48 54V61" stroke="#E9F2FB" stroke-width="3" stroke-linecap="round"/>
    </g>
    <g v-else-if="type === 'empty' || type === 'search' || type === 'trash' || type === 'offline' || type === 'error' || type === 'unsupported'">
      <ellipse cx="48" cy="83" rx="32" ry="4" fill="#899CB1" opacity=".18"/>
      <g v-if="type === 'empty'">
        <path d="M9 27Q9 22 15 22H34L43 31H82Q87 31 87 37V72H9Z" fill="#D7A54B"/>
        <rect x="34" y="12" width="34" height="41" rx="4" fill="#E0E9F4"/>
        <path d="M42 23H60M42 30H57" stroke="#A3B4C8" stroke-width="3" stroke-linecap="round"/>
        <path d="M8 44Q8 40 13 40H85Q90 40 88 46L81 77H16Z" fill="#F2C96B"/>
        <path d="M14 42H84" stroke="#FFE5A1" stroke-width="2"/>
      </g>
      <g v-else-if="type === 'search'">
        <rect x="17" y="10" width="48" height="63" rx="6" fill="#D3E0EE"/>
        <path d="M26 24H54M26 35H54M26 46H45" stroke="#93AAC3" stroke-width="4" stroke-linecap="round"/>
        <circle cx="62" cy="53" r="20" fill="#B6D3EC" fill-opacity=".85" stroke="#678DB8" stroke-width="5"/>
        <path d="M77 68L88 79" stroke="#678DB8" stroke-width="8" stroke-linecap="round"/>
      </g>
      <g v-else-if="type === 'trash'">
        <path d="M24 31H74L69 77H29Z" fill="#A7B8CB"/><rect x="19" y="23" width="60" height="9" rx="4" fill="#8298B0"/>
        <path d="M39 23V16H59V23" stroke="#8298B0" stroke-width="4" stroke-linejoin="round"/>
        <path d="M38 42L40 65M49 42V65M60 42L58 65" stroke="#E5EDF5" stroke-width="4" stroke-linecap="round"/>
      </g>
      <g v-else-if="type === 'offline'">
        <path d="M20 64C1 63 1 37 21 35C28 14 58 13 69 35C92 32 101 61 79 64Z" fill="#B4C6D9"/>
        <path d="M35 41L66 72M66 41L35 72" stroke="#778FA9" stroke-width="7" stroke-linecap="round"/>
      </g>
      <g v-else-if="type === 'error'">
        <path d="M43 12Q48 4 53 12L87 71Q92 80 82 80H14Q4 80 9 71Z" fill="#E0AA64"/>
        <path d="M48 32V51" stroke="#FFF0D8" stroke-width="7" stroke-linecap="round"/><circle cx="48" cy="65" r="4" fill="#FFF0D8"/>
      </g>
      <g v-else>
        <path d="M26 8H58L75 25V75Q75 81 69 81H26Q20 81 20 75V14Q20 8 26 8Z" fill="#ADBED0"/>
        <path d="M58 8V21Q58 25 62 25H75" fill="#E8EFF6"/>
        <path d="M38 40C38 28 62 28 62 40C62 50 48 48 48 57" stroke="#F4F8FC" stroke-width="6" stroke-linecap="round"/><circle cx="48" cy="68" r="3.5" fill="#F4F8FC"/>
      </g>
    </g>
    <g v-else-if="type === 'device' || type === 'phone' || type === 'server' || type === 'backup'">
      <g v-if="type === 'device'">
        <rect x="8" y="16" width="80" height="52" rx="6" fill="#8298B2"/><rect x="14" y="22" width="68" height="40" rx="2" fill="#DCE9F5"/>
        <path d="M40 68H56L60 79H70V83H26V79H36Z" fill="#8298B2"/>
        <path d="M31 37H65M31 45H55" stroke="#A1B9D0" stroke-width="4" stroke-linecap="round"/>
      </g>
      <g v-else-if="type === 'phone'">
        <rect x="26" y="7" width="44" height="82" rx="9" fill="#718CA9"/><rect x="31" y="14" width="34" height="64" rx="4" fill="#DCE9F5"/>
        <path d="M43 10H53" stroke="#C8D8E7" stroke-width="2" stroke-linecap="round"/><circle cx="48" cy="83" r="2.5" fill="#DCE9F5"/>
      </g>
      <g v-else-if="type === 'server'">
        <rect x="15" y="12" width="66" height="72" rx="8" fill="#718CA9"/>
        <g v-for="y in [19,40,61]" :key="y"><rect x="21" :y="y" width="54" height="15" rx="3" fill="#C5D5E5"/><circle cx="30" :cy="y+7.5" r="3" fill="#4FAD87"/><path :d="'M45 '+(y+7)+'H65'" stroke="#8AA3BD" stroke-width="3" stroke-linecap="round"/></g>
      </g>
      <g v-else>
        <rect x="12" y="21" width="54" height="58" rx="6" fill="#77B6AA"/><path d="M18 58L33 38L44 49L53 40L61 58V72H18Z" fill="#D9EEE7"/><circle cx="49" cy="32" r="6" fill="#F3D48A"/>
        <path d="M49 59C36 57 36 41 51 39C55 25 75 25 80 39C96 39 97 59 82 59Z" fill="#A4BEDC"/><path d="M65 65V45M56 54L65 45L74 54" stroke="#486F9D" stroke-width="5" stroke-linecap="round" stroke-linejoin="round"/>
      </g>
    </g>
    <g v-else>
      <path d="M26 10H57L79 32V82Q79 88 73 88H26Q19 88 19 81V17Q19 10 26 10Z" :fill="palette[0]"/>
      <path d="M25 12H56L77 33V81Q77 85 73 85H26Q22 85 22 81V17Q22 12 25 12Z" :fill="palette[1]"/>
      <path d="M57 10V26Q57 32 63 32H79Z" :fill="palette[2]"/>
      <g stroke="#FFF" stroke-linecap="round" stroke-linejoin="round" stroke-width="3.5">
        <g v-if="type === 'sheet'"><rect x="32" y="43" width="34" height="29" rx="3"/><path d="M32 52H66M32 62H66M46 43V72"/></g>
        <g v-else-if="type === 'slides'"><rect x="30" y="42" width="38" height="26" rx="3"/><path d="M49 68V77M40 77H58M37 50H61M37 57H53"/></g>
        <g v-else-if="type === 'pdf'"><path d="M34 68C45 48 55 43 54 57C53 68 38 61 43 45C46 36 56 72 65 65C72 59 42 59 34 68Z"/></g>
        <g v-else-if="type === 'archive'"><path d="M46 16V59M51 22H56M41 29H46M51 36H56M41 43H46M51 50H56"/><rect x="41" y="60" width="15" height="13" rx="4"/></g>
        <g v-else-if="type === 'audio'"><path d="M42 66V43L62 39V60"/><ellipse cx="36" cy="67" rx="6" ry="4" fill="#FFF"/><ellipse cx="56" cy="61" rx="6" ry="4" fill="#FFF"/></g>
        <g v-else-if="type === 'video'"><rect x="30" y="43" width="38" height="29" rx="5"/><path d="M45 50L58 57.5L45 65Z" fill="#FFF" stroke="none"/></g>
        <g v-else-if="type === 'code'"><path d="M40 46L30 57L40 68M58 46L68 57L58 68M53 42L45 72"/></g>
        <g v-else-if="type === 'image'"><rect x="30" y="42" width="38" height="31" rx="4"/><circle cx="56" cy="51" r="3" fill="#FFF"/><path d="M31 66L43 53L54 66L60 60L67 67"/></g>
        <g v-else><path d="M33 43H64M33 53H64M33 63H58M33 73H49"/></g>
      </g>
    </g>
  </svg>
</template>
<style scoped>.cloud-illustration{display:block;flex-shrink:0;object-fit:contain;overflow:visible}</style>
