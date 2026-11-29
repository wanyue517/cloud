<script setup lang="ts">
import IosButton from './IosButton.vue'
function reload() {
  window.location.reload()
}
</script>
<template>
  <div
    class="absolute inset-0 flex flex-col items-center justify-center gap-4 text-muted-foreground"
    role="alert"
  >
    <p>预览组件加载失败，请关闭后重试</p>
    <IosButton variant="outline" @click="reload">重新加载</IosButton>
  </div>
</template>
