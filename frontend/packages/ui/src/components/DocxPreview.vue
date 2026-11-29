<script setup lang="ts">
import { onBeforeUnmount, onMounted, ref, watch } from 'vue'

const props = defineProps<{ identity: string; loader: () => Promise<Blob> }>()
const emit = defineEmits<{ 'retry-pdf': [] }>()
const host = ref<HTMLElement>()
const loading = ref(true)
const error = ref('')
let sequence = 0

async function load() {
  const seq = ++sequence
  loading.value = true
  error.value = ''
  try {
    const blob = await props.loader()
    if (seq !== sequence) return
    const [{ renderAsync }, { default: purify }] = await Promise.all([import('docx-preview'), import('dompurify')])
    if (seq !== sequence) return
    const content = document.createElement('div')
    const styles = document.createElement('div')
    await renderAsync(await blob.arrayBuffer(), content, styles, {
      className: 'docx', inWrapper: true, ignoreWidth: true, ignoreHeight: true,
      useBase64URL: true, renderAltChunks: false, renderComments: false,
    })
    if (seq !== sequence || !host.value) return
    purify.sanitize(content, { IN_PLACE: true, FORBID_TAGS: ['script', 'iframe', 'object', 'embed', 'form'] })
    content.querySelectorAll('a').forEach(link => { link.rel = 'noopener noreferrer'; link.target = '_blank' })
    // Keep document styles isolated from application UI.
    const shadow = host.value.shadowRoot ?? host.value.attachShadow({ mode: 'open' })
    const base = document.createElement('style')
    base.textContent = '.docx-wrapper{padding:0!important;background:transparent!important}.docx-wrapper>section.docx{box-sizing:border-box;max-width:100%;width:100%!important;padding:24px!important;margin:0 0 16px!important;box-shadow:none!important;background:white;color:#202124;overflow-wrap:anywhere}img,svg,table{max-width:100%} @media(min-width:640px){.docx-wrapper>section.docx{padding:48px!important}}'
    shadow.replaceChildren(styles, base, content)
  } catch (cause) {
    if (seq === sequence) error.value = cause instanceof Error ? cause.message : '无法读取此 Word 文档，请下载原件查看'
  } finally {
    if (seq === sequence) loading.value = false
  }
}
onMounted(() => { void load() })
watch(() => props.identity, () => { void load() })
onBeforeUnmount(() => { sequence++ })
</script>

<template>
  <div class="docx-reader">
    <div class="docx-reader-toolbar">
      <p class="docx-reader-notice">阅读模式 · 复杂排版可能略有差异</p>
      <button type="button" class="docx-reader-pdf" @click="emit('retry-pdf')">分页预览</button>
    </div>
    <div v-if="loading" class="docx-reader-state" role="status">正在打开 Word 文档…</div>
    <div v-else-if="error" class="docx-reader-state" role="alert">
      <p>{{ error }}</p>
      <button type="button" class="docx-reader-retry" @click="load">重新加载</button>
    </div>
    <div v-show="!loading && !error" class="docx-reader-content">
      <div ref="host" class="docx-reader-pages" />
    </div>
  </div>
</template>

<style scoped>
.docx-reader { display:flex; flex:1; flex-direction:column; min-height:0; overflow:hidden; background:var(--background); color:var(--foreground); }
.docx-reader-toolbar { display:flex; flex-wrap:wrap; align-items:center; justify-content:space-between; gap:8px; padding:8px 12px; border-bottom:1px solid var(--border); }
.docx-reader-notice { margin:0; font-size:13px; line-height:20px; color:var(--muted-foreground); }
.docx-reader .docx-reader-pdf { min-height:28px; height:28px; padding:0 10px; border:1px solid var(--border); border-radius:8px; font-size:13px; }
.docx-reader-content { flex:1; min-height:0; overflow:auto; padding:12px; }
.docx-reader-pages { max-width:860px; margin:0 auto; }
.docx-reader-state { display:flex; flex:1; flex-direction:column; align-items:center; justify-content:center; gap:12px; padding:24px; text-align:center; font-size:14px; overflow-wrap:anywhere; }
.docx-reader-retry { min-height:44px; padding:0 18px; border-radius:12px; background:var(--primary); color:var(--primary-foreground); }
</style>
