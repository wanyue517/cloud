<script setup lang="ts">
import { kPage } from 'konsta/vue'
import { computed, onActivated, onBeforeUnmount, onDeactivated, ref } from 'vue'
import { useRouter } from 'vue-router'
import IosButton from '@/components/ios/IosButton.vue'
import { showConfirmDialog, showToast } from '@/lib/feedback'
import { Ban, Check, ChevronRight, Folder, Link2, Mail, Trash2, Users, X } from '@lucide/vue'
import { roleLabel } from '@repo/drive-core/categories'
import { normalizeErrorMessage } from '@repo/drive-core/errors'
import { formatDateTime } from '@repo/drive-core/format'
import {
  mobileShareApi,
  subscribeSseWithBackoff,
  type InvitationItem,
  type ResourceShareItem,
  type ShareLinkItem,
} from '@/api/share'
import { resolveShareLinkStatus } from '@/lib/share-helpers'
import { fetchSpaces } from '@/stores/spaces'
import { EmptyState, ErrorState, PullRefresh, SkeletonList } from '@/components/common'

type SharedTab = 'received' | 'sent' | 'links'

const router = useRouter()
defineOptions({ name: 'TabShared' })

const activeTab = ref<SharedTab>('received')
const invitations = ref<InvitationItem[]>([])
const receivedShares = ref<ResourceShareItem[]>([])
const sentShares = ref<ResourceShareItem[]>([])
const shareLinks = ref<ShareLinkItem[]>([])
const loading = ref(true)
const loaded = ref(false)
const refreshing = ref(false)
const error = ref('')
const busyId = ref('')

let stopSse: (() => void) | null = null
let loadSeq = 0

const pendingInvitations = computed(() =>
  invitations.value.filter(i => i.status === 'PENDING' || !i.status),
)

async function loadAll() {
  const seq = ++loadSeq
  loading.value = !loaded.value
  error.value = ''
  try {
    const [invRes, withMe, byMe, links] = await Promise.all([
      mobileShareApi.receivedInvitations().catch(() => []),
      mobileShareApi.sharedWithMe(),
      mobileShareApi.sharedByMe(),
      mobileShareApi.listMyShareLinks(),
    ])
    if (seq !== loadSeq) return
    invitations.value = invRes
    receivedShares.value = withMe
    sentShares.value = byMe
    shareLinks.value = links
    loaded.value = true
  } catch (err) {
    if (seq !== loadSeq) return
    if (!loaded.value) error.value = normalizeErrorMessage(err, '加载共享中心失败')
    else if (refreshing.value) showToast(normalizeErrorMessage(err, '刷新共享中心失败'))
  } finally {
    if (seq === loadSeq) {
      loading.value = false
      refreshing.value = false
    }
  }
}

onActivated(() => {
  void loadAll()
  stopSse = subscribeSseWithBackoff('/api/v1/shares/events', () => {
    void loadAll()
    void fetchSpaces(true)
  })
})

function stopEvents() {
  stopSse?.()
  stopSse = null
}
onDeactivated(stopEvents)
onBeforeUnmount(stopEvents)

async function onRefresh() {
  refreshing.value = true
  await loadAll()
}

async function handleInvitation(item: InvitationItem, accept: boolean) {
  busyId.value = item.id
  try {
    if (accept) {
      await mobileShareApi.acceptInvitation(item.id)
      showToast('已接受共享邀请')
      await fetchSpaces(true)
    } else {
      await mobileShareApi.rejectInvitation(item.id)
      showToast('已拒绝邀请')
    }
    await loadAll()
  } catch (err) {
    showToast(normalizeErrorMessage(err, '处理邀请失败'))
  } finally {
    busyId.value = ''
  }
}

async function revokeShare(item: ResourceShareItem) {
  try {
    await showConfirmDialog({
      title: '撤销共享',
      message: `确定撤销对「${item.targetName}」的「${item.nodeName}」共享权限吗？`,
      confirmButtonText: '确认撤销',
      confirmButtonColor: 'var(--destructive)',
    })
  } catch {
    return
  }
  busyId.value = item.id
  try {
    await mobileShareApi.revokeResourceShare(item.id)
    showToast('已撤销共享')
    await loadAll()
  } catch (err) {
    showToast(normalizeErrorMessage(err, '撤销失败'))
  } finally {
    busyId.value = ''
  }
}

async function disableLink(item: ShareLinkItem) {
  try {
    await showConfirmDialog({
      title: '停用分享链接',
      message: `停用后「${item.nodeName}」的公开链接将立即失效，确定停用吗？`,
      confirmButtonText: '停用',
      confirmButtonColor: 'var(--destructive)',
    })
  } catch {
    return
  }
  busyId.value = item.id
  try {
    await mobileShareApi.disableShareLink(item.id)
    showToast('已停用该分享链接')
    await loadAll()
  } catch (err) {
    showToast(normalizeErrorMessage(err, '停用失败'))
  } finally {
    busyId.value = ''
  }
}

function linkStatusMeta(item: ShareLinkItem) {
  const st = resolveShareLinkStatus(item)
  switch (st) {
    case 'ACTIVE':
      return { text: '有效', cls: 'bg-emerald-500/10 text-emerald-600 dark:text-emerald-400', active: true }
    case 'DISABLED':
      return { text: '已停用', cls: 'bg-muted text-muted-foreground', active: false }
    case 'EXPIRED':
      return { text: '已过期', cls: 'bg-amber-500/10 text-amber-600 dark:text-amber-400', active: false }
    case 'LIMIT_REACHED':
      return { text: '已达上限', cls: 'bg-amber-500/10 text-amber-600 dark:text-amber-400', active: false }
  }
}
</script>

<template>
  <k-page class="ios-page flex-1 min-h-0 flex flex-col bg-background text-foreground">
    <header class="ios-shared-header sticky top-0 z-20 border-b border-border bg-background/95 backdrop-blur px-4 pt-3 pb-2.5 safe-top space-y-2.5">
      <h1 class="ios-large-title text-foreground">共享</h1>

      <!-- 三段式 Tab -->
      <div class="grid grid-cols-3 gap-1 rounded-xl bg-muted p-1">
        <button
          type="button"
          class="mobile-option-control rounded-lg text-xs font-medium transition-colors"
          :class="activeTab === 'received' ? 'bg-background text-foreground shadow-xs' : 'text-muted-foreground'"
          @click="activeTab = 'received'"
        >
          与我共享 ({{ receivedShares.length }})
        </button>
        <button
          type="button"
          class="mobile-option-control rounded-lg text-xs font-medium transition-colors"
          :class="activeTab === 'sent' ? 'bg-background text-foreground shadow-xs' : 'text-muted-foreground'"
          @click="activeTab = 'sent'"
        >
          我发起的 ({{ sentShares.length }})
        </button>
        <button
          type="button"
          class="mobile-option-control rounded-lg text-xs font-medium transition-colors"
          :class="activeTab === 'links' ? 'bg-background text-foreground shadow-xs' : 'text-muted-foreground'"
          @click="activeTab = 'links'"
        >
          分享链接 ({{ shareLinks.length }})
        </button>
      </div>
    </header>

    <!-- 待处理共享邀请提示条 -->
    <div
      v-if="pendingInvitations.length > 0"
      class="border-b border-primary/20 bg-primary/5 px-3.5 py-2.5 space-y-2"
    >
      <div class="flex items-center gap-1.5 text-xs font-medium text-primary">
        <Mail :size="14" />
        <span>有 {{ pendingInvitations.length }} 条待处理共享邀请</span>
      </div>
      <div
        v-for="inv in pendingInvitations"
        :key="inv.id"
        class="shared-card flex items-center justify-between gap-3"
      >
        <div class="min-w-0 flex-1">
          <p class="text-sm font-medium text-foreground truncate">
            {{ inv.inviterName }} 邀请你加入「{{ inv.targetType === 'SPACE' ? inv.spaceName : inv.nodeName }}」
          </p>
          <p class="text-[13px] text-muted-foreground mt-1">
            权限：{{ roleLabel(inv.role) }}
          </p>
        </div>
        <div class="flex items-center gap-1.5 shrink-0">
          <IosButton
            size="mini"
            round
            plain
            :disabled="busyId === inv.id"
            @click="handleInvitation(inv, false)"
          >
            <X :size="12" />
          </IosButton>
          <IosButton
            size="mini"
            round
            type="primary"
            :loading="busyId === inv.id"
            @click="handleInvitation(inv, true)"
          >
            <span class="inline-flex items-center gap-0.5">
              <Check :size="12" />
              <span>接受</span>
            </span>
          </IosButton>
        </div>
      </div>
    </div>

    <PullRefresh v-model="refreshing" @refresh="onRefresh">
      <SkeletonList v-if="loading" :count="5" />
      <ErrorState v-else-if="error" :message="error" @retry="loadAll" />

      <!-- Tab 1: 与我共享 -->
      <div v-else-if="activeTab === 'received'" class="px-3.5 py-2 pb-20">
        <EmptyState
          v-if="receivedShares.length === 0"
          title="暂无与我共享的文件"
          description="其他人向你共享的文件夹会显示在这里"
        />
        <div v-else class="space-y-2.5 pt-1">
          <button
            v-for="item in receivedShares"
            :key="item.id"
            type="button"
            class="shared-card w-full flex items-center gap-3 text-left active:bg-accent/50"
            @click="router.push(`/shared/received/${item.id}`)"
          >
            <span class="shared-card-icon text-primary">
              <Folder :size="20" />
            </span>
            <div class="flex-1 min-w-0">
              <p class="shared-card-title">{{ item.nodeName }}</p>
              <p class="shared-card-description truncate">
                来自 {{ item.ownerName }}
              </p>
            </div>
            <div class="shared-card-side">
              <span class="rounded-md bg-primary/10 px-1.5 py-0.5 text-xs font-medium text-primary">{{ roleLabel(item.permission) }}</span>
              <ChevronRight :size="18" class="text-muted-foreground/60" />
            </div>
          </button>
        </div>
      </div>

      <!-- Tab 2: 我发起的 -->
      <div v-else-if="activeTab === 'sent'" class="px-3.5 py-2 pb-20">
        <EmptyState
          v-if="sentShares.length === 0"
          title="暂未发起协作共享"
          description="可在文件列表的文件夹操作菜单中选择「共享给成员」"
        />
        <div v-else class="space-y-2.5 pt-1">
          <div
            v-for="item in sentShares"
            :key="item.id"
            class="shared-card flex items-center gap-3"
          >
            <span class="shared-card-icon text-sky-600 dark:text-sky-400">
              <Users :size="20" />
            </span>
            <div class="flex-1 min-w-0">
              <p class="shared-card-title">{{ item.nodeName }}</p>
              <p class="shared-card-description truncate">
                共享给 {{ item.targetName }}
              </p>
              <p class="mt-1 text-xs leading-[18px] text-muted-foreground">{{ formatDateTime(item.createdAt) }}</p>
            </div>
            <div class="shared-card-side">
              <span class="rounded-md bg-primary/10 px-1.5 py-0.5 text-xs font-medium text-primary">{{ roleLabel(item.permission) }}</span>
              <button
                type="button"
                class="shared-card-action text-destructive active:bg-destructive/10"
                aria-label="撤销共享"
                :disabled="busyId === item.id"
                @click="revokeShare(item)"
              >
                <Trash2 :size="16" />
                <span>撤销</span>
              </button>
            </div>
          </div>
        </div>
      </div>

      <!-- Tab 3: 分享链接 -->
      <div v-else class="px-3.5 py-2 pb-20">
        <EmptyState
          v-if="shareLinks.length === 0"
          title="暂无公开分享链接"
          description="在文件列表的更多菜单中点击「分享」即可生成链接与二维码"
        />
        <div v-else class="space-y-2.5 pt-1">
          <div
            v-for="link in shareLinks"
            :key="link.id"
            class="shared-card flex items-center gap-3"
          >
            <span class="shared-card-icon text-primary">
              <Link2 :size="20" />
            </span>
            <div class="min-w-0 flex-1">
              <p class="shared-card-title">{{ link.nodeName }}</p>
              <p class="shared-card-description truncate">
                {{ link.tokenPrefix }}… · {{ link.hasPassword ? '需提取码' : '免提取码' }}
              </p>
              <p class="shared-card-description tabular-nums">
                浏览 {{ link.viewCount }} · 下载 {{ link.downloadCount }}{{ link.maxDownloads ? `/${link.maxDownloads}` : '' }}
              </p>
            </div>
            <div class="shared-card-side">
              <span
                class="rounded-md px-1.5 py-0.5 text-xs font-medium"
                :class="linkStatusMeta(link).cls"
              >
                {{ linkStatusMeta(link).text }}
              </span>
              <button
                v-if="linkStatusMeta(link).active"
                type="button"
                class="shared-card-action text-destructive active:bg-destructive/10"
                :disabled="busyId === link.id"
                @click="disableLink(link)"
              >
                <Ban :size="16" />
                <span>停用</span>
              </button>
            </div>
          </div>
        </div>
      </div>
    </PullRefresh>
  </k-page>
</template>

<style scoped>
.shared-card {
  padding: 14px;
  border: 1px solid var(--border);
  border-radius: 16px;
  background-color: var(--card);
  transition: background-color 180ms ease;
}
.shared-card-icon {
  display: flex;
  align-items: center;
  justify-content: center;
  flex-shrink: 0;
  width: 36px;
  height: 36px;
  background: transparent;
}
.shared-card-title {
  min-width: 0;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
  color: var(--foreground);
  font-size: 15px;
  font-weight: 600;
  line-height: 21px;
}
.shared-card-description {
  margin-top: 4px;
  color: var(--muted-foreground);
  font-size: 13px;
  line-height: 18px;
}
.shared-card-action {
  position: relative;
  display: inline-flex;
  align-items: center;
  justify-content: center;
  flex-shrink: 0;
  gap: 4px;
  height: 32px;
  min-height: 32px;
  min-width: 44px;
  padding: 0 6px;
  border-radius: 8px;
  font-size: 13px;
  line-height: 18px;
  transition: background-color 180ms ease, opacity 180ms ease;
}
.shared-card-side {
  display: flex;
  flex-direction: column;
  align-items: center;
  justify-content: center;
  flex-shrink: 0;
  gap: 4px;
  min-width: 60px;
}
.shared-card-action::after {
  content: '';
  position: absolute;
  top: 50%;
  right: 0;
  left: 0;
  height: 44px;
  transform: translateY(-50%);
}
.shared-card-action:disabled {
  opacity: 0.45;
}
</style>
