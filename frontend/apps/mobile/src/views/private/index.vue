<script setup lang="ts">
import CloudIllustration from '@repo/ui/CloudIllustration.vue'
import { computed, nextTick, onBeforeUnmount, onMounted, ref, watch } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import PrivateExpiryOverlay from '@/components/drive/PrivateExpiryOverlay.vue'
import VaultPasscodeInput from '@/components/drive/VaultPasscodeInput.vue'
import VaultResetSheet from '@/components/drive/VaultResetSheet.vue'
import IosButton from '@/components/ios/IosButton.vue'
import IosSwitch from '@/components/ios/IosSwitch.vue'
import { showConfirmDialog, showToast } from '@/lib/feedback'
import { onPrivateSessionChange, trackPrivateSpace } from '@repo/session/private-session'
import { downloadNode } from '@/lib/download-node'
import { canWriteInRole } from '@repo/drive-core/categories'
import {
  ArrowUpDown,
  ChevronRight,
  Eye,
  Fingerprint,
  LayoutGrid,
  List,
  ListChecks,
  Lock,
  Loader2,
  Plus,
  ScanFace,
} from '@lucide/vue'
import { normalizeErrorMessage } from '@repo/drive-core/errors'
import { formatBytes } from '@repo/drive-core/format'
import {
  clearPrivateSpaceToken,
  hasVaultToken,
  setVaultToken,
} from '@repo/session/request'
import { accountApi } from '@/api/account'
import {
  mobileDriveApi,
  type DirectoryStats,
  type DriveNode,
  type NodeListQuery,
  type Space,
  type PrivateNodeItem,
  type PrivateSpaceItem,
  type VaultPasswordStatus,
} from '@/api/drive'
import {
  buildCategoryPills,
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
import { getMobileThumbWidth, networkPrefs, networkStatus } from '@/lib/network'
import { handleVaultLockedError } from '@/lib/private-vault'
import { privateThumbCache, supportsFileThumbnail, thumbnailCacheKey } from '@/lib/thumb-cache'
import { useNativeMediaUpload } from '@/composables/useNativeMediaUpload'
import { supportsNativeLivePhoto } from '@/native/live-photo'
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
import { ActionSheet, BottomSheet, EmptyState, FloatingActionButton, MobileShell, type MobileActionItem } from '@/components/common'
import DirectoryLoading from '@/components/common/DirectoryLoading.vue'
import CapturePreviewSheet from '@/components/drive/CapturePreviewSheet.vue'
import CreateActionSheet from '@/components/drive/CreateActionSheet.vue'
import FileBrowserContent from '@/components/drive/FileBrowserContent.vue'
import FolderPickerSheet from '@/components/drive/FolderPickerSheet.vue'
import VersionsSheet from '@/components/drive/VersionsSheet.vue'
import NodeDetailSheet from '@/components/drive/NodeDetailSheet.vue'
import NodeThumb from '@/components/drive/NodeThumb.vue'
import RenameDialogSheet from '@/components/drive/RenameDialogSheet.vue'
import SortSheet from '@/components/drive/SortSheet.vue'
import UploadProgressBanner from '@/components/drive/UploadProgressBanner.vue'
import VoiceRecorderSheet from '@/components/drive/VoiceRecorderSheet.vue'
import ManagedMediaPreview from '@/components/preview/ManagedMediaPreview.vue'

type VaultTab = 'spaces' | 'hidden'

const route = useRoute()
const router = useRouter()
const expiryOpen = ref(false)
let stopAppState: (() => void) | undefined
const unlocked = ref(false)
const checkingSession = ref(hasVaultToken())
const sessionError = ref('')
const password = ref('')
const unlocking = ref(false)
const unlockError = ref('')
const passcodeShakeKey = ref(0)
const passcodeInputRef = ref<InstanceType<typeof VaultPasscodeInput> | null>(null)
const setupPasscodeRef = ref<InstanceType<typeof VaultPasscodeInput> | null>(null)
const vaultStatus = ref<VaultPasswordStatus | null>(null)
const loadingVaultStatus = ref(!hasVaultToken())
const forcePasswordFallback = ref(false)
const resetSheetOpen = ref(false)
const setupStep = ref<1 | 2>(1)
const setupPassword = ref('')
const setupConfirm = ref('')
const setupError = ref('')
const setupBusy = ref(false)
const lockoutNowTick = ref(Date.now())
let lockoutTimer: ReturnType<typeof setInterval> | undefined

const biometricInfo = ref<BiometricAvailability>({
  available: false,
  biometryType: 'none',
  label: '面容 ID',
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
  biometricInfo.value.available
  && biometricVaultEnabled.value
  && supportsVaultBiometric()
  && isVaultBiometricEnrolled()
  && !vaultStatus.value?.locked,
)
const activeUnlockMode = computed<'biometric' | 'password'>(() =>
  !forcePasswordFallback.value && canUseBiometric.value && preferredUnlockMethod.value === 'biometric'
    ? 'biometric'
    : 'password',
)

const lockoutRemainingSec = computed(() => {
  if (!vaultStatus.value?.locked || !vaultStatus.value.lockedUntil) return 0
  const untilMs = Date.parse(vaultStatus.value.lockedUntil)
  if (!Number.isFinite(untilMs)) return 0
  return Math.max(0, Math.ceil((untilMs - lockoutNowTick.value) / 1000))
})

const lockoutRemainingText = computed(() => {
  const sec = lockoutRemainingSec.value
  const min = Math.floor(sec / 60)
  const rem = sec % 60
  return min > 0 ? `${min} 分 ${String(rem).padStart(2, '0')} 秒` : `${rem} 秒`
})

function syncLockoutTimer() {
  if (lockoutTimer) {
    clearInterval(lockoutTimer)
    lockoutTimer = undefined
  }
  if (!vaultStatus.value?.locked || !vaultStatus.value.lockedUntil) return
  lockoutNowTick.value = Date.now()
  lockoutTimer = setInterval(() => {
    lockoutNowTick.value = Date.now()
    if (lockoutRemainingSec.value <= 0) {
      if (lockoutTimer) {
        clearInterval(lockoutTimer)
        lockoutTimer = undefined
      }
      void refreshVaultStatus()
    }
  }, 1000)
}

async function refreshVaultStatus() {
  try {
    vaultStatus.value = await mobileDriveApi.vaultPasswordStatus()
    syncLockoutTimer()
  } catch {
    if (!vaultStatus.value) {
      vaultStatus.value = { configured: true, failedAttempts: 0, maxAttempts: 5, locked: false, lockedUntil: null }
    }
  }
}

function focusUnlockPasscode() {
  void nextTick(() => {
    if (!unlocked.value && vaultStatus.value?.configured && !vaultStatus.value.locked && activeUnlockMode.value === 'password') {
      passcodeInputRef.value?.focus()
    }
  })
}

function switchUnlockMethod(method: 'biometric' | 'password') {
  preferredUnlockMethod.value = method
  forcePasswordFallback.value = method === 'password'
  unlockError.value = ''
  try { localStorage.setItem(VAULT_UNLOCK_METHOD_KEY, method) } catch { /* ignore */ }
  if (method === 'password') focusUnlockPasscode()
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
    forcePasswordFallback.value = false
    switchUnlockMethod('biometric')
    setVaultToken(res.privateToken, { expiresAt: res.expiresAt, idleMinutes: res.idleMinutes })
    await loadOverview()
  } catch (err) {
    if (vaultViewAlive) {
      forcePasswordFallback.value = true
      unlockError.value = normalizeErrorMessage(err, `${biometricInfo.value.label}验证未通过，请输入私密密码`)
      focusUnlockPasscode()
    }
  } finally {
    unlocking.value = false
  }
}

async function handleSetupSubmit() {
  if (setupBusy.value) return
  setupError.value = ''
  if (setupStep.value === 1) {
    if (setupPassword.value.length < 4 || setupPassword.value.length > 32) {
      setupError.value = '私密空间密码长度须为 4–32 位'
      passcodeShakeKey.value++
      void nextTick(() => setupPasscodeRef.value?.focus())
      return
    }
    setupStep.value = 2
    setupConfirm.value = ''
    void nextTick(() => setupPasscodeRef.value?.focus())
    return
  }
  if (setupConfirm.value !== setupPassword.value) {
    setupError.value = '两次输入的私密密码不一致，请重新输入'
    setupConfirm.value = ''
    passcodeShakeKey.value++
    void nextTick(() => setupPasscodeRef.value?.focus())
    return
  }
  setupBusy.value = true
  try {
    vaultStatus.value = await mobileDriveApi.setupVaultPassword(setupPassword.value)
    const idleMinutes = loadSecurityLockPrefs().vaultIdleMinutes
    const res = await unlockVaultWithPassword(setupPassword.value, idleMinutes)
    if (!vaultViewAlive) { void mobileDriveApi.lockCurrentPrivateSession(res.privateToken).catch(() => {}); return }
    biometricVaultEnabled.value = loadSecurityLockPrefs().biometricVaultEnabled
    forcePasswordFallback.value = false
    switchUnlockMethod(isVaultBiometricEnrolled() ? 'biometric' : 'password')
    setVaultToken(res.privateToken, { expiresAt: res.expiresAt, idleMinutes: res.idleMinutes })
    setupPassword.value = ''
    setupConfirm.value = ''
    setupStep.value = 1
    showToast('私密空间密码已设置')
    await loadOverview()
  } catch (err) {
    if (vaultViewAlive) {
      setupError.value = normalizeErrorMessage(err, '设置私密空间密码失败')
      passcodeShakeKey.value++
      void nextTick(() => setupPasscodeRef.value?.focus())
    }
  } finally {
    setupBusy.value = false
  }
}

async function handleVaultPasswordResetSuccess(newPassword: string) {
  await refreshVaultStatus()
  unlockError.value = ''
  password.value = ''
  unlocking.value = true
  try {
    const idleMinutes = loadSecurityLockPrefs().vaultIdleMinutes
    const res = await unlockVaultWithPassword(newPassword, idleMinutes)
    if (!vaultViewAlive) { void mobileDriveApi.lockCurrentPrivateSession(res.privateToken).catch(() => {}); return }
    biometricVaultEnabled.value = loadSecurityLockPrefs().biometricVaultEnabled
    forcePasswordFallback.value = false
    switchUnlockMethod(isVaultBiometricEnrolled() ? 'biometric' : 'password')
    setVaultToken(res.privateToken, { expiresAt: res.expiresAt, idleMinutes: res.idleMinutes })
    await loadOverview()
  } catch (err) {
    if (vaultViewAlive) {
      unlockError.value = normalizeErrorMessage(err, '密码已重置，请输入新私密密码进入')
      focusUnlockPasscode()
    }
  } finally {
    unlocking.value = false
  }
}

const activeTab = ref<VaultTab>('spaces')
const loadingOverview = ref(false)
const privateSpaces = ref<PrivateSpaceItem[]>([])
const hiddenItems = ref<PrivateNodeItem[]>([])

// Active private space browsing (aligned with global file view & sort preferences)
const activeSpace = ref<PrivateSpaceItem | null>(null)
const currentFolderId = ref('0')
const folderTrail = ref<{ id: string; name: string }[]>([])
const folderNameCache = new Map<string, string>()
const spaceNodes = ref<DriveNode[]>([])
const privateStats = ref<DirectoryStats | null>(null)
const privateActiveCategory = ref<string>('ALL')
const privateCategoryPills = computed(() => buildCategoryPills(privateStats.value))
const privateRefreshing = ref(false)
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
  return `${spaceId}:${folderId}:${privateActiveCategory.value}:${privateSortConfig.value.field}:${privateSortConfig.value.order}`
}

function selectPrivateCategory(category: string) {
  if (privateActiveCategory.value === category || !activeSpace.value) return
  privateActiveCategory.value = category
  exitSelectMode()
  void loadPrivateSpaceNodes(activeSpace.value, currentFolderId.value)
}

async function onPrivateRefresh() {
  if (!activeSpace.value || !hasVaultToken()) {
    privateRefreshing.value = false
    return
  }
  await loadPrivateSpaceNodes(activeSpace.value, currentFolderId.value, false, true)
  privateRefreshing.value = false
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

// Create private space / folder / upload / preview (aligned with files/index.vue)
const createSpaceOpen = ref(false)
const newSpaceName = ref('')
const creatingSpace = ref(false)
const createSheetOpen = ref(false)
const createFolderOpen = ref(false)
const creatingFolder = ref(false)
const uploadInputRef = ref<HTMLInputElement | null>(null)
const cameraPhotoInputRef = ref<HTMLInputElement | null>(null)
const cameraVideoInputRef = ref<HTMLInputElement | null>(null)
const replaceInputRef = ref<HTMLInputElement | null>(null)
const replacingNode = ref<DriveNode | null>(null)
const capturePreviewOpen = ref(false)
const capturePreviewFile = ref<File | null>(null)
const capturePreviewKind = ref<'photo' | 'video'>('photo')
const voiceRecorderOpen = ref(false)
const { uploadingHint, runNativeMediaUpload } = useNativeMediaUpload()
const previewNode = ref<DriveNode | null>(null)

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
  if (n.nodeType === 'FILE') items.push({ key: 'versions', name: '历史版本' }, { key: 'replace', name: '替换文件' })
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
function clearPress() { if (pressTimer) clearTimeout(pressTimer); pressTimer = undefined }
function openPrivateMenu(node: DriveNode) {
  if (!unlocked.value || !hasVaultToken() || operationBusy.value || selecting.value) return
  operationNode.value = node
  menuOpen.value = true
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
      case 'replace': replacingNode.value = node; replaceInputRef.value?.click(); return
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
  createSpaceOpen.value = createSheetOpen.value = createFolderOpen.value = false
  capturePreviewOpen.value = voiceRecorderOpen.value = false
  capturePreviewFile.value = null
  replacingNode.value = null
  uploadingHint.value = ''
  newSpaceName.value = ''
  privateStats.value = null
  privateActiveCategory.value = 'ALL'
  privateRefreshing.value = false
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
  const query: NodeListQuery = {
    parentId: folderId,
    page: nextPage,
    pageSize: PRIVATE_PAGE_SIZE,
    sort: privateSortConfig.value.field,
    order: privateSortConfig.value.order,
    hidden: true,
  }
  if (privateActiveCategory.value && privateActiveCategory.value !== 'ALL') {
    query.category = privateActiveCategory.value
  }
  try {
    const [res, statsRes] = await Promise.all([
      mobileDriveApi.nodes(space.id, query, signal),
      !append ? mobileDriveApi.stats(space.id, folderId, true, signal).catch(() => null) : Promise.resolve(privateStats.value),
    ])
    if (signal?.aborted || seq !== privateLoadSeq || !hasVaultToken()) return
    privatePage.value = nextPage
    spaceNodes.value = append ? [...spaceNodes.value, ...res.items] : res.items
    if (!append) privateStats.value = statsRes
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
    loadingVaultStatus.value = false
    void loadOverview()
  } else {
    void (async () => {
      loadingVaultStatus.value = true
      const statusPromise = refreshVaultStatus()
      const bioPromise = mobileCapabilities.biometricLock
        ? checkBiometricAvailability().catch(() => null)
        : Promise.resolve(null)
      const [, bioInfo] = await Promise.all([statusPromise, bioPromise])
      if (!vaultViewAlive) return
      if (bioInfo) {
        biometricInfo.value = bioInfo
        biometricVaultEnabled.value = loadSecurityLockPrefs().biometricVaultEnabled
      }
      loadingVaultStatus.value = false
      if (unlocked.value || hasVaultToken()) return
      if (vaultStatus.value && !vaultStatus.value.configured) {
        void nextTick(() => setupPasscodeRef.value?.focus())
        return
      }
      if (vaultStatus.value?.locked) return
      // 默认面容解锁开启且已授权时，初次进入自动触发面容识别；失败后自动回落到私密密码输入
      if (
        !autoBiometricTriggered
        && canUseBiometric.value
        && preferredUnlockMethod.value === 'biometric'
      ) {
        autoBiometricTriggered = true
        void handleBiometricVaultCheck()
      } else {
        focusUnlockPasscode()
      }
    })()
  }
  unsubUpload = onUploadCompleted(evt => {
    if (unlocked.value && activeSpace.value?.id === evt.spaceId && currentFolderId.value === evt.parentId) {
      void loadPrivateSpaceNodes(activeSpace.value, currentFolderId.value, false, true)
    }
  })
})

onBeforeUnmount(() => {
  vaultViewAlive = false
  if (lockoutTimer) {
    clearInterval(lockoutTimer)
    lockoutTimer = undefined
  }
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
    unlockError.value = '请输入私密空间密码'
    passcodeShakeKey.value++
    focusUnlockPasscode()
    return
  }
  unlocking.value = true
  unlockError.value = ''
  try {
    const idleMinutes = loadSecurityLockPrefs().vaultIdleMinutes
    const res = await unlockVaultWithPassword(password.value, idleMinutes)
    if (!vaultViewAlive) { void mobileDriveApi.lockCurrentPrivateSession(res.privateToken).catch(() => {}); return }
    biometricVaultEnabled.value = loadSecurityLockPrefs().biometricVaultEnabled
    forcePasswordFallback.value = false
    switchUnlockMethod(isVaultBiometricEnrolled() ? 'biometric' : 'password')
    setVaultToken(res.privateToken, { expiresAt: res.expiresAt, idleMinutes: res.idleMinutes })
    password.value = ''
    await loadOverview()
  } catch (err) {
    if (vaultViewAlive) {
      password.value = ''
      passcodeShakeKey.value++
      unlockError.value = normalizeErrorMessage(err, '私密密码验证失败')
      await refreshVaultStatus()
      focusUnlockPasscode()
    }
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
  if (route.path === '/private' && (route.query.space || route.query.folder)) {
    void router.replace('/private')
  }
  void refreshVaultStatus()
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

function resetSpaceBrowserState() {
  privateLoadSeq++
  exitSelectMode()
  activeSpace.value = null
  currentFolderId.value = '0'
  privateStats.value = null
  privateActiveCategory.value = 'ALL'
  folderTrail.value = []
  spaceNodes.value = []
}

function openSpace(space: PrivateSpaceItem) {
  exitSelectMode()
  privateActiveCategory.value = 'ALL'
  folderTrail.value = []
  void loadPrivateSpaceNodes(space, '0')
  if (route.query.space !== space.id || route.query.folder) {
    void router.push({ path: '/private', query: { space: space.id } })
  }
}

function exitSpaceBrowser() {
  resetSpaceBrowserState()
  if (route.query.space || route.query.folder) {
    if (typeof window !== 'undefined' && window.history.state?.back === '/private') {
      router.back()
    } else {
      void router.replace('/private')
    }
  }
}

function openPrivateNode(node: DriveNode) {
  if (!hasVaultToken() || !unlocked.value) return
  if (node.nodeType === 'FOLDER' && activeSpace.value) {
    exitSelectMode()
    privateActiveCategory.value = 'ALL'
    folderNameCache.set(node.id, node.name)
    folderTrail.value = [...folderTrail.value, { id: node.id, name: node.name }]
    void loadPrivateSpaceNodes(activeSpace.value, node.id)
    void router.push({ path: '/private', query: { space: activeSpace.value.id, folder: node.id } })
  } else {
    previewNode.value = node
  }
}

function jumpTrail(index: number) {
  if (!activeSpace.value) return
  exitSelectMode()
  privateActiveCategory.value = 'ALL'
  const spaceId = activeSpace.value.id
  let targetQuery: Record<string, string>
  if (index < 0) {
    folderTrail.value = []
    targetQuery = { space: spaceId }
    void loadPrivateSpaceNodes(activeSpace.value, '0')
  } else {
    const target = folderTrail.value[index]
    if (!target) return
    folderTrail.value = folderTrail.value.slice(0, index + 1)
    targetQuery = { space: spaceId, folder: target.id }
    void loadPrivateSpaceNodes(activeSpace.value, target.id)
  }
  const targetFullPath = router.resolve({ path: '/private', query: targetQuery }).fullPath
  if (typeof window !== 'undefined' && window.history.state?.back === targetFullPath) {
    router.back()
  } else if (route.fullPath !== targetFullPath) {
    void router.replace({ path: '/private', query: targetQuery })
  }
}

function goPrivateParent() {
  if (!activeSpace.value || currentFolderId.value === '0') return
  jumpTrail(folderTrail.value.length - 2)
}

// 同步 URL query 与私密空间文件夹层级，使 iOS 左滑返回与顶栏返回键逐级回到上一级文件夹
watch(
  () => [route.query.space, route.query.folder] as const,
  ([rawSpace, rawFolder]) => {
    if (route.path !== '/private' || !unlocked.value || !hasVaultToken()) return
    const qSpace = typeof rawSpace === 'string' ? rawSpace : ''
    const qFolder = typeof rawFolder === 'string' && rawFolder ? rawFolder : '0'
    if (!qSpace) {
      if (activeSpace.value) resetSpaceBrowserState()
      return
    }
    const targetSpace = privateSpaces.value.find(s => s.id === qSpace)
      ?? (activeSpace.value?.id === qSpace ? activeSpace.value : null)
    if (!targetSpace) return
    if (activeSpace.value?.id === targetSpace.id && currentFolderId.value === qFolder) return
    exitSelectMode()
    privateActiveCategory.value = 'ALL'
    if (qFolder === '0') {
      folderTrail.value = []
    } else {
      const idx = folderTrail.value.findIndex(c => c.id === qFolder)
      if (idx >= 0) {
        folderTrail.value = folderTrail.value.slice(0, idx + 1)
      } else {
        folderTrail.value = [...folderTrail.value, { id: qFolder, name: folderNameCache.get(qFolder) || '文件夹' }]
      }
    }
    void loadPrivateSpaceNodes(targetSpace, qFolder)
  },
)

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

function triggerPrivateMediaUpload() {
  if (!activeSpace.value || !hasVaultToken()) return
  if (supportsNativeLivePhoto()) {
    void triggerPrivateNativeMediaUpload()
  } else {
    uploadInputRef.value?.click()
  }
}

function triggerPrivateFileUpload() {
  if (!activeSpace.value || !hasVaultToken()) return
  uploadInputRef.value?.click()
}

function triggerPrivatePhotoCapture() {
  if (!activeSpace.value || !hasVaultToken()) return
  cameraPhotoInputRef.value?.click()
}

function triggerPrivateVideoCapture() {
  if (!activeSpace.value || !hasVaultToken()) return
  cameraVideoInputRef.value?.click()
}

function openPrivateVoiceRecorder() {
  if (!activeSpace.value || !hasVaultToken()) return
  voiceRecorderOpen.value = true
}

function handlePrivateCapturedFile(kind: 'photo' | 'video', event: Event) {
  const input = event.target as HTMLInputElement
  const file = input.files?.[0] ?? null
  input.value = ''
  if (!file) return
  capturePreviewKind.value = kind
  capturePreviewFile.value = file
  capturePreviewOpen.value = true
}

async function handlePrivateConfirmedMediaUpload(file: File) {
  if (!activeSpace.value || !hasVaultToken()) return
  const enqueued = await enqueueFilesWithGuard(activeSpace.value.id, currentFolderId.value, [file])
  if (enqueued) showToast(`已加入上传队列：${file.name}`)
}

async function triggerPrivateNativeMediaUpload() {
  const space = activeSpace.value
  const parentId = currentFolderId.value
  if (!space || !hasVaultToken()) return
  await runNativeMediaUpload({
    spaceId: space.id,
    parentId,
    isActive: () => vaultViewAlive && hasVaultToken() && activeSpace.value?.id === space.id && currentFolderId.value === parentId,
    onRefresh: () => loadPrivateSpaceNodes(space, parentId, false, true),
    onError: (err) => handleVaultLockedError(err, () => clearPrivateSpaceToken(), onVault423),
  })
}

async function handlePrivateReplaceFile(event: Event) {
  const input = event.target as HTMLInputElement
  const file = input.files?.[0]
  input.value = ''
  const target = replacingNode.value
  replacingNode.value = null
  if (!file || !target || !hasVaultToken()) return
  uploadingHint.value = `正在替换 ${target.name}…`
  try {
    await mobileDriveApi.replaceFile(target, file)
    showToast('已替换并生成新版本')
    await refreshPrivate()
  } catch (err) {
    privateError(err, '替换文件失败')
  } finally {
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
</script>

<template>
  <PrivateExpiryOverlay :open="expiryOpen" @unlocked="loadOverview" @leave="expiryOpen = false; router.replace('/me')" />
  <VaultResetSheet v-model:open="resetSheetOpen" @reset-success="handleVaultPasswordResetSuccess" />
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

    <!-- 固定在顶栏内的私密空间浏览头（面包屑 / 分类筛选 / 工具条 / 上传横幅，滚动时绝不移动） -->
    <template v-if="unlocked && activeSpace" #subheader>
      <div v-if="selecting" class="border-t border-border/60 px-3.5 py-2 flex items-center justify-between gap-2">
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

      <div v-else class="border-t border-border/60">
        <!-- 面包屑路径条 -->
        <nav
          ref="privateBreadcrumbRef"
          aria-label="私密目录路径"
          class="m-file-breadcrumb flex h-9 shrink-0 items-center gap-1 overflow-x-auto whitespace-nowrap px-3.5 text-xs text-muted-foreground no-scrollbar"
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

        <!-- 目录分类统计胶囊条（与外部文件管理一致） -->
        <div
          class="file-category-strip flex h-9 shrink-0 items-center gap-2 overflow-x-auto overflow-y-hidden touch-pan-x px-3.5 py-1 no-scrollbar"
        >
          <button
            v-for="pill in privateCategoryPills"
            :key="pill.key"
            :aria-pressed="privateActiveCategory === pill.key"
            type="button"
            class="file-filter-button relative inline-flex shrink-0 items-center justify-center rounded-full px-3 py-1 text-[13px] font-medium transition-colors"
            :class="
              privateActiveCategory === pill.key
                ? 'bg-primary text-primary-foreground font-medium'
                : 'bg-muted text-muted-foreground active:bg-accent'
            "
            @click="selectPrivateCategory(pill.key)"
          >
            {{ pill.label }}
            <span class="ml-0.5 opacity-80">{{ pill.count }}</span>
          </button>
          <span
            v-if="privateStats && privateStats.folders > 0"
            class="file-filter-label inline-flex shrink-0 items-center justify-center rounded-full border border-border px-3 py-1 text-[13px] font-medium text-muted-foreground"
          >
            文件夹 {{ privateStats.folders }}
          </span>
        </div>

        <!-- 工具条：排序 / 多选 / 视图切换（与外部文件管理完全对齐） -->
        <div class="m-files-toolbar flex h-10 items-center justify-between gap-2 px-3.5 text-xs">
          <button
            type="button"
            class="file-filter-button relative inline-flex items-center gap-1.5 rounded-xl px-2 py-1 text-[13px] text-muted-foreground active:bg-accent"
            aria-label="排序方式"
            @click="sortSheetOpen = true"
          >
            <ArrowUpDown :size="15" />
            <span>{{ formatSortLabel(privateSortConfig) }}</span>
          </button>

          <div class="flex shrink-0 items-center -mr-2">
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
          </div>
        </div>
      </div>

      <UploadProgressBanner :message="uploadingHint" />
      <div v-if="switchingPrivateDir" class="m-dir-progress shrink-0" aria-hidden="true" />
    </template>

    <!-- 未解锁：独立验证锁屏 -->
    <div v-if="checkingSession || loadingVaultStatus || sessionError" class="flex-1 flex flex-col items-center justify-center gap-3 px-5 py-10">
      <Loader2 v-if="checkingSession || loadingVaultStatus" class="animate-spin text-muted-foreground" :size="26" aria-label="验证会话" />
      <template v-else>
        <p class="text-sm text-muted-foreground text-center">{{ sessionError }}</p>
        <IosButton size="small" type="primary" @click="loadOverview">重试</IosButton>
        <IosButton size="small" plain @click="clearPrivateSpaceToken(); wipeAllPrivateMemory(); refreshVaultStatus()">重新验证</IosButton>
      </template>
    </div>

    <!-- 初次使用：未设置私密空间独立密码 -->
    <div v-else-if="!unlocked && vaultStatus && !vaultStatus.configured" class="m-vault-lock flex-1 flex items-center justify-center px-5 py-10">
      <form class="m-vault-form w-full max-w-sm space-y-5" @submit.prevent="handleSetupSubmit">
        <div class="m-vault-intro flex flex-col items-center text-center gap-2">
          <CloudIllustration kind="vault" class="size-20" />
          <p class="m-eyebrow">FIRST-TIME SETUP</p>
          <h2 class="font-semibold text-foreground">
            {{ setupStep === 1 ? '设置私密空间密码' : '再次输入以确认' }}
          </h2>
          <p>
            {{ setupStep === 1 ? '独立于账号登录密码（4–32 位），后续可在设置中随时修改。' : '请再次输入刚才设置的私密空间密码。' }}
          </p>
        </div>

        <div class="m-vault-controls space-y-4">
          <VaultPasscodeInput
            v-if="setupStep === 1"
            ref="setupPasscodeRef"
            v-model="setupPassword"
            placeholder="输入 4–32 位私密密码"
            :disabled="setupBusy"
            :autofocus="true"
            :shake-key="passcodeShakeKey"
            aria-label="设置私密空间密码"
            @submit="handleSetupSubmit"
          />
          <VaultPasscodeInput
            v-else
            ref="setupPasscodeRef"
            v-model="setupConfirm"
            placeholder="再次输入私密密码"
            :disabled="setupBusy"
            :autofocus="true"
            :shake-key="passcodeShakeKey"
            aria-label="确认私密空间密码"
            @submit="handleSetupSubmit"
          />

          <p v-if="setupError" class="text-xs text-destructive text-center">{{ setupError }}</p>

          <div class="space-y-2.5 pt-0.5">
            <IosButton
              block
              round
              type="primary"
              native-type="submit"
              :loading="setupBusy"
              :disabled="setupStep === 1 ? setupPassword.length < 4 : !setupConfirm"
            >
              {{ setupStep === 1 ? '下一步' : '完成设置并进入' }}
            </IosButton>
            <div v-if="setupStep === 2" class="flex justify-center">
              <button
                type="button"
                class="px-2 py-1 text-xs text-muted-foreground active:text-foreground"
                :disabled="setupBusy"
                @click="setupStep = 1; setupConfirm = ''; setupError = ''"
              >
                返回上一步
              </button>
            </div>
          </div>
        </div>
        <p class="m-vault-notice">私密密码独立加密存储，遗忘时可通过登录密码重置</p>
      </form>
    </div>

    <!-- 超过 5 次失败进入限制 -->
    <div v-else-if="!unlocked && vaultStatus?.locked" class="m-vault-lock flex-1 flex items-center justify-center px-5 py-10">
      <div class="m-vault-form w-full max-w-sm space-y-5 text-center">
        <div class="m-vault-intro flex flex-col items-center gap-2.5">
          <span class="inline-flex h-16 w-16 items-center justify-center rounded-full bg-destructive/10 text-destructive">
            <Lock :size="28" />
          </span>
          <p class="m-eyebrow">TEMPORARILY LOCKED</p>
          <h2 class="font-semibold text-foreground">私密密码尝试次数过多</h2>
          <p class="leading-relaxed">
            已连续输入错误 {{ vaultStatus.maxAttempts }} 次，请
            <span class="font-medium text-foreground tabular-nums">{{ lockoutRemainingText }}</span>
            后再试，或使用账号登录密码重置。
          </p>
        </div>

        <div class="space-y-2.5">
          <IosButton block round type="primary" @click="resetSheetOpen = true">
            使用登录密码重置私密密码
          </IosButton>
        </div>
        <p class="m-vault-notice">重置后将立即解除限制并清除旧设备快速解锁凭证</p>
      </div>
    </div>

    <!-- 常规解锁：默认面容自动触发 / 失败后或密码模式使用居中向外扩散输入 -->
    <div v-else-if="!unlocked" class="m-vault-lock flex-1 flex items-center justify-center px-5 py-10">
      <form
        class="m-vault-form w-full max-w-sm space-y-4"
        @submit.prevent="activeUnlockMode === 'biometric' ? handleBiometricVaultCheck() : handleUnlock()"
      >
        <div class="m-vault-intro flex flex-col items-center text-center gap-2">
          <CloudIllustration kind="vault" class="size-20" />
          <p class="m-eyebrow">ONLY YOU CAN OPEN</p>
          <h2 class="font-semibold text-foreground">只属于你的安心空间</h2>
          <p>独立私密密码保护，为珍贵内容多一层安心。</p>
        </div>

        <div class="m-vault-controls space-y-4">
          <div v-if="activeUnlockMode === 'biometric'" class="flex flex-col items-center py-2">
            <button
              type="button"
              class="group flex flex-col items-center gap-2.5 rounded-3xl px-6 py-3 transition-transform active:scale-95 disabled:opacity-60"
              :disabled="unlocking"
              @click="handleBiometricVaultCheck"
            >
              <span class="inline-flex h-20 w-20 items-center justify-center rounded-full border border-primary/25 bg-primary/10 text-primary shadow-sm transition-colors group-active:bg-primary/20">
                <Fingerprint v-if="biometricInfo.biometryType === 'fingerprint'" :size="36" :stroke-width="1.6" />
                <ScanFace v-else :size="36" :stroke-width="1.6" />
              </span>
              <span class="text-sm font-medium text-primary">
                {{ unlocking ? `正在验证${biometricInfo.label}…` : `轻点使用${biometricInfo.label}解锁` }}
              </span>
            </button>
          </div>

          <VaultPasscodeInput
            v-else
            ref="passcodeInputRef"
            v-model="password"
            placeholder="输入私密空间密码"
            :disabled="unlocking"
            :autofocus="true"
            :shake-key="passcodeShakeKey"
            @submit="handleUnlock"
          />

          <p v-if="unlockError" class="text-xs text-destructive text-center">{{ unlockError }}</p>
          <p
            v-else-if="activeUnlockMode === 'password' && vaultStatus && vaultStatus.failedAttempts > 0"
            class="text-xs text-amber-600 dark:text-amber-400 text-center"
          >
            已错误 {{ vaultStatus.failedAttempts }} 次，还可尝试 {{ Math.max(0, vaultStatus.maxAttempts - vaultStatus.failedAttempts) }} 次
          </p>

          <div class="space-y-2.5 pt-0.5">
            <IosButton
              v-if="activeUnlockMode === 'password'"
              block
              round
              type="primary"
              native-type="submit"
              :loading="unlocking"
              :disabled="!password"
            >
              验证并进入
            </IosButton>

            <div class="flex items-center justify-center gap-4">
              <button
                v-if="canUseBiometric"
                type="button"
                class="px-2 py-1 text-xs text-muted-foreground active:text-foreground"
                :disabled="unlocking"
                @click="activeUnlockMode === 'biometric' ? switchUnlockMethod('password') : (forcePasswordFallback = false, handleBiometricVaultCheck())"
              >
                {{ activeUnlockMode === 'biometric' ? '改用私密密码验证' : `使用${biometricInfo.label}验证` }}
              </button>
              <button
                type="button"
                class="px-2 py-1 text-xs text-muted-foreground active:text-foreground"
                :disabled="unlocking"
                @click="resetSheetOpen = true"
              >
                忘记私密密码？
              </button>
            </div>
          </div>
        </div>
        <p class="m-vault-notice">私密内容不会混入普通搜索与普通浏览</p>
      </form>
    </div>

    <!-- 已解锁：浏览特定私密空间（与外部文件管理共用 FileBrowserContent） -->
    <div v-else-if="activeSpace" class="flex-1 min-h-0 flex flex-col">
      <input ref="uploadInputRef" type="file" multiple class="hidden" @change="handlePrivateUpload" />
      <input ref="cameraPhotoInputRef" type="file" accept="image/*" capture="environment" class="hidden" @change="handlePrivateCapturedFile('photo', $event)" />
      <input ref="cameraVideoInputRef" type="file" accept="video/*" capture="environment" class="hidden" @change="handlePrivateCapturedFile('video', $event)" />
      <input ref="replaceInputRef" type="file" class="hidden" @change="handlePrivateReplaceFile" />

      <FileBrowserContent
        v-model:refreshing="privateRefreshing"
        v-model:loading-more="loadingMoreNodes"
        v-model:load-more-error="loadMoreNodesError"
        scroll-class="flex-1 min-h-0"
        :page-scroll="false"
        :nodes="spaceNodes"
        :view-mode="privateViewMode"
        :selecting="selecting"
        :selected-node-ids="selectedNodeIds"
        :batch-busy="batchBusy || operationBusy"
        :can-go-parent="currentFolderId !== '0'"
        :ephemeral="true"
        :writable="true"
        :allow-batch-zip="false"
        :initial-loading="loadingNodes && spaceNodes.length === 0"
        :switching-directory="switchingPrivateDir"
        :directory-loading="loadingNodes"
        :finished="!privateHasMore"
        :finished-text="spaceNodes.length >= PRIVATE_PAGE_SIZE ? `已全部加载（共 ${spaceNodes.length} 项）` : ''"
        :empty-title="privateActiveCategory === 'ALL' ? '当前私密目录为空' : '该分类下暂无文件'"
        :empty-description="privateActiveCategory === 'ALL' ? '点击右下角按钮快速新建文件夹或上传文件' : '可切换其他分类筛选或查看全部'"
        :show-empty-quick-actions="privateActiveCategory === 'ALL'"
        @refresh="onPrivateRefresh"
        @load-more="onLoadMorePrivateNodes"
        @go-parent="goPrivateParent"
        @open-node="openPrivateNode"
        @open-menu="openPrivateMenu"
        @toggle-select="toggleNodeSelection"
        @create-folder="createFolderOpen = true"
        @upload-files="triggerPrivateFileUpload"
        @batch-move="openBatchPicker('MOVE')"
        @batch-copy="openBatchPicker('COPY')"
        @batch-delete="executeBatchDelete"
      />

      <!-- 右下角新建/上传 FAB（与外部文件管理一致） -->
      <Transition name="m-pop">
        <FloatingActionButton
          v-if="!selecting"
          @click="createSheetOpen = true"
        />
      </Transition>

      <CreateActionSheet
        v-model:open="createSheetOpen"
        @create-folder="createFolderOpen = true"
        @upload-media="triggerPrivateMediaUpload"
        @capture-photo="triggerPrivatePhotoCapture"
        @capture-video="triggerPrivateVideoCapture"
        @record-voice="openPrivateVoiceRecorder"
        @upload-files="triggerPrivateFileUpload"
      />

      <CapturePreviewSheet
        v-model:open="capturePreviewOpen"
        :file="capturePreviewFile"
        :kind="capturePreviewKind"
        @confirm="handlePrivateConfirmedMediaUpload"
      />

      <VoiceRecorderSheet
        v-model:open="voiceRecorderOpen"
        @recorded="handlePrivateConfirmedMediaUpload"
      />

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
