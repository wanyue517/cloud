<script setup lang="ts">
import { onMounted, ref } from 'vue'
import { useRouter } from 'vue-router'
import { Star } from '@lucide/vue'
import { formatBytes, formatRelativeTime } from '@repo/drive-core/format'
import { normalizeErrorMessage } from '@repo/drive-core/errors'
import { mobileDriveApi, type DriveNode } from '@/api/drive'
import { MobileShell, DirectoryLoading, EmptyState, ErrorState } from '@/components/common'
import NodeThumb from '@/components/drive/NodeThumb.vue'
import { nodeLocation } from '@/lib/node-location'
import { toast } from '@/lib/feedback'

const router = useRouter()
const favoriteItems = ref<DriveNode[]>([])
const loading = ref(false)
const removing = ref(false)
const page = ref(0)
const hasMore = ref(false)
const error = ref('')

async function loadFavorites() {
  if (loading.value) return
  loading.value = true
  error.value = ''
  try {
    const result = await mobileDriveApi.allFavorites({ page: page.value + 1, pageSize: 50, sort: 'updated' })
    favoriteItems.value.push(...result.items)
    page.value++
    hasMore.value = result.items.length > 0 && favoriteItems.value.length < result.total
  } catch (err) {
    error.value = normalizeErrorMessage(err, '加载收藏失败')
  } finally {
    loading.value = false
  }
}

async function unfavoriteItem(node: DriveNode) {
  if (loading.value || removing.value) return
  removing.value = true
  try {
    await mobileDriveApi.setFavorite(node.spaceId, node.id, false)
    favoriteItems.value = favoriteItems.value.filter(item => item.id !== node.id)
    toast.success('已取消收藏')
    if (hasMore.value) {
      page.value = 0
      favoriteItems.value = []
      await loadFavorites()
    }
  } catch (err) {
    toast.error(normalizeErrorMessage(err, '取消收藏失败'))
  } finally {
    removing.value = false
  }
}
onMounted(loadFavorites)
</script>

<template>
  <MobileShell title="我的收藏" fallback-path="/me" padded>
    <div v-if="favoriteItems.length" class="m-record-group divide-y divide-border">
      <div
        v-for="node in favoriteItems"
        :key="node.id"
        class="m-record-row flex items-center gap-3"
      >
        <button
          type="button"
          class="flex flex-1 items-center gap-3 min-w-0 text-left"
          @click="router.push(nodeLocation(node.spaceId, node.id, node.nodeType, node.parentId))"
        >
          <NodeThumb :node="node" variant="list" />
          <div class="flex-1 min-w-0">
            <p class="text-[15px] leading-[22px] font-medium truncate text-foreground">{{ node.name }}</p>
            <p class="text-xs text-muted-foreground mt-0.5">
              {{ node.nodeType === 'FOLDER' ? '文件夹' : formatBytes(node.size) }} · {{ formatRelativeTime(node.updatedAt) }}
            </p>
          </div>
        </button>
        <button
          type="button"
          class="m-icon-action text-amber-500"
          aria-label="取消收藏"
          :disabled="loading || removing"
          @click="unfavoriteItem(node)"
        >
          <Star :size="16" class="fill-current" />
        </button>
      </div>
    </div>
    <ErrorState v-if="error" :message="error" @retry="loadFavorites" />
    <DirectoryLoading v-else-if="loading" label="正在加载收藏" />
    <button v-else-if="hasMore" type="button" class="m-text-action text-primary" :disabled="removing" @click="loadFavorites">加载更多</button>
    <EmptyState v-else-if="!favoriteItems.length" title="暂无收藏" description="在文件菜单中收藏后，即可在这里查看。" />
  </MobileShell>
</template>
