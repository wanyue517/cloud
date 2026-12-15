<script setup lang="ts">
import CloudIllustration from '@repo/ui/CloudIllustration.vue'
import { computed, onMounted, ref, watch } from 'vue'
import { backupSettings, prepareMobileAccount, updateBackupSettings } from '@/stores/account-settings'
import { Network } from '@capacitor/network'
import { backupRun, resetBackupScan, restartPhotoBackup, runPhotoBackup, stopPhotoBackup, syncNativeBackupSettings, synchronizePhotoBackup } from '@/native/photo-backup-runner'
import { readBackupStatus, listBackupAlbums, type BackupAlbum, requestBackupPermission, requestBackupNotifications, setBackupNotifications, supportsNativeLivePhoto } from '@/native/live-photo'
import IosButton from '@/components/ios/IosButton.vue'
import IosSwitch from '@/components/ios/IosSwitch.vue'
import { showConfirmDialog, showToast } from '@/lib/feedback'
import { FolderOpen, Image as ImageIcon, RefreshCw, Trash2, Wifi } from '@lucide/vue'
import { formatDateTime } from '@repo/drive-core/format'
import { MobileShell, BottomSheet } from '@/components/common'
import FolderPickerSheet from '@/components/drive/FolderPickerSheet.vue'
import { networkStatus } from '@/lib/network'
import {
  backupLedgerScope,
  backupLedgerSyncedAt,
  buildMediaFingerprint,
  clearBackedUpLedger,
  completedBackupCount,
  skippedBackupCount,
  skippedBackupKey,
  loadBackedUpLedger,
  loadPhotoBackupConfig,
  markBackedUpFingerprints,
  shouldRunAutoBackup,
} from '@/native/photo-backup'
import { enqueueFilesWithGuard } from '@/stores/uploads'

const albums = ref<BackupAlbum[]>([])
const albumLoading = ref(false)
const albumError = ref('')
const limitedAlbums = ref(false)
const orderOptions = [{ value: 'NEWEST', title: '最新照片优先', description: '按拍摄时间从新到旧（推荐）' }, { value: 'OLDEST', title: '最早照片优先', description: '按拍摄时间从旧到新' }] as const

const scope = computed(() => backupSettings.scope)
const config = computed(() => backupSettings.config ?? loadPhotoBackupConfig('uninitialized'))
const albumOptions = computed<BackupAlbum[]>(() => {
  const known: BackupAlbum[] = albums.value.length ? albums.value : [{ id: 'Camera', title: '所有照片与视频', count: -1 }]
  const missing = config.value.selectedAlbums.filter(id => !known.some(a => a.id === id || a.legacy === id))
  return [...known, ...missing.map(id => ({ id, title: id.startsWith('album:') ? '不可用的相册' : id === 'Screenshots' ? '截屏' : id, count: -1 }))]
})
const ledgerCount = ref(0)
const skippedCount = ref(0)
const notificationBusy = ref(false)
const conflictOptions = [
  { value: 'KEEP_BOTH', title: '保留两者', description: '不同内容自动添加编号，推荐' },
  { value: 'SKIP', title: '跳过同名', description: '不覆盖现有文件，跳过项单独记录' },
  { value: 'REPLACE', title: '替换文件', description: '普通文件新增版本；目录与实况不覆盖' },
] as const
function refreshLedger() {
  const ledger = loadBackedUpLedger(ledgerScope.value)
  ledgerCount.value = completedBackupCount(ledger)
  skippedCount.value = skippedBackupCount(ledger)
}
const ledgerScope = computed(() => backupLedgerScope(scope.value, config.value.targetSpaceId, config.value.targetParentId))
const policyOpen = ref(false)
const albumsOpen = ref(false)
const folderPickerOpen = ref(false)
const fileInputRef = ref<HTMLInputElement | null>(null)
const backingUp = ref(false)
const autoSupported = supportsNativeLivePhoto()
const charging = ref(false)
const wifi = ref(false)
const online = ref(networkStatus.online)
async function refreshAlbums() {
  if (!autoSupported || albumLoading.value) return
  albumLoading.value = true
  albumError.value = ''
  try {
    const result = await listBackupAlbums()
    albums.value = result.albums
    limitedAlbums.value = result.limited
  } catch { albumError.value = '无法读取系统相册，请检查相册权限或更新 App' }
  finally { albumLoading.value = false }
}
async function refreshStatus() {
  if (!autoSupported) return
  try {
    const [battery, net] = await Promise.all([readBackupStatus(), Network.getStatus()])
    charging.value = battery.charging
    wifi.value = net.connectionType === 'wifi'
    online.value = net.connected
  } catch { charging.value = false; wifi.value = false }
}
onMounted(() => {
  if (!scope.value) void prepareMobileAccount()
  void refreshStatus()
  void refreshAlbums()
})
watch(() => [scope.value, ledgerScope.value, backupRun.revision] as const, () => {
  if (scope.value) refreshLedger()
  else { ledgerCount.value = 0; skippedCount.value = 0 }
}, { immediate: true })
watch(() => backupRun.revision, () => { void refreshStatus() })

const statusCheck = computed(() =>
  shouldRunAutoBackup(config.value, {
    online: online.value,
    isWifi: wifi.value,
    isCharging: charging.value,
  }),
)

function updateConfig(patch: Partial<typeof config.value>) {
  if (!scope.value) return
  updateBackupSettings(patch, scope.value)
  refreshLedger()
  void syncNativeBackupSettings(true)
  if (patch.enabled === false) stopPhotoBackup()
  if (patch.includeLocation !== undefined || patch.conflictPolicy !== undefined || patch.order !== undefined || patch.selectedAlbums !== undefined || patch.targetSpaceId !== undefined || patch.targetParentId !== undefined) restartPhotoBackup()
}

async function toggleAutomatic(value: boolean) {
  if (!scope.value || !autoSupported) return
  if (value) {
    try {
      const permission = await requestBackupPermission()
      if (!permission.authorized) { showToast('需要相册访问权限才能自动备份'); return }
    } catch { showToast('无法获取相册权限'); return }
  }
  updateConfig({ enabled: value })
  if (value) { void refreshAlbums(); void runPhotoBackup() }
}

async function toggleNotifications(value: boolean) {
  if (!scope.value || !autoSupported || notificationBusy.value) return
  notificationBusy.value = true
  try {
    if (value && !(await requestBackupNotifications()).authorized) {
      showToast('请在系统设置中允许备份状态通知')
      return
    }
    await setBackupNotifications(value)
    updateConfig({ notificationsEnabled: value })
  } catch { showToast('无法更新备份通知设置') }
  finally { notificationBusy.value = false }
}

async function selectConflict(value: typeof config.value.conflictPolicy) {
  if (value === config.value.conflictPolicy) return
  if (value === 'REPLACE') {
    try {
      await showConfirmDialog({ title: '替换同名文件？', message: '不同内容的同名普通文件将新增一个版本并成为当前版本，旧版本按系统历史版本策略保留。目录、受保护文件与实况照片不会被覆盖。', confirmButtonText: '启用替换' })
    } catch { return }
  }
  updateConfig({ conflictPolicy: value })
}

function albumSelected(album: BackupAlbum) {
  return config.value.selectedAlbums.includes(album.id) || Boolean(album.legacy && config.value.selectedAlbums.includes(album.legacy))
}
function toggleAlbum(album: BackupAlbum) {
  const cur = new Set(config.value.selectedAlbums)
  if (album.id === 'Camera') {
    updateConfig({ selectedAlbums: cur.has('Camera') ? [] : ['Camera'] })
    return
  }
  const wasAll = cur.delete('Camera')
  if (!wasAll && albumSelected(album)) { cur.delete(album.id); if (album.legacy) cur.delete(album.legacy) }
  else cur.add(album.id)
  updateConfig({ selectedAlbums: Array.from(cur) })
}

function handleFolderPicked(payload: { targetSpaceId: string; targetParentId: string; targetLabel: string }) {
  updateConfig({
    targetSpaceId: payload.targetSpaceId,
    targetParentId: payload.targetParentId,
    targetLabel: payload.targetLabel,
  })
  folderPickerOpen.value = false
  showToast('已更新相册备份目标目录')
}

function triggerManualBackupPick() {
  if (!scope.value) { showToast('请先登录'); return }
  if (backupRun.syncing || backupRun.syncPending) { showToast('请先完成增量记录同步'); return }
  if (!config.value.targetSpaceId) {
    showToast('请先选择备份目标目录')
    folderPickerOpen.value = true
    return
  }
  fileInputRef.value?.click()
}

async function handleBackupFilesSelected(event: Event) {
  const input = event.target as HTMLInputElement
  const rawFiles = input.files ? Array.from(input.files) : []
  input.value = ''
  if (!rawFiles.length || !config.value.targetSpaceId || !scope.value) return

  const accountScope = scope.value
  const destination = ledgerScope.value
  // File name, byte length and lastModified are not proof of identical content.
  // Let the server compare verified content and apply the directory conflict policy.
  const freshFiles = rawFiles
  const conflict = config.value.conflictPolicy

  backingUp.value = true
  try {
    const enqueued = await enqueueFilesWithGuard(
      config.value.targetSpaceId,
      config.value.targetParentId || '0',
      freshFiles,
      (file, skipped) => {
        markBackedUpFingerprints([skipped ? skippedBackupKey(buildMediaFingerprint(file)) : buildMediaFingerprint(file)], destination)
        updateBackupSettings({ lastRunAt: new Date().toISOString() }, accountScope)
        if (scope.value === accountScope && ledgerScope.value === destination) {
          refreshLedger()
        }
      },
      { conflict, scope: destination },
    )
    if (enqueued) showToast(`已加入上传队列，共 ${freshFiles.length} 项`)
  } finally {
    backingUp.value = false
  }
}

async function handleSyncLedger() {
  try {
    const count = await synchronizePhotoBackup()
    showToast(count === null ? '将在当前备份项结束后同步' : count ? `已恢复 ${count} 项备份记录` : '增量记录已同步')
    refreshLedger()
  } catch { showToast('增量记录同步失败，请稍后重试') }
}

async function handleResetLedger() {
  try {
    await showConfirmDialog({
      title: '重置增量备份记录',
      message: '清空本地记录后，下次扫描会先从云端恢复增量记录，不会删除云端文件。无法确认的历史照片仍按现有备份策略处理。',
      confirmButtonText: '确认重置',
      confirmButtonColor: 'var(--destructive)',
    })
  } catch {
    return
  }
  if (!scope.value || backupRun.running || backupRun.syncing || backupRun.syncPending) { showToast('请在备份停止后重置'); return }
  clearBackedUpLedger(ledgerScope.value)
  refreshLedger()
  resetBackupScan()
  void syncNativeBackupSettings(false)
  showToast('已重置本地增量记录，下次扫描将自动恢复')
}
</script>

<template>
  <MobileShell title="照片备份" fallback-path="/me" padded>
    <p class="m-eyebrow">AUTO BACKUP</p><h1 class="m-page-heading">安心留住每个瞬间</h1>
    <div v-if="!backupSettings.config" class="m-panel space-y-3 text-sm text-muted-foreground">
      <p>正在初始化备份账号配置，请确认网络及登录状态。</p>
      <IosButton block plain @click="prepareMobileAccount">重新加载</IosButton>
    </div>
    <div v-else class="space-y-4 pb-1">
      <section class="m-panel space-y-3.5">
        <div class="flex items-center justify-between gap-3">
          <div class="flex items-center gap-2.5 min-w-0">
            <CloudIllustration kind="backup" class="size-12" />
            <div class="min-w-0">
              <p class="text-sm font-semibold text-foreground">相册自动备份</p>
              <p class="text-xs text-muted-foreground">
                {{ autoSupported ? '自动备份相册新照片，切到后台也会尽量继续完成' : '当前平台仅支持手动选择照片备份' }}
              </p>
            </div>
          </div>
          <IosSwitch
            :model-value="config.enabled"
            size="22px"
            :disabled="!autoSupported || !scope"
            @update:model-value="v => toggleAutomatic(Boolean(v))"
          />
        </div>

        <div class="rounded-xl bg-muted/60 px-3 py-2 text-xs text-muted-foreground flex items-center justify-between gap-2">
          <span class="truncate">{{ backupRun.message || (statusCheck.allowed ? '当前满足自动备份条件' : statusCheck.reason) }}</span>
          <span class="shrink-0 tabular-nums font-medium text-foreground">已备份 {{ ledgerCount }} 项<span v-if="skippedCount"> · 跳过 {{ skippedCount }}</span></span>
        </div>
        <div v-if="config.enabled && backupRun.bgDiagnostic" class="px-1 text-[11px] leading-relaxed text-muted-foreground/85">
          上次后台：{{ backupRun.bgDiagnostic }}
        </div>

        <!-- 实时备份进度列表（极简无卡片，一行一个，支持多任务并发展示） -->
        <div v-if="backupRun.activeTasks.length > 0" class="divide-y divide-border/50 border-t border-border/60 pt-1">
          <div
            v-for="task in backupRun.activeTasks"
            :key="task.key"
            class="py-2 space-y-1.5"
          >
            <div class="flex items-center justify-between gap-3 text-xs">
              <span class="min-w-0 truncate text-foreground">{{ task.name }}</span>
              <span class="shrink-0 tabular-nums text-muted-foreground">
                {{ task.phase === 'preparing' ? '读取中' : task.phase === 'hashing' ? '校验中' : task.phase === 'processing' ? '处理中' : `${Math.max(1, task.percent)}%` }}
              </span>
            </div>
            <div class="h-0.5 w-full overflow-hidden rounded-full bg-muted">
              <div
                class="h-full rounded-full bg-primary transition-[width] duration-200"
                :style="{ width: `${task.phase === 'preparing' ? 10 : task.phase === 'hashing' ? 18 : task.phase === 'processing' ? 99 : Math.max(4, Math.min(99, task.percent))}%` }"
              />
            </div>
          </div>
        </div>
        <div v-if="autoSupported" class="flex items-center justify-between gap-3 border-t border-border pt-3">
          <div>
            <p class="text-sm font-medium text-foreground">后台备份完成通知</p>
            <p class="text-xs text-muted-foreground">后台自动备份完成时发送系统通知</p>
          </div>
          <IosSwitch :model-value="config.notificationsEnabled" size="20px" :disabled="!scope || notificationBusy" @update:model-value="v => toggleNotifications(Boolean(v))" />
        </div>
      </section>

      <section v-if="autoSupported" class="m-panel space-y-3">
        <div class="flex items-center justify-between gap-3">
          <div>
            <p class="text-sm font-medium text-foreground">备份相册地点信息</p>
            <p class="text-xs text-muted-foreground">同步系统相册中的拍摄地点（含手动调整的位置）。关闭不删除原件内已有 GPS，也不会清除此前已保存的位置。</p>
          </div>
          <IosSwitch :model-value="config.includeLocation" size="20px" :disabled="!scope" @update:model-value="v => updateConfig({ includeLocation: Boolean(v) })" />
        </div>
      </section>

      <!-- 备份目标与条件 -->
      <section class="m-panel space-y-3.5">
        <button
          type="button"
          class="w-full flex items-center justify-between gap-3 text-left"
          @click="folderPickerOpen = true"
        >
          <div class="flex items-center gap-2.5 min-w-0">
            <FolderOpen :size="18" class="text-primary shrink-0" />
            <div class="min-w-0">
              <p class="text-sm font-medium text-foreground">备份目标目录</p>
              <p class="text-xs leading-snug text-muted-foreground whitespace-normal break-words">{{ config.targetLabel }}</p>
            </div>
          </div>
          <span class="text-xs font-medium text-primary shrink-0">更改</span>
        </button>

        <div class="flex items-center justify-between gap-3 border-t border-border pt-3">
          <div class="flex items-center gap-2 min-w-0">
            <Wifi :size="16" class="text-muted-foreground shrink-0" />
            <div>
              <p class="text-sm font-medium text-foreground">仅 Wi-Fi 下备份</p>
              <p class="text-xs text-muted-foreground">仅在 Wi-Fi 连接时启动下一项自动备份</p>
            </div>
          </div>
          <IosSwitch
            :model-value="config.wifiOnly"
            size="20px"
            @update:model-value="v => updateConfig({ wifiOnly: Boolean(v) })"
          />
        </div>

        <div class="flex items-center justify-between gap-3 border-t border-border pt-3">
          <div>
            <p class="text-sm font-medium text-foreground">仅充电时备份</p>
            <p class="text-xs text-muted-foreground">仅在确认接入电源时启动自动备份</p>
          </div>
          <IosSwitch
            :model-value="config.chargingOnly"
            size="20px"
            @update:model-value="v => updateConfig({ chargingOnly: Boolean(v) })"
          />
        </div>
      </section>

      <section class="m-record-group divide-y divide-border">
        <button type="button" class="m-record-row w-full flex items-center justify-between text-left gap-3" @click="policyOpen = true">
          <div><p class="text-sm font-semibold">备份策略</p><p class="text-xs text-muted-foreground mt-1">{{ conflictOptions.find(o => o.value === config.conflictPolicy)?.title }} · {{ config.order === 'OLDEST' ? '最早优先' : '最新优先' }}</p></div><span class="text-xs text-primary shrink-0">调整</span>
        </button>
        <button type="button" class="m-record-row w-full flex items-center justify-between text-left gap-3" @click="albumsOpen = true">
          <div><p class="text-sm font-semibold">需要备份的相册</p><p class="text-xs text-muted-foreground mt-1">{{ config.selectedAlbums.includes('Camera') ? '所有照片与视频' : `已选择 ${config.selectedAlbums.length} 个相册` }}</p></div><span class="text-xs text-primary shrink-0">选择</span>
        </button>
      </section>
      <p v-if="config.lastRunAt" class="text-xs text-muted-foreground">上次备份：{{ formatDateTime(config.lastRunAt) }}</p>
      <!-- 立即增量备份操作 -->
      <div class="space-y-2.5">

        <input
          ref="fileInputRef"
          type="file"
          accept="image/*,video/*"
          multiple
          class="hidden"
          @change="handleBackupFilesSelected"
        />
        <IosButton
          block
          round
          type="primary"
          :loading="backingUp" :disabled="backupRun.syncing || backupRun.syncPending"
          :plain="autoSupported"
          class="!h-11"
          @click="triggerManualBackupPick"
        >
          <span class="inline-flex items-center gap-1.5">
            <RefreshCw :size="15" />
            <span>选择照片立即备份</span>
          </span>
        </IosButton>

        <div class="flex flex-wrap items-center justify-center gap-x-5 gap-y-1 pt-2 text-xs text-muted-foreground">
          <button v-if="autoSupported" type="button" class="inline-flex min-h-9 items-center gap-1 disabled:opacity-50" :disabled="!config.targetSpaceId || backupRun.syncing || backupRun.syncPending" @click="handleSyncLedger">
            <RefreshCw :size="13" :class="{ 'animate-spin': backupRun.syncing }" />
            {{ backupRun.syncing ? '正在同步增量记录' : backupRun.syncPending ? '等待同步' : '同步增量记录' }}
          </button>
          <button type="button" class="inline-flex min-h-9 items-center gap-1 disabled:opacity-50" :disabled="backupRun.running || backupRun.syncing || backupRun.syncPending" @click="handleResetLedger">
            <Trash2 :size="13" /> 重置本地记录
          </button>
        </div>
        <p v-if="backupRun.revision >= 0 && backupLedgerSyncedAt(ledgerScope)" class="text-center text-xs text-muted-foreground">
          上次同步：{{ formatDateTime(backupLedgerSyncedAt(ledgerScope) || '') }}
        </p>
      </div>
    </div>

    <template v-if="autoSupported && backupSettings.config" #footer>
      <IosButton v-if="backupRun.running" block plain @click="stopPhotoBackup(true)">暂停备份</IosButton>
      <IosButton v-else block :disabled="!config.enabled || backupRun.syncing || backupRun.syncPending" @click="runPhotoBackup()">立即扫描并备份</IosButton>
    </template>
    <BottomSheet v-model:open="policyOpen" title="备份策略" subtitle="修改后自动保存，将应用于后续备份任务">
      <div class="space-y-4">
      <section class="m-panel space-y-3">
        <div>
          <h3 class="text-sm font-semibold text-foreground">同名文件处理</h3>
          <p class="text-xs text-muted-foreground mt-1">内容完全相同的普通文件优先复用；实况照片作为完整一组保留。</p>
        </div>
        <button v-for="option in conflictOptions" :key="option.value" type="button"
          class="w-full flex items-center justify-between gap-3 text-left border-t border-border pt-3"
          :disabled="!scope" @click="selectConflict(option.value)">
          <div>
            <p class="text-sm font-medium text-foreground">{{ option.title }}</p>
            <p class="text-xs text-muted-foreground">{{ option.description }}</p>
          </div>
          <span class="size-5 shrink-0 rounded-full border flex items-center justify-center"
            :class="config.conflictPolicy === option.value ? 'border-primary' : 'border-muted-foreground/40'">
            <span v-if="config.conflictPolicy === option.value" class="size-2.5 rounded-full bg-primary" />
          </span>
        </button>
      </section>

      <section v-if="autoSupported" class="m-panel space-y-3">
        <h3 class="text-sm font-semibold text-foreground">备份顺序</h3>
        <button v-for="option in orderOptions" :key="option.value" type="button"
          class="w-full flex items-center justify-between gap-3 text-left border-t border-border pt-3"
          @click="config.order !== option.value && updateConfig({ order: option.value })">
          <div><p class="text-sm font-medium">{{ option.title }}</p><p class="text-xs text-muted-foreground">{{ option.description }}</p></div>
          <span class="size-5 shrink-0 rounded-full border flex items-center justify-center"
            :class="config.order === option.value ? 'border-primary' : 'border-muted-foreground/40'">
            <span v-if="config.order === option.value" class="size-2.5 rounded-full bg-primary" />
          </span>
        </button>
        <p class="text-xs text-muted-foreground">已开始的任务优先续传，无拍摄时间的媒体最后处理。</p>
      </section>

      </div>
      <template #footer><IosButton block @click="policyOpen = false">完成</IosButton></template>
    </BottomSheet>
    <BottomSheet v-model:open="albumsOpen" title="选择备份相册" subtitle="修改后自动保存，仅备份系统授权的内容">
      <!-- 本地相册范围 -->
      <section class="m-panel space-y-3">
        <div class="flex items-center gap-2">
          <ImageIcon :size="16" class="text-primary" />
          <h3 class="text-sm font-semibold text-foreground">需要备份的相册</h3>
        </div>
        <p v-if="limitedAlbums" class="text-xs text-muted-foreground">当前仅能备份系统授权的照片。</p>
        <p v-if="albumError" class="text-xs text-destructive">{{ albumError }}</p>
        <button v-if="autoSupported" type="button" class="text-xs text-primary" :disabled="albumLoading"
          @click="refreshAlbums">{{ albumLoading ? '正在读取相册…' : '刷新系统相册' }}</button>
        <div class="flex flex-wrap gap-2">
          <button
            v-for="album in albumOptions"
            :key="album.id"
            type="button"
            class="mobile-option-control rounded-full border px-3 text-xs font-medium transition-colors"
            :class="
              albumSelected(album)
                ? 'border-primary bg-primary text-primary-foreground'
                : 'border-border bg-background text-muted-foreground'
            "
            @click="toggleAlbum(album)"
          >
            {{ album.title }}<span v-if="album.count >= 0" class="ml-1 opacity-70">{{ album.count }}</span>
          </button>
        </div>

        <p v-if="config.lastRunAt" class="text-xs text-muted-foreground">
          上次备份时间：{{ formatDateTime(config.lastRunAt) }}
        </p>
      </section>


      <template #footer><IosButton block @click="albumsOpen = false">完成选择</IosButton></template>
    </BottomSheet>
    <FolderPickerSheet
      v-model:open="folderPickerOpen"
      mode="COPY"
      :source-space-id="config.targetSpaceId || '0'"
      title="选择相册备份目录"
      @confirm="handleFolderPicked"
    />
  </MobileShell>
</template>
