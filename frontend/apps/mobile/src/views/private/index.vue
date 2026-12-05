<script setup lang="ts">
import CloudIllustration from '@repo/ui/CloudIllustration.vue'
import { computed, nextTick, onBeforeUnmount, onMounted, ref } from 'vue'
import { useRouter } from 'vue-router'
import PrivateExpiryOverlay from '@/components/drive/PrivateExpiryOverlay.vue'
import IosButton from '@/components/ios/IosButton.vue'
import IosCheckbox from '@/components/ios/IosCheckbox.vue'
import IosSwitch from '@/components/ios/IosSwitch.vue'
import { showConfirmDialog, showToast } from '@/lib/feedback'
import { onPrivateSessionChange, trackPrivateSpace } from '@repo/session/private-session'
import { downloadNode } from '@/lib/download-node'
import { canWriteInRole } from '@repo/drive-core/categories'
import {
  ArrowUpDown,
  ChevronRight,
  Copy,
  Eye,
  Fingerprint,
  FolderInput,
  FolderPlus,
  LayoutGrid,
  List,
  ListChecks,
  Lock,
  Loader2,
  MoreVertical,
  Plus,
  Trash2,
  Upload,
} from '@lucide/vue'
import { normalizeErrorMessage } from '@repo/drive-core/errors'
import { formatBytes, formatRelativeTime } from '@repo/drive-core/format'
import {
  clearPrivateSpaceToken,
  hasVaultToken,
  setVaultToken,
} from '@repo/session/request'
import { accountApi } from '@/api/account'
import {
  mobileDriveApi,
  type DriveNode,
  type Space,
  type PrivateNodeItem,
  type PrivateSpaceItem,
} from '@/api/drive'
import {
  formatSortLabel,
  loadFileViewMode,
  loadSortConfig,
  saveFileViewMode,
  saveSortConfig,
  type FileViewMode,
  type SortConfig,
} from '@/lib/file-actions'
import { privateDirCache } from '@/lib/dir-cache'
import { smoothScrollTo } from '@/lib/motion'
import { getMobileThumbWidth, networkPrefs, networkStatus, shouldConfirmUploadOnNetwork } from '@/lib/network'
import { handleVaultLockedError } from '@/lib/private-vault'
import { privateThumbCache, supportsFileThumbnail, thumbnailCacheKey } from '@/lib/thumb-cache'
import { supportsNativeLivePhoto, uploadNativeMedia } from '@/native/live-photo'
import { isVaultBiometricEnrolled, supportsVaultBiometric, unlockVaultWithBiometric, unlockVaultWithPassword } from '@/native/vault-biometric'
import {
  checkBiometricAvailability,
  loadSecurityLockPrefs,
  mobileCapabilities,
  onAppStateChange,
  type BiometricAvailability,
} from '@/native'
import { fetchSpaces } from '@/stores/spaces'
import { enqueueFilesWithGuard, onUploadCompleted, pauseUploadTask, uploadState } from '@/stores/uploads'
import { ActionSheet, BottomSheet, EmptyState, InfiniteList, MobileShell, type MobileActionItem } from '@/components/common'
import DirectoryLoading from '@/components/common/DirectoryLoading.vue'
import FolderPickerSheet from '@/components/drive/FolderPickerSheet.vue'
import VersionsSheet from '@/components/drive/VersionsSheet.vue'
import NodeDetailSheet from '@/components/drive/NodeDetailSheet.vue'
import NodeThumb from '@/components/drive/NodeThumb.vue'
import ParentFolderIcon from '@/components/drive/ParentFolderIcon.vue'
import RenameDialogSheet from '@/components/drive/RenameDialogSheet.vue'
import SortSheet from '@/components/drive/SortSheet.vue'
import ManagedMediaPreview from '@/components/preview/ManagedMediaPreview.vue'

type VaultTab = 'spaces' | 'hidden'

const router = useRouter()
const expiryOpen = ref(false)
let stopAppState: (() => void) | undefined
const unlocked = ref(false)
const checkingSession = ref(hasVaultToken())
const sessionError = ref('')
const password = ref('')
const unlocking = ref(false)
const unlockError = ref('')
const biometricInfo = ref<BiometricAvailability>({
  available: false,
  biometryType: 'none',
  label: '不支持',
})
const biometricVaultEnabled = ref(loadSecurityLockPrefs().biometricVaultEnabled)
let autoBiometricTriggered = false

const VAULT_UNLOCK_METHOD_KEY = 'cloudlane:vault-unlock-method'

function loadPreferredUnlockMethod(): 'biometric' | 'password' {
  try {
    return localStorage.getItem(VAULT_UNLOCK_METHOD_KEY) === 'password' ? 'password' : 'biometric'
  } catch {
    return 'biometric'
  }
}

const preferredUnlockMethod = ref<'biometric' | 'password'>(loadPreferredUnlockMethod())
const canUseBiometric = computed(() =>
  biometricInfo.value.available && biometricVaultEnabled.value && supportsVaultBiometric() && isVaultBiometricEnrolled(),
)
const activeUnlockMode = computed<'biometric' | 'password'>(() =>
  canUseBiometric.value && preferredUnlockMethod.value === 'biometric' ? 'biometric' : 'password',
)

function switchUnlockMethod(method: 'biometric' | 'password') {
  preferredUnlockMethod.value = method
  unlockError.value = ''
  try { localStorage.setItem(VAULT_UNLOCK_METHOD_KEY, method) } catch { /* ignore */ }
}

let vaultViewAlive = true
async function handleBiometricVaultCheck() {
  if (unlocking.value) return
  unlocking.value = true
  unlockError.value = ''
  try {
    const idleMinutes = loadSecurityLockPrefs().vaultIdleMinutes
    const res = await unlockVaultWithBiometric(idleMinutes)
    if (!vaultViewAlive) { void mobileDriveApi.lockCurrentPrivateSession(res.privateToken).catch(() => {}); return }
    switchUnlockMethod('biometric')
    setVaultToken(res.privateToken, { expiresAt: res.expiresAt, idleMinutes: res.idleMinutes })
    await loadOverview()
  } catch (err) { if (vaultViewAlive) unlockError.value = normalizeErrorMessage(err, '请先使用密码完成一次验证') }
  finally { unlocking.value = false }
}

const activeTab = ref<VaultTab>('spaces')
const loadingOverview = ref(false)
const privateSpaces = ref<PrivateSpaceItem[]>([])
const hiddenItems = ref<PrivateNodeItem[]>([])

// Active private space browsing (aligned with global file view & sort preferences)
const activeSpace = ref<PrivateSpaceItem | null>(null)
const currentFolderId = ref('0')
const folderTrail = ref<{ id: string; name: string }[]>([])
const spaceNodes = ref<DriveNode[]>([])
const loadingNodes = ref(false)
const switchingPrivateDir = ref(false)
const loadingMoreNodes = ref(false)
const loadMoreNodesError = ref(false)
const privatePage = ref(1)
const privateHasMore = ref(false)
const PRIVATE_PAGE_SIZE = 60
const privateViewMode = ref<FileViewMode>(loadFileViewMode())
const privateSortConfig = ref<SortConfig>(loadSortConfig())
const sortSheetOpen = ref(false)
const privateBreadcrumbRef = ref<HTMLElement | null>(null)
let privateDirAbort: AbortController | null = null

function privateDirCacheKey(spaceId: string, folderId: string) {
  return `${spaceId}:${folderId}:${privateSortConfig.value.field}:${privateSortConfig.value.order}`
}

async function scrollPrivateBreadcrumbsToEnd() {
  await nextTick()
  if (privateBreadcrumbRef.value) {
    smoothScrollTo(privateBreadcrumbRef.value, privateBreadcrumbRef.value.scrollTop, privateBreadcrumbRef.value.scrollWidth)
  }
}

function isAbortError(err: unknown): boolean {
  if (!err || typeof err !== 'object') return false
  const e = err as { name?: string; code?: string }
  return e.name === 'CanceledError' || e.name === 'AbortError' || e.code === 'ERR_CANCELED'
}

function togglePrivateViewMode() {
  const next: FileViewMode = privateViewMode.value === 'list' ? 'grid' : 'list'
  privateViewMode.value = next
  saveFileViewMode(next)
  void accountApi.updatePreferences({ fileView: next }).catch(() => undefined)
}

function onPrivateSortChange(next: SortConfig) {
  privateSortConfig.value = next
  saveSortConfig(next)
  void accountApi.updatePreferences({ fileSort: next.field }).catch(() => undefined)
  if (activeSpace.value) {
    void loadPrivateSpaceNodes(activeSpace.value, currentFolderId.value)
  }
}

/** 仅在私密会话有效期间，以低并发预加载首屏媒体缩略图到纯内存缓存（绝不落盘，锁定即清空） */
function preloadPrivateThumbnails(
  items: Array<{ id: string; spaceId: string; name: string; nodeType: 'FILE' | 'FOLDER'; mimeType?: string; currentVersionId?: string | null; revision?: number }>,
  seq: number,
) {
  if (!hasVaultToken() || !networkStatus.online) return
  const targets = items.filter((n) => supportsFileThumbnail(n)).slice(0, 24)
  if (targets.length === 0) return
  const width = getMobileThumbWidth(networkPrefs, networkStatus)
  let cursor = 0
  const workers = Math.min(4, targets.length)
  for (let i = 0; i < workers; i++) {
    void (async () => {
      while (cursor < targets.length) {
        if (seq !== privateLoadSeq || !hasVaultToken() || !vaultViewAlive) return
        const node = targets[cursor++]!
        const key = thumbnailCacheKey(node, width)
        if (privateThumbCache.get(key)) continue
        try {
          await privateThumbCache.getOrFetch(key, () =>
            mobileDriveApi.thumbnail(node.spaceId, node.id, width, node.currentVersionId ?? undefined),
          )
        } catch {
          // ignore individual thumbnail prefetch error
        }
      }
    })()
  }
}

// Create private space / folder / upload / preview
const createSpaceOpen = ref(false)
const newSpaceName = ref('')
const creatingSpace = ref(false)
const createFolderOpen = ref(false)
const creatingFolder = ref(false)
const uploadInputRef = ref<HTMLInputElement | null>(null)
const uploadMenuOpen = ref(false)
const liveUploading = ref(false)
const uploadingHint = ref('')
const previewNode = ref<DriveNode | null>(null)

const privateUploadActions: MobileActionItem[] = [
  { key: 'album', name: '从相册上传', subname: '支持实况照片（Live Photo）与原画视频' },
  { key: 'file', name: '上传文件', subname: '选择本地任意文档或文件' },
]

let unsubUpload: (() => void) | null = null
let unsubVault: (() => void) | undefined
let privateLoadSeq = 0
const operationNode = ref<DriveNode | null>(null)
const menuOpen = ref(false)
const renameOpen = ref(false)
const operationBusy = ref(false)
const pickerOpen = ref(false)
const transferMode = ref<'MOVE' | 'COPY'>('MOVE')
const pickerTargetScope = ref<'single' | 'batch'>('single')
const selecting = ref(false)
const selectedNodeIds = ref<Set<string>>(new Set())
const batchBusy = ref(false)
const privacyOpen = ref(false)
const targetSpaces = ref<Space[]>([])
const pendingTarget = ref<{ targetSpaceId: string; targetParentId: string; targetLabel: string } | null>(null)
const versionsOpen = ref(false)
const detailOpen = ref(false)
const detailPath = ref<DriveNode[]>([])
const selectedNodes = computed(() => spaceNodes.value.filter(n => selectedNodeIds.value.has(n.id)))
const allNodesSelected = computed(() => spaceNodes.value.length > 0 && selectedNodeIds.value.size === spaceNodes.value.length)
const pickerExcludeIds = computed(() => {
  if (pickerTargetScope.value === 'batch') {
    return selectedNodes.value.filter(n => n.nodeType === 'FOLDER').map(n => n.id)
  }
  return operationNode.value ? [operationNode.value.id] : []
})
const operationSpace = computed<Space | null>(() => targetSpaces.value.find(sp => sp.id === operationNode.value?.spaceId) ??
  (activeSpace.value && activeSpace.value.id === operationNode.value?.spaceId ? {
    id: activeSpace.value.id, name: activeSpace.value.name, kind: activeSpace.value.kind, role: 'OWNER',
    icon: activeSpace.value.icon || '', color: activeSpace.value.color, description: '', sortOrder: 0, ownerName: '',
  } : null))
const actions = computed<MobileActionItem[]>(() => {
  const n = operationNode.value
  if (!n) return []
  const items: MobileActionItem[] = []
  if (n.nodeType === 'FILE' || activeSpace.value) items.push({ key: 'open', name: n.nodeType === 'FILE' ? '预览' : '打开文件夹' })
  if (n.nodeType === 'FILE') items.push({ key: 'download', name: '下载原文件' })
  items.push({ key: 'rename', name: '重命名' }, { key: 'move', name: '移动到…' }, { key: 'copy', name: '复制到…' })
  if (n.nodeType === 'FILE') items.push({ key: 'versions', name: '历史版本' })
  items.push({ key: 'detail', name: '详情' }, { key: 'delete', name: '移入回收站', danger: true })
  return items
})
const privacyActions = computed<MobileActionItem[]>(() => {
  const target = targetSpaces.value.find(sp => sp.id === pendingTarget.value?.targetSpaceId)
  const label = pickerTargetScope.value === 'batch' ? '内容' : operationNode.value?.nodeType === 'FOLDER' ? '文件夹' : '文件'
  return [
    { key: 'HIDDEN', name: `设为隐藏${label}`, subname: '保留私密保护，仅本人普通空间支持', disabled: target?.kind !== 'PERSONAL' || target?.role !== 'OWNER' },
    { key: 'NORMAL', name: `设为普通${label}`, subname: target?.kind === 'SHARED' ? '共享空间成员将可查看普通内容' : '移出后普通内容可直接查看', danger: true },
  ]
})

function enterSelectMode(initialNodeId?: string) {
  if (!activeSpace.value || !unlocked.value || !hasVaultToken()) return
  selecting.value = true
  const next = new Set(selectedNodeIds.value)
  if (initialNodeId) next.add(initialNodeId)
  selectedNodeIds.value = next
}

function exitSelectMode() {
  selecting.value = false
  selectedNodeIds.value = new Set()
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
    selectedNodeIds.value = new Set(spaceNodes.value.map(n => n.id))
  }
}

let pressTimer: ReturnType<typeof setTimeout> | undefined
let pressOrigin: {x: number; y: number} | undefined
let suppressClickUntil = 0
function clearPress() { if (pressTimer) clearTimeout(pressTimer); pressTimer = undefined; pressOrigin = undefined }
function openPrivateMenu(node: DriveNode) {
  if (!unlocked.value || !hasVaultToken() || operationBusy.value || selecting.value) return
  operationNode.value = node
  menuOpen.value = true
}
function startPress(e: PointerEvent, node: DriveNode) {
  clearPress()
  suppressClickUntil = 0
  if (selecting.value || !e.isPrimary || e.button !== 0 || (e.target as Element).closest('button')) return
  pressOrigin = { x: e.clientX, y: e.clientY }
  pressTimer = setTimeout(() => { suppressClickUntil = Date.now() + 900; clearPress(); openPrivateMenu(node) }, 450)
}
function movePress(e: PointerEvent) { if (pressOrigin && Math.hypot(e.clientX - pressOrigin.x, e.clientY - pressOrigin.y) > 8) clearPress() }
function contextMenu(node: DriveNode) { if (selecting.value) return; clearPress(); suppressClickUntil = Date.now() + 900; openPrivateMenu(node) }
function clickPrivateNode(node: DriveNode) {
  if (Date.now() < suppressClickUntil) return
  if (selecting.value) {
    toggleNodeSelection(node.id)
    return
  }
  openPrivateNode(node)
}
async function refreshPrivate() {
  if (!unlocked.value || !hasVaultToken()) return
  if (activeSpace.value) await loadPrivateSpaceNodes(activeSpace.value, currentFolderId.value)
  else await loadOverview()
}
function privateError(error: unknown, fallback: string) {
  if (!handleVaultLockedError(error, () => clearPrivateSpaceToken(), onVault423)) showToast(normalizeErrorMessage(error, fallback))
}
async function selectPrivateAction(action: MobileActionItem) {
  const node = operationNode.value
  if (!node || !hasVaultToken() || operationBusy.value) return
  try {
    switch (action.key) {
      case 'open': openPrivateNode(node); return
      case 'download': operationBusy.value = true; await downloadNode(node); showToast('下载已交付保存'); return
      case 'rename': renameOpen.value = true; return
      case 'versions': versionsOpen.value = true; return
      case 'detail': {
        const path = (await mobileDriveApi.ancestors(node.spaceId, node.id)).filter(n => n.id !== node.id)
        if (hasVaultToken() && operationNode.value?.id === node.id) { detailPath.value = path; detailOpen.value = true }
        return
      }
      case 'move': case 'copy': {
        operationBusy.value = true
        const spaces = await mobileDriveApi.spaces()
        if (!hasVaultToken() || operationNode.value?.id !== node.id) return
        targetSpaces.value = spaces.filter(sp => canWriteInRole(sp.role))
        pickerTargetScope.value = 'single'
        transferMode.value = action.key === 'move' ? 'MOVE' : 'COPY'
        pickerOpen.value = true
        return
      }
      case 'delete':
        try { await showConfirmDialog({ title: '移入回收站', message: `确定移除「${node.name}」？`, confirmButtonText: '移入回收站' }) } catch { return }
        if (!hasVaultToken()) return
        operationBusy.value = true
        await mobileDriveApi.trashNode(node)
        showToast('已移入回收站')
        await refreshPrivate()
    }
  } catch (error) { privateError(error, '文件操作失败') }
  finally { operationBusy.value = false }
}
async function renamePrivate(name: string) {
  const node = operationNode.value
  if (!node || !hasVaultToken() || operationBusy.value) return
  operationBusy.value = true
  try {
    await mobileDriveApi.updateNode(node, name)
    renameOpen.value = false
    showToast('已重命名')
    await refreshPrivate()
  } catch (error) { privateError(error, '重命名失败') }
  finally { operationBusy.value = false }
}
async function openBatchPicker(mode: 'MOVE' | 'COPY') {
  if (selectedNodes.value.length === 0 || !activeSpace.value || !hasVaultToken() || batchBusy.value || operationBusy.value) return
  batchBusy.value = true
  try {
    const spaces = await mobileDriveApi.spaces()
    if (!hasVaultToken() || !activeSpace.value) return
    targetSpaces.value = spaces.filter(sp => canWriteInRole(sp.role))
    pickerTargetScope.value = 'batch'
    transferMode.value = mode
    pickerOpen.value = true
  } catch (error) {
    privateError(error, '加载目标空间失败')
  } finally {
    batchBusy.value = false
  }
}

async function confirmPrivateTransfer(target: { targetSpaceId: string; targetParentId: string; targetLabel: string }) {
  const sourceSpaceId = pickerTargetScope.value === 'batch' ? activeSpace.value?.id : operationNode.value?.spaceId
  const source = targetSpaces.value.find(sp => sp.id === sourceSpaceId)
  const destination = targetSpaces.value.find(sp => sp.id === target.targetSpaceId)
  if (!sourceSpaceId || !source || !destination || !hasVaultToken()) return
  if (pickerTargetScope.value === 'batch' && selectedNodes.value.length === 0) return
  if (pickerTargetScope.value === 'single' && !operationNode.value) return
  pendingTarget.value = target
  if (source.kind === 'PRIVATE' && destination.kind !== 'PRIVATE' && source.id !== destination.id) {
    pickerOpen.value = false
    privacyOpen.value = true
  } else await executePrivateTransfer('PRESERVE')
}
async function executePrivateTransfer(privacy: 'PRESERVE' | 'HIDDEN' | 'NORMAL') {
  const target = pendingTarget.value
  if (!target || !hasVaultToken() || operationBusy.value || batchBusy.value) return
  if (pickerTargetScope.value === 'batch') {
    const items = [...selectedNodes.value]
    if (items.length === 0) return
    batchBusy.value = true
    let succeeded = 0
    let failed = 0
    let lastError = ''
    try {
      for (const item of items) {
        if (!hasVaultToken()) return
        try {
          await mobileDriveApi.transferNode(item, target.targetSpaceId, target.targetParentId, transferMode.value, privacy)
          succeeded += 1
        } catch (error) {
          if (handleVaultLockedError(error, () => clearPrivateSpaceToken(), onVault423)) return
          failed += 1
          lastError = normalizeErrorMessage(error, '操作失败')
        }
      }
      pickerOpen.value = privacyOpen.value = false
      pendingTarget.value = null
      const verb = transferMode.value === 'MOVE' ? '移动' : '复制'
      if (failed === 0) {
        showToast(`已${verb} ${succeeded} 项`)
      } else if (succeeded > 0) {
        showToast(`已${verb} ${succeeded} 项，${failed} 项失败：${lastError}`)
      } else {
        showToast(`批量${verb}失败：${lastError}`)
      }
      exitSelectMode()
      await refreshPrivate()
    } finally {
      batchBusy.value = false
    }
    return
  }
  const node = operationNode.value
  if (!node) return
  operationBusy.value = true
  try {
    await mobileDriveApi.transferNode(node, target.targetSpaceId, target.targetParentId, transferMode.value, privacy)
    pickerOpen.value = privacyOpen.value = false
    pendingTarget.value = null
    showToast(transferMode.value === 'MOVE' ? '已移动' : '已复制')
    await refreshPrivate()
  } catch (error) {
    privateError(error, '移动或复制失败')
    if (hasVaultToken() && operationNode.value?.id === node.id) pickerOpen.value = true
  }
  finally { operationBusy.value = false }
}

async function executeBatchDelete() {
  const items = [...selectedNodes.value]
  if (items.length === 0 || !hasVaultToken() || batchBusy.value || operationBusy.value) return
  try {
    await showConfirmDialog({
      title: '批量移入回收站',
      message: `确定将选中的 ${items.length} 项移入回收站吗？`,
      confirmButtonText: '移入回收站',
      confirmButtonColor: 'var(--destructive)',
    })
  } catch {
    return
  }
  if (!hasVaultToken()) return
  batchBusy.value = true
  let succeeded = 0
  let failed = 0
  let lastError = ''
  try {
    for (const item of items) {
      if (!hasVaultToken()) return
      try {
        await mobileDriveApi.trashNode(item)
        succeeded += 1
      } catch (error) {
        if (handleVaultLockedError(error, () => clearPrivateSpaceToken(), onVault423)) return
        failed += 1
        lastError = normalizeErrorMessage(error, '删除失败')
      }
    }
    if (failed === 0) {
      showToast(`已将 ${succeeded} 项移入回收站`)
    } else if (succeeded > 0) {
      showToast(`已删除 ${succeeded} 项，${failed} 项失败：${lastError}`)
    } else {
      showToast(`批量删除失败：${lastError}`)
    }
    exitSelectMode()
    await refreshPrivate()
  } finally {
    batchBusy.value = false
  }
}
function selectPrivacy(action: MobileActionItem) {
  if (action.key === 'HIDDEN' || action.key === 'NORMAL') void executePrivateTransfer(action.key)
}
async function refreshOperationVersion() {
  await refreshPrivate()
  if (operationNode.value) {
    const node = spaceNodes.value.find(n => n.id === operationNode.value?.id)
    if (node) operationNode.value = node
    else versionsOpen.value = false
  }
}

const privateOnlySpaces = computed(() => privateSpaces.value.filter(s => s.privateEnabled))

function wipeAllPrivateMemory(pauseUploads = true) {
  privateLoadSeq++
  privateDirAbort?.abort()
  privateDirAbort = null
  switchingPrivateDir.value = false
  clearPress()
  privateThumbCache.clear()
  privateDirCache.clear()
  if (pauseUploads) {
    const protectedIds = new Set([...privateSpaces.value.filter(s => s.privateEnabled).map(s => s.id), ...(activeSpace.value ? [activeSpace.value.id] : [])])
    for (const task of uploadState.items) if (protectedIds.has(task.spaceId) && ['queued', 'uploading'].includes(task.status)) pauseUploadTask(task.id)
  }
  createSpaceOpen.value = createFolderOpen.value = uploadMenuOpen.value = false
  uploadingHint.value = ''
  newSpaceName.value = ''
  unlocked.value = false
  checkingSession.value = false
  sessionError.value = ''
  menuOpen.value = renameOpen.value = pickerOpen.value = privacyOpen.value = versionsOpen.value = detailOpen.value = false
  exitSelectMode()
  pickerTargetScope.value = 'single'
  operationNode.value = null
  pendingTarget.value = null
  targetSpaces.value = []
  detailPath.value = []
  privateSpaces.value = []
  hiddenItems.value = []
  activeSpace.value = null
  currentFolderId.value = '0'
  folderTrail.value = []
  spaceNodes.value = []
  previewNode.value = null
  password.value = ''
}

function onVault423() {
  expiryOpen.value = true
  wipeAllPrivateMemory()
  showToast('私密空间会话已过期或已锁定，请重新验证')
}

async function loadOverview() {
  if (!hasVaultToken()) {
    wipeAllPrivateMemory()
    return
  }
  const seq = ++privateLoadSeq
  loadingOverview.value = true
  if (!unlocked.value) checkingSession.value = true
  sessionError.value = ''
  try {
    const res = await mobileDriveApi.privateOverview()
    if (seq !== privateLoadSeq || !hasVaultToken()) return
    privateSpaces.value = res.spaces
    for (const space of res.spaces) if (space.privateEnabled) trackPrivateSpace(space.id)
    hiddenItems.value = res.items
    unlocked.value = true
    expiryOpen.value = false
    preloadPrivateThumbnails(res.items, seq)
  } catch (err) {
    if (seq !== privateLoadSeq || !vaultViewAlive) return
    if (handleVaultLockedError(err, () => clearPrivateSpaceToken(), onVault423)) return
    if (!unlocked.value && hasVaultToken()) sessionError.value = normalizeErrorMessage(err, '加载私密空间失败')
    else showToast(normalizeErrorMessage(err, '加载私密空间失败'))
  } finally {
    if (seq === privateLoadSeq) { loadingOverview.value = false; checkingSession.value = false }
  }
}

async function loadPrivateSpaceNodes(space: PrivateSpaceItem, folderId = '0', append = false, silent = false) {
  const seq = append ? privateLoadSeq : ++privateLoadSeq
  if (!hasVaultToken()) return
  activeSpace.value = space
  currentFolderId.value = folderId
  const cacheKey = privateDirCacheKey(space.id, folderId)
  let signal: AbortSignal | undefined
  if (!append) {
    privateDirAbort?.abort()
    privateDirAbort = new AbortController()
    signal = privateDirAbort.signal
    const cached = !silent ? privateDirCache.get(cacheKey) : undefined
    if (cached) {
      spaceNodes.value = cached.items
      privateHasMore.value = cached.hasMore
      privatePage.value = cached.page
      loadingNodes.value = false
      switchingPrivateDir.value = false
      void scrollPrivateBreadcrumbsToEnd()
    } else if (!silent) {
      if (spaceNodes.value.length > 0) {
        switchingPrivateDir.value = true
        loadingNodes.value = false
      } else {
        loadingNodes.value = true
      }
    }
  } else {
    signal = privateDirAbort?.signal
    loadingMoreNodes.value = true
  }
  const nextPage = append ? privatePage.value + 1 : 1
  try {
    const res = await mobileDriveApi.nodes(space.id, {
      parentId: folderId,
      page: nextPage,
      pageSize: PRIVATE_PAGE_SIZE,
      sort: privateSortConfig.value.field,
      order: privateSortConfig.value.order,
      hidden: true,
    }, signal)
    if (signal?.aborted || seq !== privateLoadSeq || !hasVaultToken()) return
    privatePage.value = nextPage
    spaceNodes.value = append ? [...spaceNodes.value, ...res.items] : res.items
    privateHasMore.value = spaceNodes.value.length < res.total && res.items.length >= PRIVATE_PAGE_SIZE
    privateDirCache.set(cacheKey, {
      items: spaceNodes.value,
      hasMore: privateHasMore.value,
      page: privatePage.value,
    })
    if (!append) void scrollPrivateBreadcrumbsToEnd()
    preloadPrivateThumbnails(res.items, seq)
  } catch (err) {
    if (signal?.aborted || seq !== privateLoadSeq || isAbortError(err)) return
    if (handleVaultLockedError(err, () => clearPrivateSpaceToken(), onVault423)) return
    if (append) loadMoreNodesError.value = true
    if (!silent) showToast(normalizeErrorMessage(err, '加载私密目录失败'))
  } finally {
    if (!signal?.aborted && seq === privateLoadSeq) {
      loadingNodes.value = false
      switchingPrivateDir.value = false
      loadingMoreNodes.value = false
    }
  }
}

async function onLoadMorePrivateNodes() {
  if (!activeSpace.value || !privateHasMore.value || loadingNodes.value) {
    loadingMoreNodes.value = false
    return
  }
  loadMoreNodesError.value = false
  await loadPrivateSpaceNodes(activeSpace.value, currentFolderId.value, true)
}

onMounted(() => {
  privateViewMode.value = loadFileViewMode()
  privateSortConfig.value = loadSortConfig()
  unsubVault = onPrivateSessionChange(event => {
    if (event.scope || !['lock','expired'].includes(event.reason)) return
    if (unlocked.value) expiryOpen.value = true
    wipeAllPrivateMemory()
  })
  stopAppState = onAppStateChange(active => { if (active && unlocked.value && !hasVaultToken()) onVault423() })
  // 安全红线：仅当本地已有有效 vaultToken 时才加载，绝不提前请求任何私密节点
  if (hasVaultToken()) {
    void loadOverview()
  }
  unsubUpload = onUploadCompleted(evt => {
    if (unlocked.value && activeSpace.value?.id === evt.spaceId && currentFolderId.value === evt.parentId) {
      void loadPrivateSpaceNodes(activeSpace.value, currentFolderId.value)
    }
  })
  if (mobileCapabilities.biometricLock) {
    void checkBiometricAvailability().then(info => {
      if (!vaultViewAlive) return
      biometricInfo.value = info
      biometricVaultEnabled.value = loadSecurityLockPrefs().biometricVaultEnabled
      // 首次密码验证完成面容授权后，后续进入私密空间自动触发面容识别
      if (
        !autoBiometricTriggered &&
        !unlocked.value &&
        !hasVaultToken() &&
        info.available &&
        biometricVaultEnabled.value &&
        supportsVaultBiometric() &&
        isVaultBiometricEnrolled() &&
        preferredUnlockMethod.value === 'biometric'
      ) {
        autoBiometricTriggered = true
        void handleBiometricVaultCheck()
      }
    })
  }
})

onBeforeUnmount(() => {
  vaultViewAlive = false
  unsubUpload?.()
  unsubUpload = null
  unsubVault?.()
  stopAppState?.()
  // 仅清理当前页面内存，不因切到任务列表等普通导航而暂停进行中的私密上传；
  // 私密会话真正锁定或过期时由 onPrivateSessionChange / lockNow / onVault423 立即中止上传。
  wipeAllPrivateMemory(false)
})

async function handleUnlock() {
  if (unlocking.value) return
  if (!password.value) {
    unlockError.value = '请输入登录密码'
    return
  }
  unlocking.value = true
  unlockError.value = ''
  try {
    const idleMinutes = loadSecurityLockPrefs().vaultIdleMinutes
    const res = await unlockVaultWithPassword(password.value, idleMinutes)
    if (!vaultViewAlive) { void mobileDriveApi.lockCurrentPrivateSession(res.privateToken).catch(() => {}); return }
    biometricVaultEnabled.value = loadSecurityLockPrefs().biometricVaultEnabled
    switchUnlockMethod(isVaultBiometricEnrolled() ? 'biometric' : 'password')
    setVaultToken(res.privateToken, { expiresAt: res.expiresAt, idleMinutes: res.idleMinutes })
    password.value = ''
    await loadOverview()
  } catch (err) {
    if (vaultViewAlive) unlockError.value = normalizeErrorMessage(err, '密码验证失败')
  } finally {
    unlocking.value = false
  }
}

async function lockNow() {
  try {
    await mobileDriveApi.lockVault()
  } catch {
    // always clear locally even if network fails
  }
  clearPrivateSpaceToken()
  wipeAllPrivateMemory()
  showToast('已立即锁定私密空间')
}

async function toggleSpacePrivate(item: PrivateSpaceItem, enabled: boolean) {
  try {
    await mobileDriveApi.setSpacePrivate(item.id, enabled)
    showToast(enabled ? `已将「${item.name}」设为私密空间` : `已将「${item.name}」移出私密空间`)
    await Promise.all([loadOverview(), fetchSpaces(true)])
  } catch (err) {
    if (handleVaultLockedError(err, () => clearPrivateSpaceToken(), onVault423)) return
    showToast(normalizeErrorMessage(err, '更新空间私密状态失败'))
  }
}

async function createPrivateSpace() {
  const name = newSpaceName.value.trim()
  if (!name) {
    showToast('请输入私密空间名称')
    return
  }
  creatingSpace.value = true
  try {
    await mobileDriveApi.createSpace({ name, kind: 'PRIVATE', color: '#4f46e5' })
    showToast('私密空间已创建')
    newSpaceName.value = ''
    createSpaceOpen.value = false
    await loadOverview()
  } catch (err) {
    if (handleVaultLockedError(err, () => clearPrivateSpaceToken(), onVault423)) return
    showToast(normalizeErrorMessage(err, '创建私密空间失败'))
  } finally {
    creatingSpace.value = false
  }
}

function openSpace(space: PrivateSpaceItem) {
  exitSelectMode()
  folderTrail.value = []
  void loadPrivateSpaceNodes(space, '0')
}

function exitSpaceBrowser() {
  privateLoadSeq++
  exitSelectMode()
  activeSpace.value = null
  folderTrail.value = []
  spaceNodes.value = []
}

function openPrivateNode(node: DriveNode) {
  if (!hasVaultToken() || !unlocked.value) return
  if (node.nodeType === 'FOLDER' && activeSpace.value) {
    exitSelectMode()
    folderTrail.value = [...folderTrail.value, { id: node.id, name: node.name }]
    void loadPrivateSpaceNodes(activeSpace.value, node.id)
  } else {
    previewNode.value = node
  }
}

function jumpTrail(index: number) {
  if (!activeSpace.value) return
  exitSelectMode()
  if (index < 0) {
    folderTrail.value = []
    void loadPrivateSpaceNodes(activeSpace.value, '0')
  } else {
    const target = folderTrail.value[index]
    if (!target) return
    folderTrail.value = folderTrail.value.slice(0, index + 1)
    void loadPrivateSpaceNodes(activeSpace.value, target.id)
  }
}

function goPrivateParent() {
  if (!activeSpace.value || currentFolderId.value === '0') return
  jumpTrail(folderTrail.value.length - 2)
}

async function createPrivateFolder(name: string) {
  if (!activeSpace.value) return
  creatingFolder.value = true
  try {
    await mobileDriveApi.createFolder(activeSpace.value.id, currentFolderId.value, name)
    showToast('文件夹已创建')
    createFolderOpen.value = false
    await loadPrivateSpaceNodes(activeSpace.value, currentFolderId.value)
  } catch (err) {
    if (handleVaultLockedError(err, () => clearPrivateSpaceToken(), onVault423)) return
    showToast(normalizeErrorMessage(err, '创建文件夹失败'))
  } finally {
    creatingFolder.value = false
  }
}

function handleUploadTrigger() {
  if (!activeSpace.value || !hasVaultToken()) return
  if (supportsNativeLivePhoto()) {
    uploadMenuOpen.value = true
  } else {
    uploadInputRef.value?.click()
  }
}

function selectPrivateUploadAction(action: MobileActionItem) {
  uploadMenuOpen.value = false
  if (action.key === 'album') {
    void triggerPrivateNativeMediaUpload()
  } else if (action.key === 'file') {
    uploadInputRef.value?.click()
  }
}

async function triggerPrivateNativeMediaUpload() {
  const space = activeSpace.value
  const parentId = currentFolderId.value
  if (!space || !hasVaultToken() || liveUploading.value) return
  if (!networkStatus.online) {
    showToast('当前无网络连接，请联网后上传')
    return
  }
  liveUploading.value = true
  let lastLiveRefreshAt = 0
  let pendingLiveRefreshTimer: ReturnType<typeof setTimeout> | null = null
  const scheduleLiveRefresh = () => {
    const trigger = () => {
      pendingLiveRefreshTimer = null
      lastLiveRefreshAt = Date.now()
      if (vaultViewAlive && hasVaultToken() && activeSpace.value?.id === space.id && currentFolderId.value === parentId) {
        void loadPrivateSpaceNodes(space, parentId, false, true)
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
    const result = await uploadNativeMedia(
      space.id,
      parentId,
      (message) => { uploadingHint.value = message },
      async (bytes) => {
        if (!shouldConfirmUploadOnNetwork(networkPrefs, networkStatus)) return true
        try {
          await showConfirmDialog({
            title: '移动网络上传提醒',
            message: `当前为移动网络，仍要上传所选照片和视频（${formatBytes(bytes)}）吗？`,
          })
          return true
        } catch {
          return false
        }
      },
      () => {
        scheduleLiveRefresh()
      },
    )
    if (pendingLiveRefreshTimer) { clearTimeout(pendingLiveRefreshTimer); pendingLiveRefreshTimer = null }
    if (!vaultViewAlive || !hasVaultToken()) return
    if (result.uploaded > 0 && activeSpace.value?.id === space.id && currentFolderId.value === parentId) {
      await loadPrivateSpaceNodes(space, parentId, false, true)
    }
    if (!result.cancelled) {
      showToast(`已上传 ${result.uploaded} 项${result.errors.length ? `，${result.errors.length} 项失败：${result.errors[0]}` : ''}`)
    }
  } catch (err) {
    if (handleVaultLockedError(err, () => clearPrivateSpaceToken(), onVault423)) return
    if ((err as { code?: string })?.code !== 'CANCELLED') {
      showToast(normalizeErrorMessage(err, '实况照片上传失败'))
    }
  } finally {
    if (pendingLiveRefreshTimer) { clearTimeout(pendingLiveRefreshTimer); pendingLiveRefreshTimer = null }
    liveUploading.value = false
    uploadingHint.value = ''
  }
}

async function handlePrivateUpload(event: Event) {
  const input = event.target as HTMLInputElement
  const files = input.files ? Array.from(input.files) : []
  input.value = ''
  if (!activeSpace.value || files.length === 0) return
  const enqueued = await enqueueFilesWithGuard(activeSpace.value.id, currentFolderId.value, files)
  if (enqueued) showToast(`已加入上传队列（${files.length} 个文件）`)
}

async function unhideItem(item: PrivateNodeItem) {
  try {
    await mobileDriveApi.setHidden(item.spaceId, item.id, false)
    showToast(`已取消隐藏「${item.name}」`)
    await loadOverview()
  } catch (err) {
    if (handleVaultLockedError(err, () => clearPrivateSpaceToken(), onVault423)) return
    showToast(normalizeErrorMessage(err, '取消隐藏失败'))
  }
}

function previewHiddenItem(item: PrivateNodeItem) {
  if (item.nodeType !== 'FILE') {
    showToast('请取消隐藏后在空间中浏览该文件夹')
    return
  }
  previewNode.value = {
    id: item.id,
    spaceId: item.spaceId,
    parentId: item.parentId,
    name: item.name,
    nodeType: item.nodeType,
    currentVersionId: item.currentVersionId,
    revision: item.revision,
    size: item.size,
    mimeType: item.mimeType,
    updatedAt: item.updatedAt,
    hidden: true,
    hasChildren: false,
  }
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
</script>

<template>
  <PrivateExpiryOverlay :open="expiryOpen" @unlocked="loadOverview" @leave="expiryOpen = false; router.replace('/me')" />
  <MobileShell title="私密空间与隐藏项" fallback-path="/me">
    <template #right>
      <button
        v-if="unlocked"
        type="button"
        class="inline-flex h-7 items-center gap-1 rounded-full bg-destructive/10 px-2.5 text-[11px] font-medium leading-none text-destructive active:bg-destructive/20"
        @click="lockNow"
      >
        <Lock :size="12" />
        <span>立即锁定</span>
      </button>
    </template>

    <!-- 未解锁：独立验证锁屏 -->
    <div v-if="checkingSession || sessionError" class="flex-1 flex flex-col items-center justify-center gap-3 px-5 py-10">
      <Loader2 v-if="checkingSession" class="animate-spin text-muted-foreground" :size="26" aria-label="验证会话" />
      <template v-else>
        <p class="text-sm text-muted-foreground text-center">{{ sessionError }}</p>
        <IosButton size="small" type="primary" @click="loadOverview">重试</IosButton>
        <IosButton size="small" plain @click="clearPrivateSpaceToken(); wipeAllPrivateMemory()">重新验证</IosButton>
      </template>
    </div>
    <div v-else-if="!unlocked" class="m-vault-lock flex-1 flex items-center justify-center px-5 py-10">
      <form
        class="m-vault-form w-full max-w-sm space-y-4"
        @submit.prevent="activeUnlockMode === 'biometric' ? handleBiometricVaultCheck() : handleUnlock()"
      >
        <div class="m-vault-intro flex flex-col items-center text-center gap-2">
          <CloudIllustration kind="vault" class="size-20" />
          <p class="m-eyebrow">ONLY YOU CAN OPEN</p><h2 class="font-semibold text-foreground">只属于你的安心空间</h2><p>独立身份验证，为珍贵内容多一层保护。</p>
        </div>

        <div class="m-vault-controls space-y-4">
        <div v-if="activeUnlockMode === 'password'">
          <input
            v-model="password"
            type="password"
            autocomplete="current-password"
            placeholder="请输入账号登录密码"
            class="w-full rounded-xl border border-input bg-background px-3.5 py-2.5 text-sm text-foreground focus:outline-none"
          />
        </div>
        <p v-if="unlockError" class="text-xs text-destructive text-center">{{ unlockError }}</p>

        <div class="space-y-2.5 pt-0.5">
          <IosButton
            v-if="activeUnlockMode === 'biometric'"
            block
            round
            type="primary"
            :loading="unlocking"
            @click="handleBiometricVaultCheck"
          >
            <span class="inline-flex items-center gap-1.5">
              <Fingerprint :size="16" />
              <span>使用{{ biometricInfo.label }}解锁</span>
            </span>
          </IosButton>
          <IosButton
            v-else
            block
            round
            type="primary"
            native-type="submit"
            :loading="unlocking"
          >
            验证并进入
          </IosButton>

          <div v-if="canUseBiometric" class="flex justify-center">
            <button
              type="button"
              class="px-2 py-1 text-xs text-muted-foreground active:text-foreground"
              :disabled="unlocking"
              @click="switchUnlockMethod(activeUnlockMode === 'biometric' ? 'password' : 'biometric')"
            >
              {{ activeUnlockMode === 'biometric' ? '改用账号密码验证' : `改用${biometricInfo.label}验证` }}
            </button>
          </div>
        </div>
        </div>
        <p class="m-vault-notice">私密内容不会混入普通搜索与普通浏览</p>
      </form>
    </div>

    <!-- 已解锁：浏览特定私密空间 -->
    <div v-else-if="activeSpace" class="flex-1 min-h-0 flex flex-col">
      <div v-if="selecting" class="border-b border-border bg-card/80 px-3.5 py-2 flex items-center justify-between gap-2">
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

      <div v-else class="border-b border-border bg-card/80">
        <!-- 第 1 行：独立紧凑面包屑路径条（整行横向滚动，避免被按钮挤压） -->
        <nav
          ref="privateBreadcrumbRef"
          aria-label="私密目录路径"
          class="flex h-[34px] items-center gap-1 overflow-x-auto whitespace-nowrap px-3.5 text-xs text-muted-foreground no-scrollbar"
        >
          <button type="button" class="text-primary font-medium shrink-0 rounded-md px-1 py-0.5 active:bg-accent" @click="exitSpaceBrowser">
            全部私密空间
          </button>
          <ChevronRight :size="12" class="shrink-0 opacity-60" />
          <button
            type="button"
            class="shrink-0 rounded-md px-1 py-0.5 active:bg-accent"
            :class="folderTrail.length === 0 ? 'font-semibold text-foreground' : ''"
            @click="jumpTrail(-1)"
          >
            {{ activeSpace.name }}
          </button>
          <template v-for="(crumb, idx) in folderTrail" :key="crumb.id">
            <ChevronRight :size="12" class="shrink-0 opacity-60" />
            <button
              type="button"
              class="shrink-0 max-w-[140px] truncate rounded-md px-1 py-0.5 active:bg-accent"
              :class="idx === folderTrail.length - 1 ? 'font-semibold text-foreground' : ''"
              @click="jumpTrail(idx)"
            >
              {{ crumb.name }}
            </button>
          </template>
        </nav>

        <!-- 第 2 行：紧凑操作工具栏（与文件管理交互对齐） -->
        <div class="flex h-[38px] items-center justify-between gap-2 px-3.5 pb-1">
          <button
            type="button"
            class="file-filter-button relative inline-flex items-center gap-1.5 rounded-xl px-2 py-1 text-[13px] text-muted-foreground active:bg-accent"
            aria-label="排序方式"
            @click="sortSheetOpen = true"
          >
            <ArrowUpDown :size="15" />
            <span>{{ formatSortLabel(privateSortConfig) }}</span>
          </button>

          <div class="m-record-actions -mr-2">
            <button
              v-if="spaceNodes.length > 0"
              type="button"
              class="tap-press m-icon-action m-icon-action-plain text-muted-foreground"
              aria-label="多选"
              @click="enterSelectMode()"
            >
              <ListChecks :size="19" />
            </button>
            <button
              type="button"
              class="tap-press m-icon-action m-icon-action-plain text-muted-foreground"
              :aria-label="privateViewMode === 'list' ? '切换网格视图' : '切换列表视图'"
              @click="togglePrivateViewMode"
            >
              <LayoutGrid v-if="privateViewMode === 'list'" :size="20" />
              <List v-else :size="20" />
            </button>
            <button
              type="button"
              class="tap-press m-icon-action m-icon-action-plain text-muted-foreground"
              aria-label="新建文件夹"
              @click="createFolderOpen = true"
            >
              <FolderPlus :size="20" />
            </button>
            <button
              type="button"
              class="tap-press m-icon-action m-icon-action-plain text-primary"
              aria-label="上传文件"
              :disabled="liveUploading"
              @click="handleUploadTrigger"
            >
              <Loader2 v-if="liveUploading" :size="18" class="animate-spin" />
              <Upload v-else :size="20" />
            </button>
          </div>
        </div>
      </div>

      <div v-if="switchingPrivateDir" class="m-dir-progress shrink-0" aria-hidden="true" />

      <div
        v-if="uploadingHint"
        role="status"
        class="flex items-center gap-2 border-b border-border bg-primary/5 px-3.5 py-2 text-xs text-primary"
      >
        <Loader2 :size="13" class="animate-spin shrink-0" />
        <span class="truncate">{{ uploadingHint }}</span>
      </div>

      <input ref="uploadInputRef" type="file" multiple class="hidden" @change="handlePrivateUpload" />

      <div class="flex-1 m-page pt-2" :class="selecting ? 'pb-24' : spaceNodes.length > 0 ? 'pb-16' : 'pb-4'">
        <DirectoryLoading v-if="loadingNodes && spaceNodes.length === 0" />
        <EmptyState v-else-if="!loadingNodes && spaceNodes.length === 0 && currentFolderId === '0'" class="!py-6" title="当前私密目录为空" />
        <InfiniteList
          v-else
          v-model:loading="loadingMoreNodes"
          v-model:error="loadMoreNodesError"
          :finished="!privateHasMore"
          :finished-text="spaceNodes.length >= PRIVATE_PAGE_SIZE ? `已全部加载（共 ${spaceNodes.length} 项）` : ''"
          @load="onLoadMorePrivateNodes"
        >
        <Transition name="m-fade" mode="out-in">
          <!-- 列表模式（与文件管理列表视图完全对齐） -->
          <div v-if="privateViewMode === 'list'" key="private-list" class="space-y-3" :class="{ 'm-dir-switching': switchingPrivateDir }">
            <div class="ios-file-list m-record-group divide-y divide-border mt-1">
              <div
                v-if="currentFolderId !== '0' && !selecting"
                role="button"
                tabindex="0"
                class="file-node-row m-record-row w-full flex items-center gap-3 text-left select-none active:bg-accent/50"
                aria-label="返回上一级"
                @click="goPrivateParent"
                @keydown.enter.self.prevent="goPrivateParent"
                @keydown.space.self.prevent="goPrivateParent"
              >
                <ParentFolderIcon variant="list" />
                <div class="flex-1 min-w-0">
                  <p class="text-sm font-medium truncate text-foreground">返回上一级</p>
                  <p class="text-xs text-muted-foreground mt-0.5 truncate">回到上一层目录</p>
                </div>
              </div>
              <div
                v-for="node in spaceNodes"
                :key="node.id"
                role="button" tabindex="0"
                class="file-node-row m-record-row w-full flex items-center gap-3 text-left select-none active:bg-accent/50"
                @click="clickPrivateNode(node)" @pointerdown="startPress($event, node)" @pointermove="movePress" @pointerup="clearPress" @pointercancel="clearPress" @pointerleave="clearPress"
                @contextmenu.prevent="contextMenu(node)" @keydown.enter.self.prevent="clickPrivateNode(node)" @keydown.shift.f10.self.prevent="openPrivateMenu(node)"
              >
                <IosCheckbox
                  v-if="selecting"
                  :model-value="selectedNodeIds.has(node.id)"
                  @click.stop
                  @update:model-value="toggleNodeSelection(node.id)"
                />
                <NodeThumb :node="node" variant="list" ephemeral />
                <div class="flex-1 min-w-0">
                  <p class="text-sm font-medium truncate text-foreground">{{ node.name }}</p>
                  <p class="text-xs text-muted-foreground mt-0.5 truncate">
                    {{ node.nodeType === 'FOLDER' ? '文件夹' : formatBytes(node.size) }} · {{ formatRelativeTime(node.updatedAt) }}
                  </p>
                </div>
                <button v-if="!selecting" type="button" class="m-icon-action m-icon-action-plain text-muted-foreground" aria-label="更多操作" @click.stop="openPrivateMenu(node)" @pointerdown.stop>
                  <MoreVertical :size="20" />
                </button>
              </div>
            </div>
            <EmptyState v-if="!loadingNodes && spaceNodes.length === 0" class="!py-6" title="当前私密目录为空" />
          </div>

          <!-- 三列网格缩略图模式（与文件管理网格视图完全对齐） -->
          <div v-else key="private-grid" class="space-y-3" :class="{ 'm-dir-switching': switchingPrivateDir }">
            <div class="m-file-grid grid grid-cols-3 pt-1">
              <div
                v-if="currentFolderId !== '0' && !selecting"
                role="button"
                tabindex="0"
                class="file-grid-card file-folder-card flex flex-col select-none"
                aria-label="返回上一级"
                @click="goPrivateParent"
                @keydown.enter.self.prevent="goPrivateParent"
                @keydown.space.self.prevent="goPrivateParent"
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
                v-for="node in spaceNodes"
                :key="node.id"
                role="button" tabindex="0"
                class="file-grid-card flex flex-col select-none"
                :class="node.nodeType === 'FOLDER' ? 'file-folder-card border-transparent bg-transparent' : 'border-border/60 bg-card'"
                @click="clickPrivateNode(node)" @pointerdown="startPress($event, node)" @pointermove="movePress" @pointerup="clearPress" @pointercancel="clearPress" @pointerleave="clearPress"
                @contextmenu.prevent="contextMenu(node)" @keydown.enter.self.prevent="clickPrivateNode(node)" @keydown.shift.f10.self.prevent="openPrivateMenu(node)"
              >
                <div class="relative">
                  <NodeThumb :node="node" variant="grid" :aspect-ratio="node.nodeType === 'FOLDER' ? '4:3' : '1:1'" ephemeral />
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
            <EmptyState v-if="!loadingNodes && spaceNodes.length === 0" class="!py-6" title="当前私密目录为空" />
          </div>
        </Transition>
        </InfiniteList>
      </div>

      <SortSheet
        v-model:open="sortSheetOpen"
        :model-value="privateSortConfig"
        @update:model-value="onPrivateSortChange"
      />

      <RenameDialogSheet
        v-model:open="createFolderOpen"
        mode="create-folder"
        :submitting="creatingFolder"
        @submit="createPrivateFolder"
      />

      <!-- 底部批量操作栏 -->
      <Transition name="m-slide-up">
        <div
          v-if="selecting"
          class="fixed inset-x-0 bottom-0 z-30 border-t border-border bg-card/95 backdrop-blur safe-bottom px-2 py-2"
        >
          <div class="grid grid-cols-3 gap-1">
            <button
              type="button"
              class="flex flex-col items-center gap-1 rounded-xl py-1.5 text-foreground active:bg-accent disabled:opacity-40"
              :disabled="selectedNodeIds.size === 0 || batchBusy || operationBusy"
              @click="openBatchPicker('MOVE')"
            >
              <FolderInput :size="18" />
              <span class="text-xs">移动</span>
            </button>

            <button
              type="button"
              class="flex flex-col items-center gap-1 rounded-xl py-1.5 text-foreground active:bg-accent disabled:opacity-40"
              :disabled="selectedNodeIds.size === 0 || batchBusy || operationBusy"
              @click="openBatchPicker('COPY')"
            >
              <Copy :size="18" />
              <span class="text-xs">复制</span>
            </button>

            <button
              type="button"
              class="flex flex-col items-center gap-1 rounded-xl py-1.5 text-destructive active:bg-destructive/10 disabled:opacity-40"
              :disabled="selectedNodeIds.size === 0 || batchBusy || operationBusy"
              @click="executeBatchDelete"
            >
              <Trash2 :size="18" />
              <span class="text-xs">删除</span>
            </button>
          </div>
        </div>
      </Transition>
    </div>

    <!-- 已解锁：私密空间与隐藏项总览 -->
    <div v-else class="flex-1 min-h-0 flex flex-col">
      <div class="border-b border-border bg-background px-3.5 py-2">
        <div class="grid grid-cols-2 gap-1 rounded-xl bg-muted p-1">
          <button
            type="button"
            class="mobile-option-control rounded-lg text-xs font-medium"
            :class="activeTab === 'spaces' ? 'bg-background text-foreground shadow-xs' : 'text-muted-foreground'"
            @click="activeTab = 'spaces'"
          >
            私密空间 ({{ privateOnlySpaces.length }})
          </button>
          <button
            type="button"
            class="mobile-option-control rounded-lg text-xs font-medium"
            :class="activeTab === 'hidden' ? 'bg-background text-foreground shadow-xs' : 'text-muted-foreground'"
            @click="activeTab = 'hidden'"
          >
            隐藏项 ({{ hiddenItems.length }})
          </button>
        </div>
      </div>

      <div class="flex-1 overflow-y-auto px-3.5 py-3 pb-16 space-y-4">
        <DirectoryLoading v-if="loadingOverview" />

        <template v-else-if="activeTab === 'spaces'">
          <!-- 新建私密空间 -->
          <div class="flex items-center justify-between">
            <span class="text-xs font-medium text-muted-foreground">我的私密空间</span>
            <button
              type="button"
              class="inline-flex h-7 items-center gap-1 rounded-full bg-primary/10 px-2.5 text-[11px] font-medium leading-none text-primary active:bg-primary/20"
              @click="newSpaceName = ''; createSpaceOpen = true"
            >
              <Plus :size="12" />
              <span>新建私密空间</span>
            </button>
          </div>

          <EmptyState
            v-if="privateOnlySpaces.length === 0"
            title="还没有私密空间"
            description="可新建私密空间，或将下方普通个人空间切换为私密"
          />
          <div v-else class="space-y-2">
            <button
              v-for="sp in privateOnlySpaces"
              :key="sp.id"
              type="button"
              class="m-record flex items-center justify-between gap-3 active:bg-accent/50"
              @click="openSpace(sp)"
            >
              <div class="flex items-center gap-3 min-w-0">
                <span
                  class="flex h-10 w-10 items-center justify-center rounded-xl text-white shrink-0"
                  :style="{ backgroundColor: sp.color || '#4f46e5' }"
                >
                  <Lock :size="18" />
                </span>
                <div class="min-w-0">
                  <p class="m-record-title truncate text-foreground">{{ sp.name }}</p>
                  <p class="text-xs text-muted-foreground">点击进入浏览与上传</p>
                </div>
              </div>
              <ChevronRight :size="16" class="text-muted-foreground shrink-0" />
            </button>
          </div>

          <!-- 个人空间私密属性开关 -->
          <div v-if="privateSpaces.length > 0" class="space-y-2 pt-2">
            <p class="text-xs font-medium text-muted-foreground">空间私密保护设置</p>
            <div class="m-record-group divide-y divide-border">
              <div
                v-for="sp in privateSpaces"
                :key="`toggle-${sp.id}`"
                class="m-record-row flex items-center justify-between gap-3"
              >
                <span class="text-sm text-foreground truncate">{{ sp.name }}</span>
                <IosSwitch
                  :model-value="sp.privateEnabled"
                  size="20"
                  @update:model-value="val => toggleSpacePrivate(sp, val)"
                />
              </div>
            </div>
          </div>
        </template>

        <template v-else>
          <EmptyState
            v-if="hiddenItems.length === 0"
            title="暂无隐藏文件或文件夹"
            description="在普通目录更多菜单中可将文件设为隐藏"
          />
          <div v-else class="m-record-group divide-y divide-border">
            <div
              v-for="item in hiddenItems"
              :key="item.id"
              class="m-record-row tap-press flex items-center gap-3"
              @click="previewHiddenItem(item)"
            >
              <NodeThumb :node="item" variant="list" ephemeral />
              <div class="flex-1 min-w-0">
                <p class="m-record-title truncate text-foreground">{{ item.name }}</p>
                <p class="text-xs text-muted-foreground truncate">
                  {{ item.spaceName }} · {{ item.nodeType === 'FOLDER' ? '文件夹' : formatBytes(item.size) }}
                </p>
              </div>
              <button
                type="button"
                class="m-text-action text-foreground"
                @click.stop="unhideItem(item)"
              >
                <Eye :size="12" />
                <span>取消隐藏</span>
              </button>
            </div>
          </div>
        </template>
      </div>
    </div>

    <template v-if="unlocked">
      <BottomSheet v-model:open="createSpaceOpen" title="新建私密空间">
        <form class="space-y-4 pb-2" @submit.prevent="createPrivateSpace">
          <div class="space-y-1.5">
            <label for="new-private-space-name" class="text-xs font-medium text-muted-foreground">空间名称</label>
            <input
              id="new-private-space-name"
              v-model="newSpaceName"
              type="text"
              maxlength="40"
              placeholder="输入新私密空间名称"
              class="w-full rounded-xl border border-input bg-background px-3.5 py-2.5 text-sm text-foreground focus:outline-none"
            />
          </div>
          <div class="flex gap-2.5 pt-1">
            <IosButton block round plain type="default" @click="createSpaceOpen = false">取消</IosButton>
            <IosButton block round type="primary" native-type="submit" :loading="creatingSpace" :disabled="!newSpaceName.trim()">
              创建
            </IosButton>
          </div>
        </form>
      </BottomSheet>
      <ActionSheet v-model:open="uploadMenuOpen" title="上传到私密空间" :actions="privateUploadActions" @select="selectPrivateUploadAction" />
      <ActionSheet v-model:open="menuOpen" :title="operationNode?.name" :actions="actions" @select="selectPrivateAction" />
      <RenameDialogSheet v-model:open="renameOpen" mode="rename" :initial-name="operationNode?.name" :is-folder="operationNode?.nodeType === 'FOLDER'" :submitting="operationBusy" @submit="renamePrivate" />
      <FolderPickerSheet
        v-model:open="pickerOpen"
        :mode="transferMode"
        :source-space-id="pickerTargetScope === 'batch' ? activeSpace?.id || '0' : operationNode?.spaceId || '0'"
        :source-parent-id="pickerTargetScope === 'batch' ? currentFolderId : operationNode?.parentId || '0'"
        :exclude-node-ids="pickerExcludeIds"
        :title="pickerTargetScope === 'batch' ? `${transferMode === 'MOVE' ? '批量移动' : '批量复制'}（已选 ${selectedNodeIds.size} 项）` : undefined"
        :private-targets="targetSpaces"
        :submitting="operationBusy || batchBusy"
        @confirm="confirmPrivateTransfer"
      />
      <ActionSheet v-model:open="privacyOpen" :title="transferMode === 'MOVE' ? '移出私密空间' : '复制到普通空间'" :description="pendingTarget?.targetLabel" :actions="privacyActions" @select="selectPrivacy" />
      <VersionsSheet v-model:open="versionsOpen" :node="operationNode" :space="operationSpace" private-mode @restored="refreshOperationVersion" />
      <NodeDetailSheet v-model:open="detailOpen" :node="operationNode" :space="operationSpace" :ancestors="detailPath" ephemeral />
    </template>
    <ManagedMediaPreview
      private-mode
      :allow-public-share="false"
      :allow-locate="false"
      :open="Boolean(previewNode)"
      :node="previewNode"
      :siblings="spaceNodes"
      @close="previewNode = null"
      @select="n => (previewNode = n)"
    />
  </MobileShell>
</template>
