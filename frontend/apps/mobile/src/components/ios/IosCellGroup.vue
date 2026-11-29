<script setup lang="ts">
import { kList } from 'konsta/vue'
defineProps<{ inset?: boolean; title?: string }>()
</script>
<template>
  <k-list :strong="true" :inset="true" class="ios-list-group"><slot /></k-list>
</template>
