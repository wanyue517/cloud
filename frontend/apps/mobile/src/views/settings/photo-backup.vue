<script setup lang="ts">
import CloudIllustration from '@repo/ui/CloudIllustration.vue'
import { computed, onMounted, ref, watch } from 'vue'
import { backupSettings, prepareMobileAccount, updateBackupSettings } from '@/stores/account-settings'
import { Network } from '@capacitor/network'
import { backupRun, resetBackupScan, runPhotoBackup, stopPhotoBackup } from '@/native/photo-backup-runner'
import { readBackupStatus, requestBackupPermission, requestBackupNotifications, setBackupNotifications, supportsNativeLivePhoto } from '@/native/live-photo'
import IosButton from '@/components/ios/IosButton.vue'
import IosSwitch from '@/components/ios/IosSwitch.vue'
import { showConfirmDialog, showToast } from '@/lib/feedback'
import { FolderOpen, Image as ImageIcon, RefreshCw, Trash2, Wifi } from '@lucide/vue'
import { formatDateTime } from '@repo/drive-core/format'
import { MobileShell } from '@/components/common'
import FolderPickerSheet from '@/components/drive/FolderPickerSheet.vue'
import { networkStatus } from '@/lib/network'
import {
  backupLedgerScope,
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

const ALBUM_OPTIONS = ['Camera', 'Screenshots', 'WeChat', 'Download'] as const

const scope = computed(() => backupSettings.scope)
const config = computed(() => backupSettings.config ?? loadPhotoBackupConfig('uninitialized'))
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
const folderPickerOpen = ref(false)
const fileInputRef = ref<HTMLInputElement | null>(null)
const backingUp = ref(false)
const autoSupported = supportsNativeLivePhoto()
const charging = ref(false)
const wifi = ref(false)
const online = ref(networkStatus.online)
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
  if (patch.enabled === false || patch.targetSpaceId !== undefined || patch.targetParentId !== undefined || patch.selectedAlbums !== undefined) stopPhotoBackup()
  if (patch.conflictPolicy !== undefined) { resetBackupScan(); if (config.value.enabled) void runPhotoBackup() }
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
  if (value) void runPhotoBackup()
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

function toggleAlbum(album: string) {
  const cur = new Set(config.value.selectedAlbums)
  if (cur.has(album)) cur.delete(album)
  else cur.add(album)
  updateConfig({ selectedAlbums: Array.from(cur) })
}

function handleFolderPicked(payload: { targetSpaceId: string; targetParentId: string; targetLabel: string }) {
  updateConfig({
    targetSpaceId: payload.targetSpaceId,
    targetParentId: payload.targetParentId,
    targetLabel: payload.targetLabel,
  })
  showToast('已更新相册备份目标目录')
}

function triggerManualBackupPick() {
  if (!scope.value) { showToast('请先登录'); return }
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
    if (enqueued) showToast(`已入队 ${freshFiles.length} 项，将在云端校验重复内容`)
  } finally {
    backingUp.value = false
  }
}

async function handleResetLedger() {
  try {
    await showConfirmDialog({
      title: '重置增量备份记录',
      message: '清空本地已备份及跳过记录后，下次扫描将重新比对云端内容。旧版无哈希的文件可能需要按同名策略处理。',
      confirmButtonText: '确认重置',
      confirmButtonColor: 'var(--destructive)',
    })
  } catch {
    return
  }
  if (!scope.value || backupRun.running) { showToast('请在备份停止后重置'); return }
  clearBackedUpLedger(ledgerScope.value)
  refreshLedger()
  resetBackupScan()
  showToast('已重置本地增量记录')
}
</script>

<template>
  <MobileShell title="相册自动增量备份" fallback-path="/me" padded>
    <div v-if="!backupSettings.config" class="m-panel space-y-3 text-sm text-muted-foreground">
      <p>正在初始化备份账号配置，请确认网络及登录状态。</p>
      <IosButton block plain @click="prepareMobileAccount">重新加载</IosButton>
    </div>
    <div v-else class="space-y-4 pb-6">
      <section class="m-panel space-y-3.5">
        <div class="flex items-center justify-between gap-3">
          <div class="flex items-center gap-2.5 min-w-0">
            <CloudIllustration kind="backup" class="size-12" />
            <div class="min-w-0">
              <p class="text-sm font-semibold text-foreground">相册自动增量备份</p>
              <p class="text-xs text-muted-foreground">
                {{ autoSupported ? '前台自动扫描，已开始的直传分片可由 iOS 在后台继续；系统暂停后自动续传' : '当前平台仅支持手动增量备份' }}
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
          <span>{{ backupRun.message || (statusCheck.allowed ? '当前满足自动备份条件' : statusCheck.reason) }}</span>
          <span class="shrink-0 tabular-nums font-medium text-foreground">已备份 {{ ledgerCount }} 项<span v-if="skippedCount"> · 跳过 {{ skippedCount }}</span></span>
        </div>
        <div v-if="autoSupported" class="flex items-center justify-between gap-3 border-t border-border pt-3">
          <div>
            <p class="text-sm font-medium text-foreground">后台备份状态通知</p>
            <p class="text-xs text-muted-foreground">后台进行、暂停或中断时发送系统通知</p>
          </div>
          <IosSwitch :model-value="config.notificationsEnabled" size="20px" :disabled="!scope || notificationBusy" @update:model-value="v => toggleNotifications(Boolean(v))" />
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
              <p class="text-xs text-muted-foreground truncate">{{ config.targetLabel }}</p>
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

      <!-- 本地相册范围 -->
      <section class="m-panel space-y-3">
        <div class="flex items-center gap-2">
          <ImageIcon :size="16" class="text-primary" />
          <h3 class="text-sm font-semibold text-foreground">需要备份的相册</h3>
        </div>
        <div class="flex flex-wrap gap-2">
          <button
            v-for="album in ALBUM_OPTIONS"
            :key="album"
            type="button"
            class="mobile-option-control rounded-full border px-3 text-xs font-medium transition-colors"
            :class="
              config.selectedAlbums.includes(album)
                ? 'border-primary bg-primary text-primary-foreground'
                : 'border-border bg-background text-muted-foreground'
            "
            @click="toggleAlbum(album)"
          >
            {{ ({ Camera: '所有照片与视频', Screenshots: '截屏', WeChat: 'WeChat', Download: 'Download' })[album] }}
          </button>
        </div>

        <p v-if="config.lastRunAt" class="text-xs text-muted-foreground">
          上次备份时间：{{ formatDateTime(config.lastRunAt) }}
        </p>
      </section>

      <!-- 立即增量备份操作 -->
      <div class="space-y-2.5">
        <IosButton v-if="autoSupported" block :loading="backupRun.running" :disabled="!config.enabled" @click="runPhotoBackup">立即扫描并备份</IosButton>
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
          :loading="backingUp"
          class="!h-11"
          @click="triggerManualBackupPick"
        >
          <span class="inline-flex items-center gap-1.5">
            <RefreshCw :size="15" />
            <span>选择相册媒体立即增量备份</span>
          </span>
        </IosButton>

        <IosButton block round plain type="default" class="!h-10" @click="handleResetLedger">
          <span class="inline-flex items-center gap-1.5 text-xs">
            <Trash2 :size="14" />
            <span>重置本地增量指纹记录</span>
          </span>
        </IosButton>
      </div>
    </div>

    <FolderPickerSheet
      v-model:open="folderPickerOpen"
      mode="COPY"
      :source-space-id="config.targetSpaceId || '0'"
      title="选择相册备份目录"
      @confirm="handleFolderPicked"
    />
  </MobileShell>
</template>
