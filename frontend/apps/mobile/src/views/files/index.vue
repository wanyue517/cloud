<script setup lang="ts">
import { downloadNode } from '@/lib/download-node'
import { mobileThumbCache } from '@/lib/thumb-cache'
import { listOfflineEntries, removeOfflineFile } from '@/native/offline-cache'
import { audioState, stopAndCloseAudioPlayer } from '@/stores/audio-player'
import { smoothScrollTo } from '@/lib/motion'
import { pageScrollMemory, resetCurrentPageScroll } from '@/lib/page-scroll'
import { kPage } from 'konsta/vue'
import { computed, nextTick, onActivated, onBeforeUnmount, onDeactivated, onMounted, ref, watch } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import IosCheckbox from '@/components/ios/IosCheckbox.vue'
import { showConfirmDialog, showDialog, showToast } from '@/lib/feedback'
import {
  ArrowUpDown,
  ListChecks,
  ChevronDown,
  ChevronRight,
  Copy,
  Download,
  Eye,
  EyeOff,
  FolderInput,
  FolderPlus,
  LayoutGrid,
  List,
  MoreVertical,
  Search,
  Settings,
  Star,
  Trash2,
  Upload,
  Users,
} from '@lucide/vue'
import { canWriteInRole } from '@repo/drive-core/categories'
import { isConflictError, isLockedError, normalizeErrorMessage } from '@repo/drive-core/errors'
import { formatBytes, formatRelativeTime } from '@repo/drive-core/format'
import { clearPrivateSpaceToken, hasVaultToken, onPrivateSessionChange } from '@repo/session/request'
import { onAppStateChange } from '@/native'
import PrivateExpiryOverlay from '@/components/drive/PrivateExpiryOverlay.vue'
import { accountApi } from '@/api/account'
import {
  mobileDriveApi,
  type DirectoryStats,
  type DriveNode,
  type NodeListQuery,
  type Space,
} from '@/api/drive'
import {
  buildCategoryPills,
  buildNodeActions,
  formatSortLabel,
  loadFileViewMode,
  loadSortConfig,
  saveFileViewMode,
  saveSortConfig,
  triggerBlobDownload,
  type FileViewMode,
  type SortConfig,
} from '@/lib/file-actions'
import { formatBatchOutcomeMessage } from '@/lib/upload-engine'
import { canEditSpace, resolveActiveSpace } from '@/lib/spaces'
import { setTabBarHidden, showUndoToast } from '@/stores/mobile-ui'
import { fetchSpaces, spacesState, visibleSpaces } from '@/stores/spaces'
import { enqueueFilesWithGuard, onUploadCompleted } from '@/stores/uploads'
import { filesDirCache } from '@/lib/dir-cache'
import { supportsNativeLivePhoto, uploadNativeMedia } from '@/native/live-photo'
import { networkPrefs, networkStatus, shouldConfirmUploadOnNetwork } from '@/lib/network'
import {
  ActionSheet,
  EmptyState,
  ErrorState,
  FloatingActionButton,
  InfiniteList,
  PullRefresh,
  type MobileActionItem,
} from '@/components/common'
import CapturePreviewSheet from '@/components/drive/CapturePreviewSheet.vue'
import CreateActionSheet from '@/components/drive/CreateActionSheet.vue'
import FolderPickerSheet from '@/components/drive/FolderPickerSheet.vue'
import NodeDetailSheet from '@/components/drive/NodeDetailSheet.vue'
import DirectoryLoading from '@/components/common/DirectoryLoading.vue'
import NodeThumb from '@/components/drive/NodeThumb.vue'
import ParentFolderIcon from '@/components/drive/ParentFolderIcon.vue'
import RenameDialogSheet from '@/components/drive/RenameDialogSheet.vue'
import SortSheet from '@/components/drive/SortSheet.vue'
import SpaceFormSheet from '@/components/drive/SpaceFormSheet.vue'
import SpaceSwitcherSheet from '@/components/drive/SpaceSwitcherSheet.vue'
import UnlockHiddenSheet from '@/components/drive/UnlockHiddenSheet.vue'
import VersionsSheet from '@/components/drive/VersionsSheet.vue'
import VoiceRecorderSheet from '@/components/drive/VoiceRecorderSheet.vue'
import MobilePreviewShell from '@/components/preview/MobilePreviewShell.vue'
import FolderShareSheet from '@/components/share/FolderShareSheet.vue'
import ShareLinkSheet from '@/components/share/ShareLinkSheet.vue'
import SpaceMembersSheet from '@/components/share/SpaceMembersSheet.vue'

const PAGE_SIZE = 40

const route = useRoute()
const router = useRouter()

// Space modals
const switcherOpen = ref(false)
const formSheetOpen = ref(false)
const editingSpace = ref<Space | null>(null)

// Directory state
defineOptions({ name: 'TabFiles' })
const nodes = ref<DriveNode[]>([])
const ancestors = ref<DriveNode[]>([])
const stats = ref<DirectoryStats | null>(null)
const total = ref(0)
const page = ref(1)
const initialLoading = ref(true)
const loadingMore = ref(false)
const loadMoreError = ref(false)
const finished = ref(false)
const refreshing = ref(false)
const error = ref('')
const directoryLoading = ref(false)
// Folder-to-folder navigation keeps the previous list on screen (dimmed) until the new one arrives,
// instead of collapsing into the loading placeholder and jumping back.
const switchingDirectory = ref(false)
let loadedDirectoryKey = ''

// View / filter / sort / hidden state
const viewMode = ref<FileViewMode>(loadFileViewMode())
const sortConfig = ref<SortConfig>(loadSortConfig())
const activeCategory = ref<string>('ALL')
const showHidden = ref(false)
const sortSheetOpen = ref(false)
const unlockHiddenOpen = ref(false)
const hiddenExpiryOpen = ref(false)
let stopPrivateSession: (() => void) | undefined
let stopAppState: (() => void) | undefined
const breadcrumbRef = ref<HTMLElement | null>(null)

// Quick access pinned & favorite nodeIds sets (for accurate star / pin state)
const pinnedNodeIds = ref<Set<string>>(new Set())
const favoriteNodeIds = ref<Set<string>>(new Set())
let favoriteLoadSeq = 0
let favoriteSpace = ""
let favoriteLoadedAt = 0
const FAVORITE_STALE_MS = 60_000
const favoritePending = new Set<string>()

// Action sheets & dialogs
const createSheetOpen = ref(false)
const actionSheetOpen = ref(false)
const activeNode = ref<DriveNode | null>(null)
const detailSheetOpen = ref(false)
const versionsSheetOpen = ref(false)
const renameSheetOpen = ref(false)
const renameMode = ref<'create-folder' | 'rename'>('create-folder')
const renameSubmitting = ref(false)
const pickerOpen = ref(false)
const pickerMode = ref<'MOVE' | 'COPY'>('MOVE')
const pickerTargetScope = ref<'single' | 'batch'>('single')
const pickerSubmitting = ref(false)

// M017 Multi-select state
const selecting = ref(false)
const selectedNodeIds = ref<Set<string>>(new Set())
const batchBusy = ref(false)
let unsubUploadComplete: (() => void) | null = null

// Hidden file inputs for FAB upload & file replace
const mediaInputRef = ref<HTMLInputElement | null>(null)
const cameraPhotoInputRef = ref<HTMLInputElement | null>(null)
const cameraVideoInputRef = ref<HTMLInputElement | null>(null)
const fileInputRef = ref<HTMLInputElement | null>(null)
const replaceInputRef = ref<HTMLInputElement | null>(null)
const replacingNode = ref<DriveNode | null>(null)
const uploadingHint = ref('')

// M019 Capture preview & Voice recorder sheets
const capturePreviewOpen = ref(false)
const capturePreviewFile = ref<File | null>(null)
const capturePreviewKind = ref<'photo' | 'video'>('photo')
const voiceRecorderOpen = ref(false)

// M027/M028 Share sheets
const shareChoiceOpen = ref(false)
const shareLinkOpen = ref(false)
const folderShareOpen = ref(false)
const spaceMembersOpen = ref(false)
const shareTargetNode = ref<DriveNode | null>(null)

const shareChoiceActions = computed<MobileActionItem[]>(() => {
  const actions: MobileActionItem[] = [
    { key: 'link', name: '创建公开分享链接与二维码', subname: '支持提取码、有效期与微信口令' },
  ]
  if (shareTargetNode.value?.nodeType === 'FOLDER') {
    actions.push({ key: 'member', name: '共享文件夹给指定成员', subname: '授予可编辑或仅查看权限' })
  }
  return actions
})

function openShareForNode(node: DriveNode) {
  if (node.hidden) {
    showToast('隐藏项不可分享，请先取消隐藏')
    return
  }
  shareTargetNode.value = node
  if (node.nodeType === 'FOLDER') {
    shareChoiceOpen.value = true
  } else {
    shareLinkOpen.value = true
  }
}

function handleShareChoice(item: MobileActionItem) {
  if (item.key === 'link') shareLinkOpen.value = true
  else if (item.key === 'member') folderShareOpen.value = true
}

// AbortController & sequence guard for cancelling stale directory fetches
let directoryAbort: AbortController | null = null
let directorySeq = 0
const mountedReady = ref(false)

// Long-press handling
let longPressTimer: ReturnType<typeof setTimeout> | null = null
let longPressTriggered = false
let longPressOrigin: { x: number; y: number } | null = null

const isFilesRoute = computed(() => route.meta.tab === 'files')
const fileLocation = ref({ spaceId: '', folderId: '0' })
watch(() => [route.meta.tab, route.params.spaceId, route.params.folderId], ([tab, spaceId, folderId]) => {
  if (tab === 'files') fileLocation.value = { spaceId: String(spaceId || ''), folderId: String(folderId || '0') }
}, { immediate: true })
const routeSpaceId = computed(() => fileLocation.value.spaceId)
const routeFolderId = computed(() => fileLocation.value.folderId)
const directoryKey = computed(() => JSON.stringify([
  currentSpace.value?.id, routeFolderId.value, activeCategory.value,
  sortConfig.value.field, sortConfig.value.order, showHidden.value,
]))

const currentSpace = computed<Space | null>(() =>
  resolveActiveSpace(visibleSpaces.value, routeSpaceId.value),
)

const isWritable = computed(() => canWriteInRole(currentSpace.value?.role))

const selectedNodes = computed(() => nodes.value.filter(n => selectedNodeIds.value.has(n.id)))
const allNodesSelected = computed(
  () => nodes.value.length > 0 && nodes.value.every(n => selectedNodeIds.value.has(n.id)),
)
const pickerExcludeIds = computed(() => {
  if (pickerTargetScope.value === 'batch') {
    return selectedNodes.value.filter(n => n.nodeType === 'FOLDER').map(n => n.id)
  }
  return activeNode.value && activeNode.value.nodeType === 'FOLDER' ? [activeNode.value.id] : []
})

// M021 Route-synced preview state (?preview=<fileId>)
const previewNodeId = computed(() => (isFilesRoute.value && route.query.preview ? String(route.query.preview) : ''))
const previewNode = computed<DriveNode | null>(() => {
  if (!previewNodeId.value) return null
  return nodes.value.find(n => n.id === previewNodeId.value && n.nodeType === 'FILE') ?? null
})

function closePreview() {
  if (!route.query.preview) return
  const nextQuery = { ...route.query }
  delete nextQuery.preview
  void router.replace({ query: nextQuery })
}

// 深链（首页最近/快捷访问 → ?preview=id）目标可能不在首屏分页内：有界自动续页查找
const PREVIEW_SEEK_MAX_PAGES = 10
let previewSeekPages = 0
watch(
  () => [previewNodeId.value, nodes.value.length, initialLoading.value || switchingDirectory.value, loadingMore.value, finished.value] as const,
  async ([targetId, , isInitial, isMore, isFinished]) => {
    if (!targetId) {
      previewSeekPages = 0
      return
    }
    if (isInitial || isMore || previewNode.value) {
      if (previewNode.value) previewSeekPages = 0
      return
    }
    if (!isFinished && previewSeekPages < PREVIEW_SEEK_MAX_PAGES) {
      previewSeekPages += 1
      await onLoadMore()
      return
    }
    previewSeekPages = 0
    showToast('文件不存在、已被删除或不在当前目录')
    closePreview()
  },
)

function selectPreviewNode(target: DriveNode) {
  void router.replace({ query: { ...route.query, preview: target.id } })
}

async function toggleFavoriteDirect(node: DriveNode) {
  if (favoritePending.has(node.id) || currentSpace.value?.id !== node.spaceId) return
  favoritePending.add(node.id)
  favoriteLoadSeq++
  const next = !favoriteNodeIds.value.has(node.id)
  try {
    await mobileDriveApi.setFavorite(node.spaceId, node.id, next)
    if (currentSpace.value?.id !== node.spaceId) return
    const nextSet = new Set(favoriteNodeIds.value)
    if (next) nextSet.add(node.id)
    else nextSet.delete(node.id)
    favoriteNodeIds.value = nextSet
    showToast(next ? '已收藏' : '已取消收藏')
  } catch (err) {
    showToast(normalizeErrorMessage(err, '更新收藏失败'))
  } finally {
    favoritePending.delete(node.id)
    if (currentSpace.value?.id === node.spaceId) void loadSpaceFavorites(node.spaceId)
  }
}

function enterSelectMode(initialNodeId?: string) {
  selecting.value = true
  setTabBarHidden(true)
  const next = new Set(selectedNodeIds.value)
  if (initialNodeId) next.add(initialNodeId)
  selectedNodeIds.value = next
}

function exitSelectMode() {
  selecting.value = false
  selectedNodeIds.value = new Set()
  setTabBarHidden(false)
}

function toggleNodeSelection(nodeId: string) {
  const next = new Set(selectedNodeIds.value)
  if (next.has(nodeId)) next.delete(nodeId)
  else next.add(nodeId)
  selectedNodeIds.value = next
}

function toggleSelectAllNodes() {
  if (allNodesSelected.value) {
    selectedNodeIds.value = new Set()
  } else {
    selectedNodeIds.value = new Set(nodes.value.map(n => n.id))
  }
}

const categoryPills = computed(() => buildCategoryPills(stats.value))

const activeNodeActions = computed<MobileActionItem[]>(() => {
  if (!activeNode.value) return []
  return buildNodeActions(
    {
      id: activeNode.value.id,
      name: activeNode.value.name,
      nodeType: activeNode.value.nodeType,
      favorite: favoriteNodeIds.value.has(activeNode.value.id),
      hidden: activeNode.value.hidden,
      pinned: pinnedNodeIds.value.has(activeNode.value.id),
    },
    currentSpace.value?.role,
  )
})

function abortPendingDirectoryRequest() {
  if (directoryAbort) {
    directoryAbort.abort()
    directoryAbort = null
  }
}

function isAbortError(err: unknown): boolean {
  if (!err || typeof err !== 'object') return false
  const e = err as { name?: string; code?: string }
  return e.name === 'CanceledError' || e.name === 'AbortError' || e.code === 'ERR_CANCELED'
}

async function scrollBreadcrumbsToEnd() {
  await nextTick()
  if (breadcrumbRef.value) {
    smoothScrollTo(breadcrumbRef.value, breadcrumbRef.value.scrollTop, breadcrumbRef.value.scrollWidth)
  }
}

async function loadQuickAccessPins() {
  try {
    const list = await mobileDriveApi.listQuickAccess()
    pinnedNodeIds.value = new Set(list.map(i => i.nodeId))
  } catch {
    // non-critical
  }
}

async function loadSpaceFavorites(spaceId: string, force = false) {
  if (!force && favoriteSpace === spaceId && Date.now() - favoriteLoadedAt < FAVORITE_STALE_MS) return
  const seq = ++favoriteLoadSeq
  if (favoriteSpace !== spaceId) { favoriteSpace = spaceId; favoriteLoadedAt = 0; favoriteNodeIds.value = new Set() }
  if (favoritePending.size) return
  try {
    const ids = new Set<string>()
    for (let page = 1; ; page++) {
      const res = await mobileDriveApi.favoriteNodes(spaceId, page, 200)
      if (seq !== favoriteLoadSeq || currentSpace.value?.id !== spaceId) return
      for (const item of res.items) ids.add(item.id)
      if (res.items.length < 200 || page * 200 >= res.total) break
    }
    favoriteNodeIds.value = ids
    favoriteLoadedAt = Date.now()
  } catch {
    // Keep the last confirmed state for this space.
  }
}

async function loadDirectory(reset = true) {
  if (!isFilesRoute.value || hiddenExpiryOpen.value) return
  if (showHidden.value && !hasVaultToken()) { expireHiddenView(); return }
  const space = currentSpace.value
  if (!space) {
    nodes.value = []
    ancestors.value = []
    stats.value = null
    initialLoading.value = false
    finished.value = true
    return
  }

  const key = directoryKey.value
  const cachedSnapshot = reset && !refreshing.value && !showHidden.value && loadedDirectoryKey !== key
    ? filesDirCache.get(key)
    : undefined
  if (cachedSnapshot) {
    nodes.value = cachedSnapshot.items
    total.value = cachedSnapshot.total
    finished.value = cachedSnapshot.finished
    stats.value = cachedSnapshot.stats
    ancestors.value = cachedSnapshot.ancestors
    page.value = cachedSnapshot.pagesLoaded + 1
    loadedDirectoryKey = key
    initialLoading.value = false
    switchingDirectory.value = false
    void scrollBreadcrumbsToEnd()
  }
  const silent = reset && loadedDirectoryKey === key
  const pagesToRefresh = silent ? Math.max(1, page.value - 1) : !showHidden.value ? pageScrollMemory.depth('files:' + key) : 1
  if (reset) {
    void loadSpaceFavorites(space.id)
    abortPendingDirectoryRequest()
    directoryAbort = new AbortController()
    directorySeq += 1
    directoryLoading.value = true
    if (!silent) finished.value = false
    loadMoreError.value = false
    if (!refreshing.value && !silent) {
      if ((loadedDirectoryKey || nodes.value.length > 0) && !error.value) switchingDirectory.value = true
      else initialLoading.value = true
      // Trim the breadcrumb immediately when moving up so the path bar does not lag behind the route.
      const target = routeFolderId.value
      if (target === '0') ancestors.value = []
      else {
        const idx = ancestors.value.findIndex(item => item.id === target)
        if (idx >= 0) ancestors.value = ancestors.value.slice(0, idx + 1)
      }
    }
    error.value = ''
  }

  const seq = directorySeq
  const controller = directoryAbort ?? new AbortController()
  directoryAbort = controller
  const signal = controller.signal

  const folderId = routeFolderId.value
  const params: NodeListQuery = {
    parentId: folderId,
    page: reset ? 1 : page.value,
    pageSize: PAGE_SIZE,
    sort: sortConfig.value.field,
    order: sortConfig.value.order,
    hidden: showHidden.value,
  }
  if (activeCategory.value && activeCategory.value !== 'ALL') {
    params.category = activeCategory.value
  }

  try {
    const nodesPromise = reset && pagesToRefresh > 1
      ? Promise.all(Array.from({ length: pagesToRefresh }, (_, index) =>
        mobileDriveApi.nodes(space.id, { ...params, page: index + 1 }, signal),
      )).then(pages => ({ ...pages[0]!, items: pages.flatMap(result => result.items) }))
      : mobileDriveApi.nodes(space.id, params, signal)
    const statsPromise = reset
      ? mobileDriveApi.stats(space.id, folderId, showHidden.value, signal).catch(() => null)
      : Promise.resolve(stats.value)
    const ancestorsPromise =
      reset && folderId !== '0'
        ? mobileDriveApi.ancestors(space.id, folderId, signal).catch(() => [])
        : reset
          ? Promise.resolve<DriveNode[]>([])
          : Promise.resolve(ancestors.value)

    const [pageRes, statsRes, ancestorsRes] = await Promise.all([
      nodesPromise,
      statsPromise,
      ancestorsPromise,
    ])
    if (signal.aborted || seq !== directorySeq) return

    if (reset) {
      nodes.value = pageRes.items
      loadedDirectoryKey = key
      stats.value = statsRes
      const sameAncestors =
        ancestors.value.length === ancestorsRes.length &&
        ancestors.value.every((item, idx) => item.id === ancestorsRes[idx]?.id && item.name === ancestorsRes[idx]?.name)
      if (!sameAncestors) {
        ancestors.value = ancestorsRes
      }
      await scrollBreadcrumbsToEnd()
    } else {
      const existing = new Set(nodes.value.map(n => n.id))
      const appended = pageRes.items.filter(n => !existing.has(n.id))
      nodes.value = [...nodes.value, ...appended]
    }

    total.value = pageRes.total
    finished.value = nodes.value.length >= pageRes.total || pageRes.items.length < PAGE_SIZE * (reset ? pagesToRefresh : 1)
    page.value = reset ? pagesToRefresh + 1 : page.value + 1
    if (!showHidden.value) {
      pageScrollMemory.saveDepth('files:' + key, page.value - 1)
      filesDirCache.set(key, {
        items: nodes.value,
        total: total.value,
        finished: finished.value,
        stats: stats.value,
        ancestors: ancestors.value,
        pagesLoaded: Math.max(1, page.value - 1),
      })
    }
  } catch (err) {
    if (signal.aborted || seq !== directorySeq || isAbortError(err)) return
    if (isLockedError(err)) {
      expireHiddenView()
      clearPrivateSpaceToken()
      return
    }
    const status = (err as { httpStatus?: number; code?: number } | null)?.httpStatus
      ?? (err as { code?: number } | null)?.code
    if (reset && status === 404 && folderId !== '0') {
      const parentAncestor = ancestors.value.length >= 2 ? ancestors.value[ancestors.value.length - 2] : null
      showToast('当前目录不存在或已删除，已返回上级目录')
      if (parentAncestor) {
        await router.replace(`/files/${space.id}/folders/${parentAncestor.id}`)
      } else {
        await router.replace(`/files/${space.id}`)
      }
      return
    }
    const msg = normalizeErrorMessage(err, '加载目录失败')
    if (reset && !silent) {
      error.value = msg
    } else if (silent) {
      if (refreshing.value) showToast(msg)
    } else {
      loadMoreError.value = true
      showToast(msg)
    }
  } finally {
    if (!signal.aborted && seq === directorySeq) {
      initialLoading.value = false
      switchingDirectory.value = false
      directoryLoading.value = false
      loadingMore.value = false
      refreshing.value = false
    }
  }
}

async function onLoadMore() {
  if (!isFilesRoute.value || directoryLoading.value || finished.value || initialLoading.value || !currentSpace.value) {
    loadingMore.value = false
    return
  }
  loadingMore.value = true
  loadMoreError.value = false
  await loadDirectory(false)
}

function expireHiddenView() {
  const wasHidden = showHidden.value || nodes.value.some(n => n.hidden) || ancestors.value.some(n => n.hidden) || Boolean(activeNode.value?.hidden)
  if (wasHidden && isFilesRoute.value) hiddenExpiryOpen.value = true
  directorySeq++; abortPendingDirectoryRequest(); loadedDirectoryKey = ''
  showHidden.value = false; nodes.value = []; ancestors.value = []; stats.value = null
  directoryLoading.value = loadingMore.value = refreshing.value = switchingDirectory.value = false
  activeNode.value = null; replacingNode.value = null; shareTargetNode.value = null
  actionSheetOpen.value = detailSheetOpen.value = versionsSheetOpen.value = renameSheetOpen.value = pickerOpen.value = shareChoiceOpen.value = shareLinkOpen.value = folderShareOpen.value = unlockHiddenOpen.value = false
  exitSelectMode(); clearLongPress()
  if (isFilesRoute.value && currentSpace.value) { void router.replace(`/files/${currentSpace.value.id}`); if (!hiddenExpiryOpen.value) void loadDirectory(true) }
}
function resumeHiddenView() { hiddenExpiryOpen.value = false; showHidden.value = true; void loadDirectory(true) }
function leaveHiddenView() { hiddenExpiryOpen.value = false; showHidden.value = false; void loadDirectory(true) }
onMounted(async () => {
  stopPrivateSession = onPrivateSessionChange(event => {
    if (!event.scope && ['expired','lock'].includes(event.reason) && (showHidden.value || nodes.value.some(n => n.hidden) || ancestors.value.some(n => n.hidden))) expireHiddenView()
  })
  stopAppState = onAppStateChange(active => { if (active && showHidden.value && !hasVaultToken()) expireHiddenView() })
  unsubUploadComplete = onUploadCompleted(evt => {
    if (evt.spaceId === currentSpace.value?.id && evt.parentId === routeFolderId.value) {
      void loadDirectory(true)
    }
  })
  void loadQuickAccessPins()
  await fetchSpaces()
  if (isFilesRoute.value && !routeSpaceId.value && currentSpace.value) {
    await router.replace(`/files/${currentSpace.value.id}`)
  }
  mountedReady.value = true
})

onBeforeUnmount(() => {
  unsubUploadComplete?.()
  unsubUploadComplete = null
  stopPrivateSession?.(); stopAppState?.()
  exitSelectMode()
  abortPendingDirectoryRequest()
  clearLongPress()
})

let lastFilesActivatedAt = 0
const FILES_STALE_MS = 30_000

onActivated(() => {
  const now = Date.now()
  if (mountedReady.value && loadedDirectoryKey === directoryKey.value) {
    if (now - lastFilesActivatedAt < FILES_STALE_MS) return
    lastFilesActivatedAt = now
    void loadQuickAccessPins()
    void fetchSpaces(true)
    void loadDirectory(true)
  }
})
onDeactivated(() => {
  hiddenExpiryOpen.value = false
  if (showHidden.value) { showHidden.value = false; nodes.value = []; ancestors.value = []; loadedDirectoryKey = ''; abortPendingDirectoryRequest(); directorySeq++ }
  exitSelectMode()
  clearLongPress()
})

watch(
  () => [mountedReady.value, isFilesRoute.value, currentSpace.value?.id, routeFolderId.value] as const,
  ([ready, active, spaceId], [, , prevSpaceId]) => {
    if (!ready || !active || loadedDirectoryKey === directoryKey.value) return
    exitSelectMode()
    const savedCategory = pageScrollMemory.view(route.path)?.category
    activeCategory.value = typeof savedCategory === 'string' ? savedCategory : 'ALL'
    if (spaceId !== prevSpaceId) {
      showHidden.value = false
    }
    if (spaceId) {
      void loadDirectory(true)
    } else {
      nodes.value = []
      ancestors.value = []
      stats.value = null
      initialLoading.value = false
      switchingDirectory.value = false
      finished.value = true
    }
  },
)

function selectSpace(space: Space) {
  void router.push(`/files/${space.id}`)
}

function openCreateSpace() {
  editingSpace.value = null
  formSheetOpen.value = true
}

function openManageSpace(space: Space) {
  editingSpace.value = space
  formSheetOpen.value = true
}

async function onSpaceSaved(spaceId?: string) {
  await fetchSpaces(true)
  if (spaceId) {
    await router.push(`/files/${spaceId}`)
  }
}

async function onSpaceDeleted(deletedId: string) {
  await fetchSpaces(true)
  if (currentSpace.value?.id === deletedId || !currentSpace.value) {
    const fallback = visibleSpaces.value[0]
    if (fallback) {
      await router.replace(`/files/${fallback.id}`)
    } else {
      await router.replace('/files')
    }
  }
}

function goBreadcrumb(folderId?: string) {
  if (!currentSpace.value) return
  if ((folderId || '0') === routeFolderId.value) return
  if (!folderId) {
    ancestors.value = []
  } else {
    const idx = ancestors.value.findIndex(item => item.id === folderId)
    if (idx >= 0) ancestors.value = ancestors.value.slice(0, idx + 1)
  }
  void router.push(!folderId ? `/files/${currentSpace.value.id}` : `/files/${currentSpace.value.id}/folders/${folderId}`)
}

function goParentFolder() {
  if (routeFolderId.value === '0') return
  if (ancestors.value.at(-1)?.id === routeFolderId.value) {
    goBreadcrumb(ancestors.value.at(-2)?.id)
  } else if (ancestors.value.length > 0) {
    goBreadcrumb(ancestors.value.at(-1)?.id)
  } else {
    goBreadcrumb()
  }
}



function selectCategory(key: string) {
  if (activeCategory.value === key) return
  resetCurrentPageScroll(route.path)
  activeCategory.value = key
  if (!showHidden.value) pageScrollMemory.saveView(route.path, { category: key })
  void loadDirectory(true)
}

function toggleViewMode() {
  resetCurrentPageScroll(route.path)
  viewMode.value = viewMode.value === 'list' ? 'grid' : 'list'
  saveFileViewMode(viewMode.value)
  void accountApi.updatePreferences({ fileView: viewMode.value }).catch(() => undefined)
}

function onSortChange(next: SortConfig) {
  resetCurrentPageScroll(route.path)
  sortConfig.value = next
  saveSortConfig(next)
  void accountApi.updatePreferences({ fileSort: next.field }).catch(() => undefined)
  void loadDirectory(true)
}

function toggleHidden() {
  const space = currentSpace.value
  if (!space) return
  if (showHidden.value) {
    showHidden.value = false
    void loadDirectory(true)
    return
  }
  if (hasVaultToken()) {
    showHidden.value = true
    void loadDirectory(true)
  } else {
    unlockHiddenOpen.value = true
  }
}

function onHiddenUnlocked() {
  showHidden.value = true
  void loadDirectory(true)
}

function isMediaGridNode(node: DriveNode): boolean {
  if (node.nodeType !== 'FILE') return false
  const mime = (node.mimeType || '').toLowerCase()
  const ext = node.name.includes('.') ? node.name.split('.').pop()?.toLowerCase() || '' : ''
  return (
    mime.startsWith('image/') ||
    mime.startsWith('video/') ||
    /^(png|jpe?g|gif|webp|heic|heif|avif|bmp|mp4|mov|mkv|avi|webm|m4v|flv|wmv|ogv)$/.test(ext)
  )
}

function formatGridDate(iso?: string): string {
  if (!iso) return ''
  const d = new Date(iso)
  if (Number.isNaN(d.getTime())) return ''
  const y = d.getFullYear()
  const m = String(d.getMonth() + 1).padStart(2, '0')
  const day = String(d.getDate()).padStart(2, '0')
  return `${y}-${m}-${day}`
}

function openNode(node: DriveNode) {
  if (longPressTriggered) {
    longPressTriggered = false
    return
  }
  if (selecting.value) {
    toggleNodeSelection(node.id)
    return
  }
  if (node.nodeType === 'FOLDER') {
    if (!ancestors.value.some(item => item.id === node.id)) {
      ancestors.value = [...ancestors.value, node]
      void scrollBreadcrumbsToEnd()
    }
    void router.push(`/files/${node.spaceId}/folders/${node.id}`)
  } else {
    void router.push({ query: { ...route.query, preview: node.id } })
  }
}

function openNodeMenu(node: DriveNode) {
  activeNode.value = node
  actionSheetOpen.value = true
}

function onItemPointerDown(event: PointerEvent, node: DriveNode) {
  clearLongPress()
  longPressTriggered = false
  if (selecting.value || !event.isPrimary || event.button !== 0 || (event.target as Element).closest('button, input, label, a, [role="checkbox"]')) return
  longPressOrigin = { x: event.clientX, y: event.clientY }
  const target = event.currentTarget as HTMLElement
  target.setPointerCapture(event.pointerId)
  longPressTimer = setTimeout(() => {
    longPressTimer = null
    longPressTriggered = true
    openNodeMenu(node)
  }, 450)
}

function onItemPointerMove(event: PointerEvent) {
  if (longPressOrigin && Math.hypot(event.clientX - longPressOrigin.x, event.clientY - longPressOrigin.y) > 8) clearLongPress()
}

function onItemContextMenu(node: DriveNode) {
  clearLongPress()
  if (selecting.value || longPressTriggered) return
  longPressTriggered = true
  openNodeMenu(node)
}

function onItemKeyOpen(node: DriveNode) {
  longPressTriggered = false
  openNode(node)
}

function clearLongPress() {
  longPressOrigin = null
  if (longPressTimer) {
    clearTimeout(longPressTimer)
    longPressTimer = null
  }
}

async function onRefresh() {
  refreshing.value = true
  await Promise.all([fetchSpaces(true), loadQuickAccessPins()])
  await loadDirectory(true)
}

// Create folder & rename
function openCreateFolderDialog() {
  renameMode.value = 'create-folder'
  renameSheetOpen.value = true
}

function openRenameDialog(node: DriveNode) {
  activeNode.value = node
  renameMode.value = 'rename'
  renameSheetOpen.value = true
}

async function handleRenameOrCreateSubmit(name: string) {
  const space = currentSpace.value
  if (!space) return
  renameSubmitting.value = true
  try {
    if (renameMode.value === 'create-folder') {
      await mobileDriveApi.createFolder(space.id, routeFolderId.value, name)
      showToast('文件夹已创建')
    } else if (activeNode.value) {
      await mobileDriveApi.updateNode(activeNode.value, name)
      showToast('已重命名')
    }
    renameSheetOpen.value = false
    await loadDirectory(true)
  } catch (err) {
    if (isConflictError(err)) {
      showToast('文件已被其他端修改，已自动刷新')
      renameSheetOpen.value = false
      await loadDirectory(true)
    } else {
      showToast(normalizeErrorMessage(err, '操作失败'))
    }
  } finally {
    renameSubmitting.value = false
  }
}

// FAB upload handlers
const liveUploading = ref(false)
async function triggerNativeMediaUpload() {
  const space = currentSpace.value
  const parentId = routeFolderId.value
  if (!space || liveUploading.value) return
  if (!networkStatus.online) { showToast('当前无网络连接，请联网后上传'); return }
  liveUploading.value = true
  let lastLiveRefreshAt = 0
  let pendingLiveRefreshTimer: ReturnType<typeof setTimeout> | null = null
  const scheduleLiveRefresh = () => {
    const trigger = () => {
      pendingLiveRefreshTimer = null
      lastLiveRefreshAt = Date.now()
      if (currentSpace.value?.id === space.id && routeFolderId.value === parentId) {
        void loadDirectory(true)
      }
    }
    const elapsed = Date.now() - lastLiveRefreshAt
    if (elapsed >= 800) {
      if (pendingLiveRefreshTimer) { clearTimeout(pendingLiveRefreshTimer); pendingLiveRefreshTimer = null }
      trigger()
    } else if (!pendingLiveRefreshTimer) {
      pendingLiveRefreshTimer = setTimeout(trigger, 800 - elapsed)
    }
  }
  try {
    const result = await uploadNativeMedia(space.id, parentId, message => { uploadingHint.value = message }, async bytes => {
      if (!shouldConfirmUploadOnNetwork(networkPrefs, networkStatus)) return true
      try {
        await showConfirmDialog({ title: '移动网络上传提醒', message: `当前为移动网络，仍要上传所选照片和视频（${formatBytes(bytes)}）吗？` })
        return true
      } catch { return false }
    }, () => {
      scheduleLiveRefresh()
    })
    if (pendingLiveRefreshTimer) { clearTimeout(pendingLiveRefreshTimer); pendingLiveRefreshTimer = null }
    if (result.uploaded > 0 && currentSpace.value?.id === space.id && routeFolderId.value === parentId) {
      await loadDirectory(true)
    }
    if (!result.cancelled) showToast(`已上传 ${result.uploaded} 项${result.errors.length ? `，${result.errors.length} 项失败：${result.errors[0]}` : ''}`)
  } catch (error) {
    if ((error as { code?: string }).code !== 'CANCELLED') showToast(normalizeErrorMessage(error, '实况照片上传失败'))
  } finally {
    if (pendingLiveRefreshTimer) { clearTimeout(pendingLiveRefreshTimer); pendingLiveRefreshTimer = null }
    liveUploading.value = false
    uploadingHint.value = ''
  }
}

let mediaPickWaitTimer: ReturnType<typeof setTimeout> | null = null
let mediaPickFocusCleanup: (() => void) | null = null

function clearMediaPickWait() {
  if (mediaPickWaitTimer) {
    clearTimeout(mediaPickWaitTimer)
    mediaPickWaitTimer = null
  }
  mediaPickFocusCleanup?.()
  mediaPickFocusCleanup = null
  if (uploadingHint.value.startsWith('系统正在导出所选照片/视频')) {
    uploadingHint.value = ''
  }
}

function triggerMediaUpload() {
  if (supportsNativeLivePhoto()) { void triggerNativeMediaUpload(); return }
  clearMediaPickWait()
  const onReturnFocus = () => {
    mediaPickFocusCleanup?.()
    mediaPickFocusCleanup = null
    // 手机系统相册返回后，若系统正在导出/转码 HEIC 或大视频，change 事件会延迟数秒到数十秒，先给出友好等待提示
    mediaPickWaitTimer = setTimeout(() => {
      uploadingHint.value = '系统正在导出所选照片/视频，请稍候…（大文件可在「上传文件」选原件跳过转码）'
      mediaPickWaitTimer = setTimeout(() => {
        clearMediaPickWait()
      }, 45_000)
    }, 350)
  }
  window.addEventListener('focus', onReturnFocus, { once: true })
  mediaPickFocusCleanup = () => window.removeEventListener('focus', onReturnFocus)
  mediaInputRef.value?.click()
}

function triggerPhotoCapture() {
  cameraPhotoInputRef.value?.click()
}

function triggerVideoCapture() {
  cameraVideoInputRef.value?.click()
}

function openVoiceRecorder() {
  voiceRecorderOpen.value = true
}

function triggerFileUpload() {
  fileInputRef.value?.click()
}

function handleCapturedFile(kind: 'photo' | 'video', event: Event) {
  const input = event.target as HTMLInputElement
  const file = input.files?.[0] ?? null
  input.value = ''
  if (!file) return
  capturePreviewKind.value = kind
  capturePreviewFile.value = file
  capturePreviewOpen.value = true
}

async function handleConfirmedMediaUpload(file: File) {
  const space = currentSpace.value
  if (!space) return
  const enqueued = await enqueueFilesWithGuard(space.id, routeFolderId.value, [file])
  if (enqueued) {
    showToast(`已加入上传队列：${file.name}`)
  }
}

async function handleSelectedFiles(event: Event) {
  clearMediaPickWait()
  const input = event.target as HTMLInputElement
  const files = input.files ? Array.from(input.files) : []
  input.value = ''
  const space = currentSpace.value
  if (!space || files.length === 0) return

  const enqueued = await enqueueFilesWithGuard(space.id, routeFolderId.value, files)
  if (enqueued) {
    showToast(`已加入上传队列（${files.length} 个文件）`)
  }
}

function handlePickerCancel() {
  clearMediaPickWait()
}

async function handleReplaceFileChange(event: Event) {
  const input = event.target as HTMLInputElement
  const file = input.files?.[0]
  input.value = ''
  const target = replacingNode.value
  replacingNode.value = null
  if (!file || !target) return

  uploadingHint.value = `正在替换 ${target.name}…`
  try {
    await mobileDriveApi.replaceFile(target, file)
    showToast('已替换并生成新版本')
    await loadDirectory(true)
  } catch (err) {
    if (isConflictError(err)) {
      showToast('文件已被其他端修改，已自动刷新')
      await loadDirectory(true)
    } else {
      showToast(normalizeErrorMessage(err, '替换文件失败'))
    }
  } finally {
    uploadingHint.value = ''
  }
}

// Node ActionSheet handler
async function handleNodeAction(item: MobileActionItem) {
  const node = activeNode.value
  const space = currentSpace.value
  if (!node || !space) return

  switch (item.key) {
    case 'open':
      longPressTriggered = false
      openNode(node)
      return

    case 'download':
      try {
        showToast('正在准备下载…')
        await downloadNode(node)
      } catch (err) {
        showToast(normalizeErrorMessage(err, '下载失败'))
      }
      return

    case 'share':
      openShareForNode(node)
      return

    case 'favorite':
      await toggleFavoriteDirect(node)
      return

    case 'pin': {
      if (node.hidden) {
        showToast('隐藏项不可固定到快捷访问')
        return
      }
      const next = !pinnedNodeIds.value.has(node.id)
      try {
        await mobileDriveApi.setPin(node.spaceId, node.id, next)
        if (next) pinnedNodeIds.value.add(node.id)
        else pinnedNodeIds.value.delete(node.id)
        showToast(next ? '已固定到快捷访问' : '已取消快捷访问')
      } catch (err) {
        showToast(normalizeErrorMessage(err, '更新快捷访问失败'))
      }
      return
    }

    case 'rename':
      openRenameDialog(node)
      return

    case 'move':
      pickerTargetScope.value = 'single'
      pickerMode.value = 'MOVE'
      pickerOpen.value = true
      return

    case 'copy':
      pickerTargetScope.value = 'single'
      pickerMode.value = 'COPY'
      pickerOpen.value = true
      return

    case 'versions':
      versionsSheetOpen.value = true
      return

    case 'replace':
      replacingNode.value = node
      replaceInputRef.value?.click()
      return

    case 'hidden': {
      const next = !node.hidden
      try {
        await mobileDriveApi.setHidden(node.spaceId, node.id, next)
        mobileThumbCache.clear()
        if (next) {
          // Directory privacy affects descendants, so conservatively purge cached entries in this space.
          const entries = listOfflineEntries().filter(e => e.spaceId === node.spaceId && (node.nodeType === 'FOLDER' || e.nodeId === node.id))
          await Promise.all(entries.map(e => removeOfflineFile(e.nodeId)))
          if (audioState.track?.spaceId === node.spaceId && (node.nodeType === 'FOLDER' || audioState.track.nodeId === node.id)) stopAndCloseAudioPlayer()
        }
        showToast(next ? '已设为隐藏' : '已取消隐藏')
        await loadDirectory(true)
      } catch (err) {
        showToast(normalizeErrorMessage(err, '更新隐藏状态失败'))
      }
      return
    }

    case 'detail':
      detailSheetOpen.value = true
      return

    case 'delete':
      await confirmTrashNode(node)
      return
  }
}

async function handleTransferConfirm(payload: {
  targetSpaceId: string
  targetParentId: string
  targetLabel: string
}) {
  if (pickerTargetScope.value === 'batch') {
    await executeBatchTransfer(payload)
    return
  }
  const node = activeNode.value
  if (!node) return
  pickerSubmitting.value = true
  try {
    if (pickerMode.value === 'MOVE' && payload.targetSpaceId === node.spaceId) {
      const oldParentId = node.parentId
      await mobileDriveApi.updateNode(node, node.name, payload.targetParentId)
      pickerOpen.value = false
      await loadDirectory(true)
      const receipt = await mobileDriveApi
        .issueUndo({
          spaceId: node.spaceId,
          actionType: 'MOVE',
          summary: `已移动「${node.name}」`,
          nodeId: node.id,
          oldParentId,
        })
        .catch(() => null)
      if (receipt?.tokenId) {
        showUndoToast({
          tokenId: receipt.tokenId,
          summary: receipt.summary || `已移动「${node.name}」`,
          onUndo: async tokenId => {
            await mobileDriveApi.executeUndo(tokenId)
            showToast('已撤销移动')
            await loadDirectory(true)
          },
        })
      } else {
        showToast(`已移动到 ${payload.targetLabel}`)
      }
    } else {
      await mobileDriveApi.transferNode(
        node,
        payload.targetSpaceId,
        payload.targetParentId,
        pickerMode.value,
      )
      pickerOpen.value = false
      showToast(
        pickerMode.value === 'MOVE'
          ? `已移动到 ${payload.targetLabel}`
          : `已复制到 ${payload.targetLabel}`,
      )
      await loadDirectory(true)
    }
  } catch (err) {
    if (isConflictError(err)) {
      showToast('文件已被其他端修改，已自动刷新')
      pickerOpen.value = false
      await loadDirectory(true)
    } else {
      showToast(normalizeErrorMessage(err, pickerMode.value === 'MOVE' ? '移动失败' : '复制失败'))
    }
  } finally {
    pickerSubmitting.value = false
  }
}

// M017 Batch operations
function openBatchPicker(mode: 'MOVE' | 'COPY') {
  if (selectedNodeIds.value.size === 0) return
  pickerTargetScope.value = 'batch'
  pickerMode.value = mode
  pickerOpen.value = true
}

async function executeBatchTransfer(payload: {
  targetSpaceId: string
  targetParentId: string
  targetLabel: string
}) {
  const space = currentSpace.value
  const ids = Array.from(selectedNodeIds.value)
  if (!space || ids.length === 0) return
  pickerSubmitting.value = true
  try {
    const res = await mobileDriveApi.executeBatch(space.id, {
      action: pickerMode.value,
      nodeIds: ids,
      targetSpaceId: Number(payload.targetSpaceId),
      targetParentId: Number(payload.targetParentId),
    })
    pickerOpen.value = false
    const summary = formatBatchOutcomeMessage(pickerMode.value === 'MOVE' ? '批量移动' : '批量复制', res)
    if (summary.ok) {
      showToast(summary.title)
    } else {
      await showDialog({ title: summary.title, message: summary.detail, confirmButtonText: '知道了' })
    }
    exitSelectMode()
    await loadDirectory(true)
  } catch (err) {
    showToast(normalizeErrorMessage(err, '批量操作失败'))
  } finally {
    pickerSubmitting.value = false
  }
}

async function executeBatchDelete() {
  const space = currentSpace.value
  const ids = Array.from(selectedNodeIds.value)
  if (!space || ids.length === 0 || batchBusy.value) return
  try {
    await showConfirmDialog({
      title: '批量移入回收站',
      message: `确定将选中的 ${ids.length} 项移入回收站吗？`,
      confirmButtonText: '移入回收站',
      confirmButtonColor: 'var(--destructive)',
    })
  } catch {
    return
  }

  batchBusy.value = true
  try {
    const res = await mobileDriveApi.executeBatch(space.id, {
      action: 'DELETE',
      nodeIds: ids,
    })
    const summary = formatBatchOutcomeMessage('批量删除', res)
    if (summary.ok) {
      showToast(summary.title)
    } else {
      await showDialog({ title: summary.title, message: summary.detail, confirmButtonText: '知道了' })
    }
    exitSelectMode()
    await loadDirectory(true)
  } catch (err) {
    showToast(normalizeErrorMessage(err, '批量删除失败'))
  } finally {
    batchBusy.value = false
  }
}

async function executeBatchZipDownload() {
  const space = currentSpace.value
  const ids = Array.from(selectedNodeIds.value)
  if (!space || ids.length === 0 || batchBusy.value) return
  batchBusy.value = true
  uploadingHint.value = `正在打包 ${ids.length} 项为 ZIP…`
  try {
    const job = await mobileDriveApi.createZipBatch(space.id, ids)
    const blob = await mobileDriveApi.downloadZipBatch(job.id)
    await triggerBlobDownload(blob, `${space.name}-${ids.length}项.zip`)
    showToast('打包文件已交付保存')
    exitSelectMode()
  } catch (err) {
    showToast(normalizeErrorMessage(err, '打包下载失败'))
  } finally {
    batchBusy.value = false
    uploadingHint.value = ''
  }
}

async function confirmTrashNode(node: DriveNode) {
  try {
    await showConfirmDialog({
      title: '移入回收站',
      message: `确定将「${node.name}」移入回收站吗？10 秒内可撤销，或在回收站中恢复。`,
      confirmButtonText: '移入回收站',
      confirmButtonColor: 'var(--destructive)',
    })
  } catch {
    return
  }

  try {
    await mobileDriveApi.trashNode(node)
    await loadDirectory(true)
    const receipt = await mobileDriveApi
      .issueUndo({
        spaceId: node.spaceId,
        actionType: 'TRASH',
        summary: `已删除「${node.name}」`,
        nodeId: node.id,
        oldParentId: node.parentId,
      })
      .catch(() => null)

    if (receipt?.tokenId) {
      showUndoToast({
        tokenId: receipt.tokenId,
        summary: receipt.summary || `已删除「${node.name}」`,
        onUndo: async tokenId => {
          await mobileDriveApi.executeUndo(tokenId)
          showToast('已撤销删除')
          await loadDirectory(true)
        },
      })
    } else {
      showToast('已移入回收站')
    }
  } catch (err) {
    if (isConflictError(err)) {
      showToast('文件已被其他端修改，已自动刷新')
      await loadDirectory(true)
    } else {
      showToast(normalizeErrorMessage(err, '删除失败'))
    }
  }
}
</script>

<template>
  <k-page class="fixed-tab-header ios-page flex-1 min-h-0 flex flex-col bg-background text-foreground">
    <!-- 顶部空间切换栏 / 多选顶栏 -->
    <header class="m-files-header relative z-20 shrink-0 safe-top">
      <div v-if="selecting" class="flex min-h-[68px] items-center justify-between gap-2 px-3.5 py-3">
        <button
          type="button"
          class="rounded-lg px-2 py-1 text-sm text-muted-foreground active:bg-accent"
          @click="exitSelectMode"
        >
          取消
        </button>
        <span class="text-sm font-semibold text-foreground">
          已选 {{ selectedNodeIds.size }} 项
        </span>
        <button
          type="button"
          class="rounded-lg px-2 py-1 text-sm font-medium text-primary active:bg-accent"
          @click="toggleSelectAllNodes"
        >
          {{ allNodesSelected ? '取消全选' : '全选' }}
        </button>
      </div>

      <div v-else class="m-files-titlebar">
        <h1 class="min-w-0">
          <button type="button" class="flex min-h-11 max-w-full items-center gap-1" :aria-label="`切换空间，当前${currentSpace?.name || '未选择'}`" @click="switcherOpen = true">
            <span class="truncate">{{ currentSpace?.name || (spacesState.loading ? '加载中…' : '选择空间') }}</span>
            <ChevronDown :size="18" class="shrink-0 text-muted-foreground" />
          </button>
        </h1>
        <div class="flex shrink-0 items-center -mr-2">
          <button v-if="nodes.length" type="button" class="m-header-action m-icon-action m-icon-action-plain text-muted-foreground" aria-label="多选" @click="enterSelectMode()"><ListChecks :size="20" /></button>
          <button v-if="currentSpace?.kind === 'SHARED'" type="button" class="m-header-action m-icon-action m-icon-action-plain text-muted-foreground" aria-label="空间成员" @click="spaceMembersOpen = true"><Users :size="20" /></button>
          <button v-if="canEditSpace(currentSpace)" type="button" class="m-header-action m-icon-action m-icon-action-plain text-muted-foreground" aria-label="空间设置" @click="currentSpace && openManageSpace(currentSpace)"><Settings :size="20" /></button>
          <button type="button" class="m-header-action m-icon-action m-icon-action-plain text-muted-foreground" aria-label="搜索" @click="router.push('/search')"><Search :size="20" /></button>
        </div>
      </div>

      <!-- 面包屑条：固定高度常驻占位，避免进入/返回目录时下方分类条与工具条跳动 -->
      <nav
        ref="breadcrumbRef"
        aria-label="目录路径"
        class="m-file-breadcrumb flex h-11 min-h-11 shrink-0 items-center gap-1 overflow-x-auto whitespace-nowrap px-3.5 text-xs text-muted-foreground no-scrollbar"
        :class="{ invisible: !currentSpace }"
      >
        <button
          type="button"
          class="shrink-0 rounded-md px-1.5 py-0.5 active:bg-accent"
          :class="routeFolderId === '0' ? 'font-semibold text-foreground' : 'text-muted-foreground'"
          @click="goBreadcrumb()"
        >
          {{ currentSpace?.name || '目录' }}
        </button>
        <TransitionGroup name="m-crumb" tag="span" class="m-breadcrumb-track">
          <span v-for="(anc, idx) in ancestors" :key="anc.id" class="m-crumb-item">
            <ChevronRight :size="13" class="shrink-0 opacity-60" />
            <button
              type="button"
              class="shrink-0 max-w-[140px] truncate rounded-md px-1.5 py-0.5 active:bg-accent"
              :class="idx === ancestors.length - 1 ? 'font-semibold text-foreground' : 'text-muted-foreground'"
              @click="goBreadcrumb(anc.id)"
            >
              {{ anc.name }}
            </button>
          </span>
        </TransitionGroup>
      </nav>

      <!-- 目录分类统计胶囊条 -->
      <div
        class="file-category-strip flex h-10 min-h-10 shrink-0 items-center gap-2 overflow-x-auto overflow-y-hidden touch-pan-x px-3.5 py-1.5 no-scrollbar"
        :class="{ invisible: !currentSpace }"
      >
        <button
          v-for="pill in categoryPills"
          :key="pill.key"
          :aria-pressed="activeCategory === pill.key"
          type="button"
          class="file-filter-button relative inline-flex shrink-0 items-center justify-center rounded-full px-3 py-1.5 text-[13px] font-medium transition-colors"
          :class="
            activeCategory === pill.key
              ? 'bg-primary text-primary-foreground font-medium'
              : 'bg-muted text-muted-foreground active:bg-accent'
          "
          @click="selectCategory(pill.key)"
        >
          {{ pill.label }}
          <span class="ml-0.5 opacity-80">{{ pill.count }}</span>
        </button>
        <span
          v-if="stats && stats.folders > 0"
          class="file-filter-label inline-flex shrink-0 items-center justify-center rounded-full border border-border px-3 py-1 text-[13px] font-medium text-muted-foreground"
        >
          文件夹 {{ stats.folders }}
        </span>
      </div>

      <!-- 工具条：排序 / 隐藏项 / 视图切换 -->
      <div
        class="m-files-toolbar flex min-h-11 items-center justify-between gap-2 py-1.5 text-xs"
        :class="{ invisible: !currentSpace }"
      >
        <div class="flex items-center gap-2 min-w-0">
          <button
            type="button"
          class="file-filter-button relative inline-flex items-center gap-1.5 rounded-xl px-2 py-1.5 text-[13px] text-muted-foreground active:bg-accent"
            @click="sortSheetOpen = true"
          >
            <ArrowUpDown :size="16" />
            <span>{{ formatSortLabel(sortConfig) }}</span>
          </button>

          <button
            type="button"
            class="file-filter-button relative inline-flex items-center gap-1.5 rounded-xl px-2 py-1.5 text-[13px] transition-colors"
            :class="showHidden ? 'bg-primary/10 text-primary font-medium' : 'text-muted-foreground active:bg-accent'"
            @click="toggleHidden"
          >
            <Eye v-if="showHidden" :size="16" />
            <EyeOff v-else :size="16" />
            <span>{{ showHidden ? '含隐藏项' : '隐藏项' }}</span>
          </button>
        </div>

        <button
          type="button"
          class="m-icon-action m-icon-action-plain -mr-2 text-muted-foreground"
          :aria-label="viewMode === 'list' ? '切换网格视图' : '切换列表视图'"
          @click="toggleViewMode"
        >
          <LayoutGrid v-if="viewMode === 'list'" :size="20" />
          <List v-else :size="20" />
        </button>
      </div>
    </header>
    <div v-if="switchingDirectory" class="m-dir-progress shrink-0" aria-hidden="true" />

    <!-- 上传进度轻提示条 -->
    <Transition name="m-slide-down">
      <div
        v-if="uploadingHint"
        class="ios-route-status text-primary"
      >
        <span class="truncate">{{ uploadingHint }}</span>
      </div>
    </Transition>

    <PullRefresh data-page-scroll class="tab-body-scroll" v-model="refreshing" @refresh="onRefresh">
      <DirectoryLoading v-if="initialLoading" />
      <ErrorState v-else-if="error" :message="error" @retry="loadDirectory(true)" />
      <EmptyState
        v-else-if="!currentSpace"
        title="还没有可用空间"
        description="创建一个个人空间或共享空间开始管理文件"
        action-text="新建空间"
        @action="openCreateSpace"
      />
      <div v-else-if="!directoryLoading && nodes.length === 0 && routeFolderId === '0'" class="px-6 pt-4 pb-4 text-center">
        <EmptyState
          class="!py-6"
          :title="activeCategory === 'ALL' ? '当前目录为空' : '该分类下暂无文件'"
          :description="
            activeCategory === 'ALL'
              ? isWritable
                ? '点击下方按钮快速新建文件夹或上传文件'
                : '当前空间为只读权限，暂无可查看内容'
              : '可切换其他分类筛选或查看全部'
          "
        />
        <div v-if="activeCategory === 'ALL' && isWritable" class="mt-2 flex items-center justify-center gap-3">
          <button
            type="button"
            class="inline-flex items-center gap-1.5 rounded-full border border-border bg-card px-4 py-2 text-xs font-medium text-foreground active:bg-accent"
            @click="openCreateFolderDialog"
          >
            <FolderPlus :size="15" />
            <span>新建文件夹</span>
          </button>
          <button
            type="button"
            class="inline-flex items-center gap-1.5 rounded-full bg-primary px-4 py-2 text-xs font-medium text-primary-foreground active:opacity-90"
            @click="triggerFileUpload"
          >
            <Upload :size="15" />
            <span>上传文件</span>
          </button>
        </div>
      </div>

      <InfiniteList
        v-else
        v-model:loading="loadingMore"
        v-model:error="loadMoreError"
        :class="{ 'm-dir-switching': switchingDirectory }"
        :finished="finished"
        :finished-text="total > PAGE_SIZE ? `已全部加载（共 ${total} 项）` : ''"
        @load="onLoadMore"
      >
        <!-- 列表视图 -->
        <div v-if="viewMode === 'list'" class="ios-file-list m-record-group divide-y divide-border mx-5 mt-3">
          <div
            v-if="routeFolderId !== '0' && !selecting"
            role="button"
            tabindex="0"
            class="file-node-row m-record-row flex items-center gap-3 select-none active:bg-accent/50"
            aria-label="返回上一级"
            @click="goParentFolder"
            @keydown.enter.self.prevent="goParentFolder"
            @keydown.space.self.prevent="goParentFolder"
          >
            <ParentFolderIcon variant="list" />
            <div class="flex-1 min-w-0">
              <p class="text-sm font-medium truncate text-foreground">返回上一级</p>
              <p class="text-xs text-muted-foreground mt-0.5 truncate">回到上一层目录</p>
            </div>
          </div>
          <div
            v-for="node in nodes"
            :key="node.id"
            class="file-node-row m-record-row flex items-center gap-3 select-none active:bg-accent/50"
            role="button" tabindex="0" :aria-label="node.name" draggable="false"
            @click="openNode(node)"
            @pointerdown="onItemPointerDown($event, node)"
            @pointermove="onItemPointerMove"
            @pointerup="clearLongPress"
            @pointercancel="clearLongPress"
            @lostpointercapture="clearLongPress"
            @contextmenu.prevent="onItemContextMenu(node)"
            @dragstart.prevent
            @keydown.enter.self.prevent="onItemKeyOpen(node)"
            @keydown.space.self.prevent="onItemKeyOpen(node)"
            @keydown.shift.f10.self.prevent="onItemContextMenu(node)"
          >
            <IosCheckbox
              v-if="selecting"
              :model-value="selectedNodeIds.has(node.id)"
              @click.stop
              @update:model-value="toggleNodeSelection(node.id)"
            />

            <NodeThumb :node="node" variant="list" :ephemeral="node.hidden" />

            <div class="flex-1 min-w-0">
              <div class="flex items-center gap-1.5">
                <p class="text-sm font-medium truncate text-foreground">{{ node.name }}</p>
                <Star
                  v-if="favoriteNodeIds.has(node.id)"
                  :size="12"
                  class="shrink-0 text-amber-500 fill-amber-500"
                />
                <EyeOff
                  v-if="node.hidden"
                  :size="12"
                  class="shrink-0 text-muted-foreground"
                />
              </div>
              <p class="text-xs text-muted-foreground mt-0.5 truncate">
                {{ node.nodeType === 'FOLDER' ? '文件夹' : formatBytes(node.size) }} · {{ formatRelativeTime(node.updatedAt) }}
              </p>
            </div>

            <button
              v-if="!selecting"
              type="button"
              class="m-icon-action m-icon-action-plain text-muted-foreground"
              aria-label="更多操作"
              @click.stop="openNodeMenu(node)"
            >
              <MoreVertical :size="17" />
            </button>
          </div>
        </div>

        <!-- 3 列网格视图 -->
        <div v-else class="m-file-grid grid grid-cols-3 m-page pt-3" :class="nodes.length > 0 ? 'pb-24' : 'pb-2'">
          <div
            v-if="routeFolderId !== '0' && !selecting"
            role="button"
            tabindex="0"
            class="file-grid-card file-folder-card flex flex-col select-none"
            aria-label="返回上一级"
            @click="goParentFolder"
            @keydown.enter.self.prevent="goParentFolder"
            @keydown.space.self.prevent="goParentFolder"
          >
            <div class="relative flex w-full items-end justify-center pb-1" style="aspect-ratio: 4/3">
              <ParentFolderIcon variant="grid" />
            </div>
            <div class="flex items-center gap-1 px-2 pb-2 pt-0 text-center">
              <div class="min-w-0 flex-1">
                <p class="truncate text-xs font-medium leading-snug text-foreground">返回上一级</p>
              </div>
            </div>
          </div>
          <div
            v-for="node in nodes"
            :key="node.id"
            class="file-grid-card flex flex-col overflow-hidden rounded-2xl border select-none"
            :class="node.nodeType === 'FOLDER' ? 'file-folder-card border-transparent bg-transparent' : 'border-border/60 bg-card'"
            role="button" tabindex="0" :aria-label="node.name" draggable="false"
            @click="openNode(node)"
            @pointerdown="onItemPointerDown($event, node)"
            @pointermove="onItemPointerMove"
            @pointerup="clearLongPress"
            @pointercancel="clearLongPress"
            @lostpointercapture="clearLongPress"
            @contextmenu.prevent="onItemContextMenu(node)"
            @dragstart.prevent
            @keydown.enter.self.prevent="onItemKeyOpen(node)"
            @keydown.space.self.prevent="onItemKeyOpen(node)"
            @keydown.shift.f10.self.prevent="onItemContextMenu(node)"
          >
            <div class="relative">
              <NodeThumb :node="node" variant="grid" :aspect-ratio="node.nodeType === 'FOLDER' ? '4:3' : '1:1'" :ephemeral="node.hidden" />
              <span
                v-if="isMediaGridNode(node)"
                class="pointer-events-none absolute bottom-1.5 right-1.5 rounded-md bg-black/55 px-1.5 py-0.5 text-[10px] font-medium leading-tight text-white"
              >
                {{ formatBytes(node.size) }}
              </span>
              <div
                v-if="selecting"
                class="absolute top-1.5 left-1.5 flex h-5 w-5 items-center justify-center"
                @click.stop
              >
                <IosCheckbox
                  class="file-thumbnail-selection"
                  :class="{ 'file-thumbnail-selection-checked': selectedNodeIds.has(node.id) }"
                  :model-value="selectedNodeIds.has(node.id)"
                  @update:model-value="toggleNodeSelection(node.id)"
                />
              </div>
              <Star
                v-if="favoriteNodeIds.has(node.id)"
                :size="13"
                class="absolute top-1.5 right-1.5 text-amber-500 fill-amber-500 drop-shadow"
              />
            </div>
            <div
              class="flex items-center gap-1 px-2 pb-2"
              :class="node.nodeType === 'FOLDER' ? 'pt-0 text-center' : 'pt-1.5'"
            >
              <div class="min-w-0 flex-1">
                <p class="truncate text-xs font-medium leading-snug text-foreground" :title="node.name">
                  {{ node.name }}
                </p>
                <p v-if="node.nodeType !== 'FOLDER'" class="mt-0.5 truncate text-[10px] leading-tight text-muted-foreground">
                  {{ isMediaGridNode(node) ? formatGridDate(node.updatedAt) : `${formatGridDate(node.updatedAt)} · ${formatBytes(node.size)}` }}
                </p>
              </div>
            </div>
          </div>
        </div>

        <div v-if="!directoryLoading && nodes.length === 0 && routeFolderId !== '0'" class="px-6 pt-2 pb-4 text-center">
          <EmptyState
            class="!py-4"
            :title="activeCategory === 'ALL' ? '当前目录为空' : '该分类下暂无文件'"
            :description="
              activeCategory === 'ALL'
                ? isWritable
                  ? '点击下方按钮快速新建文件夹或上传文件'
                  : '当前空间为只读权限，暂无可查看内容'
                : '可切换其他分类筛选或查看全部'
            "
          />
          <div v-if="activeCategory === 'ALL' && isWritable" class="mt-2 flex items-center justify-center gap-3">
            <button
              type="button"
              class="inline-flex items-center gap-1.5 rounded-full border border-border bg-card px-4 py-2 text-xs font-medium text-foreground active:bg-accent"
              @click="openCreateFolderDialog"
            >
              <FolderPlus :size="15" />
              <span>新建文件夹</span>
            </button>
            <button
              type="button"
              class="inline-flex items-center gap-1.5 rounded-full bg-primary px-4 py-2 text-xs font-medium text-primary-foreground active:opacity-90"
              @click="triggerFileUpload"
            >
              <Upload :size="15" />
              <span>上传文件</span>
            </button>
          </div>
        </div>
      </InfiniteList>
    </PullRefresh>

    <!-- 右下角新建/上传 FAB（VIEWER 或多选模式隐藏） -->
    <Transition name="m-pop">
      <FloatingActionButton
        v-if="currentSpace && isWritable && !selecting"
        @click="createSheetOpen = true"
      />
    </Transition>

    <!-- M017 底部批量操作栏（多选模式替代底部 Tab） -->
    <Transition name="m-slide-up">
      <div
        v-if="selecting"
        class="fixed inset-x-0 bottom-0 z-30 border-t border-border bg-card/95 backdrop-blur safe-bottom px-2 py-2"
      >
      <div class="grid gap-1" :class="isWritable ? 'grid-cols-4' : 'grid-cols-2'">
        <button
          v-if="isWritable"
          type="button"
          class="flex flex-col items-center gap-1 rounded-xl py-1.5 text-foreground active:bg-accent disabled:opacity-40"
          :disabled="selectedNodeIds.size === 0 || batchBusy"
          @click="openBatchPicker('MOVE')"
        >
          <FolderInput :size="18" />
          <span class="text-xs">移动</span>
        </button>

        <button
          type="button"
          class="flex flex-col items-center gap-1 rounded-xl py-1.5 text-foreground active:bg-accent disabled:opacity-40"
          :disabled="selectedNodeIds.size === 0 || batchBusy"
          @click="openBatchPicker('COPY')"
        >
          <Copy :size="18" />
          <span class="text-xs">复制</span>
        </button>

        <button
          type="button"
          class="flex flex-col items-center gap-1 rounded-xl py-1.5 text-foreground active:bg-accent disabled:opacity-40"
          :disabled="selectedNodeIds.size === 0 || batchBusy"
          @click="executeBatchZipDownload"
        >
          <Download :size="18" />
          <span class="text-xs">打包下载</span>
        </button>

        <button
          v-if="isWritable"
          type="button"
          class="flex flex-col items-center gap-1 rounded-xl py-1.5 text-destructive active:bg-destructive/10 disabled:opacity-40"
          :disabled="selectedNodeIds.size === 0 || batchBusy"
          @click="executeBatchDelete"
        >
          <Trash2 :size="18" />
          <span class="text-xs">删除</span>
        </button>
      </div>
    </div>
    </Transition>

    <!-- 隐藏文件选择器 -->
    <input
      ref="mediaInputRef"
      type="file"
      accept="image/*,video/*"
      multiple
      class="hidden"
      @change="handleSelectedFiles"
      @cancel="handlePickerCancel"
    />
    <input
      ref="cameraPhotoInputRef"
      type="file"
      accept="image/*"
      capture="environment"
      class="hidden"
      @change="handleCapturedFile('photo', $event)"
    />
    <input
      ref="cameraVideoInputRef"
      type="file"
      accept="video/*"
      capture="environment"
      class="hidden"
      @change="handleCapturedFile('video', $event)"
    />
    <input
      ref="fileInputRef"
      type="file"
      multiple
      class="hidden"
      @change="handleSelectedFiles"
    />
    <input
      ref="replaceInputRef"
      type="file"
      class="hidden"
      @change="handleReplaceFileChange"
    />

    <!-- 各类 BottomSheet 与 ActionSheet -->
    <SpaceSwitcherSheet
      v-model:open="switcherOpen"
      :spaces="visibleSpaces"
      :current-space-id="currentSpace?.id || ''"
      @select="selectSpace"
      @create="openCreateSpace"
      @manage="openManageSpace"
    />

    <SpaceFormSheet
      v-model:open="formSheetOpen"
      :space="editingSpace"
      @saved="onSpaceSaved"
      @deleted="onSpaceDeleted"
    />

    <SortSheet
      v-model:open="sortSheetOpen"
      :model-value="sortConfig"
      @update:model-value="onSortChange"
    />

    <PrivateExpiryOverlay :open="hiddenExpiryOpen && isFilesRoute" @unlocked="resumeHiddenView" @leave="leaveHiddenView" />
    <UnlockHiddenSheet
      v-model:open="unlockHiddenOpen"
      :space-id="currentSpace?.id || ''"
      :space-name="currentSpace?.name"
      @unlocked="onHiddenUnlocked"
    />

    <CreateActionSheet
      v-model:open="createSheetOpen"
      @create-folder="openCreateFolderDialog"
      @upload-media="triggerMediaUpload"
      @capture-photo="triggerPhotoCapture"
      @capture-video="triggerVideoCapture"
      @record-voice="openVoiceRecorder"
      @upload-files="triggerFileUpload"
    />

    <CapturePreviewSheet
      v-model:open="capturePreviewOpen"
      :file="capturePreviewFile"
      :kind="capturePreviewKind"
      @confirm="handleConfirmedMediaUpload"
    />

    <VoiceRecorderSheet
      v-model:open="voiceRecorderOpen"
      @recorded="handleConfirmedMediaUpload"
    />

    <MobilePreviewShell
      :open="Boolean(previewNode)"
      :node="previewNode"
      :private-mode="Boolean(previewNode?.hidden)"
      :siblings="nodes"
      :favorite="previewNode ? favoriteNodeIds.has(previewNode.id) : false"
      @close="closePreview"
      @select="selectPreviewNode"
      @toggle-favorite="toggleFavoriteDirect"
      @detail="node => { activeNode = node; detailSheetOpen = true }"
      @more="node => openNodeMenu(node)"
      @share="openShareForNode"
    />

    <ActionSheet
      v-model:open="shareChoiceOpen"
      title="选择分享方式"
      :actions="shareChoiceActions"
      @select="handleShareChoice"
    />

    <ShareLinkSheet
      v-model:open="shareLinkOpen"
      :node="shareTargetNode"
      :space="currentSpace"
    />

    <FolderShareSheet
      v-model:open="folderShareOpen"
      :node="shareTargetNode"
      :space="currentSpace"
    />

    <SpaceMembersSheet
      v-model:open="spaceMembersOpen"
      :space-id="currentSpace?.id || ''"
      :space-name="currentSpace?.name"
    />

    <ActionSheet
      v-model:open="actionSheetOpen"
      :title="activeNode?.name || ''"
      :actions="activeNodeActions"
      @select="handleNodeAction"
    />

    <RenameDialogSheet
      v-model:open="renameSheetOpen"
      :mode="renameMode"
      :initial-name="activeNode?.name || ''"
      :is-folder="renameMode === 'create-folder' || activeNode?.nodeType === 'FOLDER'"
      :submitting="renameSubmitting"
      @submit="handleRenameOrCreateSubmit"
    />

    <NodeDetailSheet
      v-model:open="detailSheetOpen"
      :ephemeral="Boolean(activeNode?.hidden)"
      :node="activeNode"
      :space="currentSpace"
      :ancestors="ancestors"
      :favorite="activeNode ? favoriteNodeIds.has(activeNode.id) : false"
    />

    <VersionsSheet
      v-model:open="versionsSheetOpen"
      :private-mode="Boolean(activeNode?.hidden)"
      :node="activeNode"
      :space="currentSpace"
      @restored="loadDirectory(true)"
    />

    <FolderPickerSheet
      v-model:open="pickerOpen"
      :mode="pickerMode"
      :source-space-id="pickerTargetScope === 'batch' ? currentSpace?.id || '' : activeNode?.spaceId || currentSpace?.id || ''"
      :source-parent-id="pickerTargetScope === 'batch' ? routeFolderId : activeNode?.parentId || routeFolderId"
      :exclude-node-ids="pickerExcludeIds"
      :title="
        pickerTargetScope === 'batch'
          ? `${pickerMode === 'MOVE' ? '批量移动' : '批量复制'}（已选 ${selectedNodeIds.size} 项）`
          : activeNode
            ? `${pickerMode === 'MOVE' ? '移动' : '复制'}「${activeNode.name}」`
            : undefined
      "
      :submitting="pickerSubmitting"
      @confirm="handleTransferConfirm"
    />
  </k-page>
</template>
