<script setup lang="ts">
import { onMounted, ref } from 'vue'
import { normalizeErrorMessage } from '@repo/drive-core/errors'
import { mobileDriveApi, type RecentAccessItem } from '@/api/drive'
import { MobileShell, DirectoryLoading, EmptyState, ErrorState } from '@/components/common'
import RecentAccessList from '@/components/drive/RecentAccessList.vue'

const items = ref<RecentAccessItem[]>([])
const loading = ref(true)
const error = ref('')
async function loadRecent() {
  loading.value = true
  error.value = ''
  try {
    items.value = await mobileDriveApi.listRecent()
  } catch (err) {
    error.value = normalizeErrorMessage(err, '加载历史浏览失败')
  } finally {
    loading.value = false
  }
}
onMounted(loadRecent)
</script>

<template>
  <MobileShell title="历史浏览" fallback-path="/home" padded>
    <DirectoryLoading v-if="loading" label="正在加载浏览记录" />
    <ErrorState v-else-if="error" :message="error" @retry="loadRecent" />
    <RecentAccessList v-else-if="items.length" :items="items" />
    <EmptyState v-else title="暂无浏览记录" description="浏览过的文件会按最近访问时间显示在这里。" />
  </MobileShell>
</template>
