<script setup lang="ts">
import { computed, onBeforeUnmount, ref, watch } from 'vue'
import { useRouter } from 'vue-router'
import { normalizeErrorMessage } from '@repo/drive-core/errors'
import { mobileDriveApi, type DriveNode } from '@/api/drive'
import { ActionSheet, type MobileActionItem } from '@/components/common'
import NodeDetailSheet from '@/components/drive/NodeDetailSheet.vue'
import ShareLinkSheet from '@/components/share/ShareLinkSheet.vue'
import { showToast } from '@/lib/feedback'
import { downloadNode } from '@/lib/download-node'
import { fetchSpaces, spacesState } from '@/stores/spaces'
import MobilePreviewShell from './MobilePreviewShell.vue'

const props = withDefaults(defineProps<{
  open: boolean
  node: DriveNode | null
  siblings?: DriveNode[]
  ancestors?: DriveNode[]
  privateMode?: boolean
  allowPublicShare?: boolean
  allowLocate?: boolean
  allowCrossSpaceImages?: boolean
}>(), { siblings: () => [], privateMode: false, allowPublicShare: true, allowLocate: true })
const emit = defineEmits<{ close: []; select: [node: DriveNode] }>()
const router = useRouter()
const favorite = ref(false)
const favoriteLoading = ref(false)
const favoriteSaving = ref(false)
const favoriteFailed = ref(false)
const actionNode = ref<DriveNode | null>(null)
const moreOpen = ref(false)
const detailOpen = ref(false)
const shareOpen = ref(false)
const detailLoading = ref(false)
const downloading = ref(false)
const detailAncestors = ref<DriveNode[]>([])
const space = computed(() => spacesState.all.find(s => s.id === (actionNode.value ?? props.node)?.spaceId) ?? null)
const canShare = computed(() => props.allowPublicShare && !props.privateMode && !props.node?.hidden)
let favoriteSequence = 0
let detailSequence = 0
const sameNode = (node: DriveNode) => props.open && props.node?.id === node.id && props.node?.spaceId === node.spaceId

async function loadFavorite(node: DriveNode): Promise<boolean> {
  const sequence = ++favoriteSequence
  favoriteLoading.value = true
  favoriteFailed.value = false
  try {
    let page = 1
    while (true) {
      const result = await mobileDriveApi.favoriteNodes(node.spaceId, page, 200)
      if (sequence !== favoriteSequence || !sameNode(node)) return false
      const found = result.items.some(item => item.id === node.id)
      if (found || result.items.length < 200 || page * 200 >= result.total) {
        favorite.value = found
        return true
      }
      page++
    }
  } catch (error) {
    if (sequence === favoriteSequence) {
      favoriteFailed.value = true
      showToast(normalizeErrorMessage(error, '读取收藏状态失败，请点击收藏重试'))
    }
    return false
  } finally { if (sequence === favoriteSequence) favoriteLoading.value = false }
}

watch(() => [props.open, props.node?.spaceId, props.node?.id] as const, () => {
  favoriteSequence++
  detailSequence++
  favorite.value = false
  favoriteLoading.value = false
  moreOpen.value = detailOpen.value = shareOpen.value = false
  actionNode.value = null
  detailAncestors.value = []
  if (props.open && props.node) {
    if (!props.privateMode) void loadFavorite(props.node)
    void fetchSpaces()
  }
}, { immediate: true })
onBeforeUnmount(() => { favoriteSequence++; detailSequence++ })

async function toggleFavorite(node: DriveNode) {
  if (props.privateMode || favoriteLoading.value || favoriteSaving.value) return
  if (favoriteFailed.value && !await loadFavorite(node)) return
  const enabled = !favorite.value
  favoriteSaving.value = true
  try {
    await mobileDriveApi.setFavorite(node.spaceId, node.id, enabled)
    if (sameNode(node)) favorite.value = enabled
    showToast(enabled ? '已收藏' : '已取消收藏')
  } catch (error) { showToast(normalizeErrorMessage(error, '修改收藏失败')) }
  finally { favoriteSaving.value = false }
}

async function showDetails(node: DriveNode) {
  const sequence = ++detailSequence
  actionNode.value = node
  detailAncestors.value = props.ancestors ? [...props.ancestors] : []
  detailOpen.value = true
  if (props.ancestors || node.parentId === '0') { detailLoading.value = false; return }
  detailLoading.value = true
  try {
    const chain = await mobileDriveApi.ancestors(node.spaceId, node.parentId)
    if (sequence === detailSequence) detailAncestors.value = chain
  } catch (error) { if (sequence === detailSequence) showToast(normalizeErrorMessage(error, '目录信息加载失败')) }
  finally { if (sequence === detailSequence) detailLoading.value = false }
}
function showShare(node: DriveNode) {
  if (!canShare.value) {
    showToast(props.privateMode || node.hidden ? '私密空间和隐藏文件不支持公开分享' : '此共享文件不支持再次创建公开分享')
    return
  }
  actionNode.value = node
  shareOpen.value = true
}
function showMore(node: DriveNode) { actionNode.value = node; moreOpen.value = true }
const actions = computed<MobileActionItem[]>(() => [
  { key: 'download', name: downloading.value ? '正在下载…' : '下载原文件', loading: downloading.value },
  ...(!props.privateMode ? [{ key: 'favorite', name: favorite.value ? '取消收藏' : '收藏', loading: favoriteLoading.value || favoriteSaving.value }] : []),
  ...(canShare.value ? [{ key: 'share', name: '分享' }] : []),
  { key: 'detail', name: '文件详情' },
  ...(!props.privateMode && props.allowLocate ? [{ key: 'locate', name: '在文件中查看' }] : []),
])
async function selectAction(action: MobileActionItem) {
  const node = actionNode.value
  if (!node) return
  if (action.key === 'favorite') await toggleFavorite(node)
  else if (action.key === 'share') showShare(node)
  else if (action.key === 'detail') await showDetails(node)
  else if (action.key === 'locate') {
    const path = node.parentId === '0' ? `/files/${node.spaceId}` : `/files/${node.spaceId}/folders/${node.parentId}`
    await router.push({ path, query: { preview: node.id } })
  } else if (action.key === 'download' && !downloading.value) {
    downloading.value = true
    showToast('正在准备下载…')
    try {
      await downloadNode(node)
      showToast('下载已交付保存')
    } catch (error) { showToast(normalizeErrorMessage(error, '下载失败')) }
    finally { downloading.value = false }
  }
}
</script>

<template>
  <MobilePreviewShell :open="open" :node="node" :siblings="siblings" :private-mode="privateMode" :allow-cross-space-images="allowCrossSpaceImages" :favorite="favorite" :favorite-busy="favoriteLoading || favoriteSaving"
    @close="emit('close')" @select="emit('select', $event)" @toggle-favorite="toggleFavorite" @detail="showDetails" @more="showMore" @share="showShare" />
  <ActionSheet v-model:open="moreOpen" :title="actionNode?.name" :actions="actions" @select="selectAction" />
  <NodeDetailSheet v-model:open="detailOpen" :node="actionNode" :space="space" :ancestors="detailAncestors" :favorite="favorite" :loading="detailLoading" :ephemeral="privateMode" />
  <ShareLinkSheet v-if="allowPublicShare && !privateMode" v-model:open="shareOpen" :node="actionNode" :space="space" />
</template>
