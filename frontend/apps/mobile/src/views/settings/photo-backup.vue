<script setup lang="ts">
import CloudIllustration from '@repo/ui/CloudIllustration.vue'
import { computed, onMounted, ref, watch } from 'vue'
import { accountApi } from '@/api/account'
import { getAccessToken } from '@repo/session/auth'
import { Network } from '@capacitor/network'
import { accountBackupScope, backupRun, runPhotoBackup, stopPhotoBackup } from '@/native/photo-backup-runner'
import { readBackupStatus, requestBackupPermission, requestBackupNotifications, supportsNativeLivePhoto } from '@/native/live-photo'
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
  filterUnbackedMedia,
  loadBackedUpLedger,
  loadPhotoBackupConfig,
  markBackedUpFingerprints,
  savePhotoBackupConfig,
  shouldRunAutoBackup,
} from '@/native/photo-backup'
import { enqueueFilesWithGuard, uploadState } from '@/stores/uploads'

const ALBUM_OPTIONS = ['Camera', 'Screenshots', 'WeChat', 'Download'] as const

const scope = ref('')
const config = ref(loadPhotoBackupConfig('uninitialized'))
const ledgerCount = ref(0)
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
onMounted(async () => {
  try {
    const token = getAccessToken()
    const user = await accountApi.me()
    if (!token || token !== getAccessToken()) return
    scope.value = accountBackupScope(user.id)
    config.value = loadPhotoBackupConfig(scope.value)
    ledgerCount.value = loadBackedUpLedger(ledgerScope.value).size
    await refreshStatus()
  } catch { showToast('无法读取备份账号，请重新登录') }
})
watch(() => backupRun.revision, () => {
  if (scope.value) {
    config.value = loadPhotoBackupConfig(scope.value)
    ledgerCount.value = loadBackedUpLedger(ledgerScope.value).size
  }
  void refreshStatus()
})

const statusCheck = computed(() =>
  shouldRunAutoBackup(config.value, {
    online: online.value,
    isWifi: wifi.value,
    isCharging: charging.value,
  }),
)

function updateConfig(patch: Partial<typeof config.value>) {
  if (!scope.value) return
  config.value = savePhotoBackupConfig(patch, scope.value)
  ledgerCount.value = loadBackedUpLedger(ledgerScope.value).size
  if (!config.value.enabled || patch.targetSpaceId !== undefined || patch.selectedAlbums !== undefined) stopPhotoBackup()
}

async function toggleAutomatic(value: boolean) {
  if (!scope.value || !autoSupported) return
  if (value) {
    try {
      const permission = await requestBackupPermission()
      if (!permission.authorized) { showToast('需要相册访问权限才能自动备份'); return }
      await requestBackupNotifications().catch(() => undefined)
    } catch { showToast('无法获取相册权限'); return }
  }
  updateConfig({ enabled: value })
  if (value) void runPhotoBackup()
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
  const ledger = loadBackedUpLedger(destination)
  for (const item of uploadState.items) {
    if (item.spaceId === config.value.targetSpaceId && item.parentId === (config.value.targetParentId || '0') && ['queued', 'uploading', 'paused', 'error'].includes(item.status)) ledger.add(buildMediaFingerprint(item.file))
  }
  const freshFiles = filterUnbackedMedia(rawFiles, ledger)
  const skipped = rawFiles.length - freshFiles.length
  if (freshFiles.length === 0) {
    showToast(`所选 ${rawFiles.length} 个媒体已备份或存在待处理任务`)
    return
  }

  backingUp.value = true
  try {
    const enqueued = await enqueueFilesWithGuard(
      config.value.targetSpaceId,
      config.value.targetParentId || '0',
      freshFiles,
      file => {
        const count = markBackedUpFingerprints([buildMediaFingerprint(file)], destination)
        savePhotoBackupConfig({ lastRunAt: new Date().toISOString() }, accountScope)
        if (scope.value === accountScope && ledgerScope.value === destination) {
          ledgerCount.value = count
          config.value = loadPhotoBackupConfig(accountScope)
        }
      },
    )
    if (enqueued) {
      showToast(
        skipped > 0
          ? `已增量入队 ${freshFiles.length} 项，跳过已备份或已入队 ${skipped} 项`
          : `已增量入队 ${freshFiles.length} 项媒体备份`,
      )
    }
  } finally {
    backingUp.value = false
  }
}

async function handleResetLedger() {
  try {
    await showConfirmDialog({
      title: '重置增量备份记录',
      message: '清空本地已备份指纹记录后，下次扫描将重新比对（云端相同文件仍可通过 SHA-256 秒传去重）。',
      confirmButtonText: '确认重置',
      confirmButtonColor: 'var(--destructive)',
    })
  } catch {
    return
  }
  if (!scope.value || backupRun.running) { showToast('请在备份停止后重置'); return }
  clearBackedUpLedger(ledgerScope.value)
  ledgerCount.value = 0
  showToast('已重置本地增量记录')
}
</script>

<template>
  <MobileShell title="相册自动增量备份" fallback-path="/me" padded>
    <div class="space-y-4 pb-6">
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
          <span class="shrink-0 tabular-nums font-medium text-foreground">已记录 {{ ledgerCount }} 项</span>
        </div>
        <button v-if="autoSupported" type="button" class="text-xs text-primary" @click="requestBackupNotifications().then(result => showToast(result.authorized ? '已允许备份状态通知' : '请在系统设置中允许 Cloudlane 通知')).catch(() => showToast('无法读取通知权限'))">
          开启后台备份状态通知
        </button>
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
