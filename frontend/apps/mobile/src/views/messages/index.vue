<script setup lang="ts">
import { onMounted, ref } from 'vue'
import { useRouter } from 'vue-router'
import { ArrowUpRight, Bell, CheckCheck } from '@lucide/vue'
import { formatRelativeTime } from '@repo/drive-core/format'
import type { MessageItem } from '@/api/share'
import { mapMessageActionUrlToMobile } from '@/lib/private-vault'
import {
  markAllMessagesAsRead,
  markMessageAsRead,
  messagesState,
  refreshMessages,
} from '@/stores/messages'
import { BottomSheet, DirectoryLoading, EmptyState, ErrorState, MobileShell, PullRefresh } from '@/components/common'

const router = useRouter()
const refreshing = ref(false)
const selectedMessage = ref<MessageItem | null>(null)
const messageOpen = ref(false)

onMounted(() => {
  void refreshMessages(false)
})

async function onRefresh() {
  refreshing.value = true
  await refreshMessages(true)
  refreshing.value = false
}

async function openMessage(msg: MessageItem) {
  const target = mapMessageActionUrlToMobile(msg.actionUrl)
  void markMessageAsRead(msg.id)
  if (target && /^https?:\/\//i.test(target)) {
    window.open(target, '_blank', 'noopener,noreferrer')
    return
  }
  if (target && router.resolve(target).name !== 'mobile-catch-all') {
    void router.push(target)
    return
  }
  selectedMessage.value = msg
  messageOpen.value = true
}
</script>

<template>
  <MobileShell title="消息中心" back-to="/home">
    <template #right>
      <button
        v-if="messagesState.unreadCount > 0"
        type="button"
        class="inline-flex items-center gap-1 rounded-lg px-2 py-1 text-xs font-medium text-primary active:bg-accent"
        @click="markAllMessagesAsRead"
      >
        <CheckCheck :size="14" />
        <span>全部已读</span>
      </button>
    </template>

    <PullRefresh v-model="refreshing" @refresh="onRefresh">
      <DirectoryLoading v-if="messagesState.loading && messagesState.items.length === 0" label="正在加载消息" />
      <ErrorState
        v-else-if="messagesState.error"
        :message="messagesState.error"
        @retry="refreshMessages(false)"
      />
      <EmptyState
        v-else-if="messagesState.items.length === 0"
        title="暂无站内消息"
        description="共享邀请、系统公告与协作提醒会实时推送到这里"
      />

      <div v-else class="m-record-list m-page pt-3 pb-16">
        <button
          v-for="msg in messagesState.items"
          :key="msg.id"
          type="button"
          class="m-record flex items-start gap-3 active:bg-accent/40"
          @click="openMessage(msg)"
        >
          <span
            class="relative flex h-9 w-9 items-center justify-center rounded-xl shrink-0 mt-0.5"
            :class="msg.read ? 'bg-muted text-muted-foreground' : 'bg-primary/10 text-primary'"
          >
            <Bell :size="17" />
            <span
              v-if="!msg.read"
              class="absolute -top-0.5 -right-0.5 h-2.5 w-2.5 rounded-full bg-destructive ring-2 ring-background"
            />
          </span>

          <div class="flex-1 min-w-0 space-y-1">
            <div class="flex items-center justify-between gap-2">
              <p
                class="text-sm truncate"
                :class="msg.read ? 'font-normal text-foreground' : 'font-semibold text-foreground'"
              >
                {{ msg.title }}
              </p>
              <span class="text-xs text-muted-foreground shrink-0">
                {{ formatRelativeTime(msg.createdAt) }}
              </span>
            </div>
            <p class="text-xs leading-relaxed text-muted-foreground whitespace-normal break-words">
              {{ msg.content }}
            </p>
            <span v-if="msg.actionUrl" class="inline-flex items-center gap-1 text-xs text-primary">查看详情 <ArrowUpRight :size="12" /></span>
          </div>
        </button>
      </div>
    </PullRefresh>
    <BottomSheet v-model:open="messageOpen" title="消息详情">
      <article v-if="selectedMessage" class="space-y-3 pb-4">
        <h2 class="text-lg font-semibold break-words">{{ selectedMessage.title }}</h2>
        <p class="text-xs text-muted-foreground">{{ formatRelativeTime(selectedMessage.createdAt) }}</p>
        <p class="whitespace-pre-wrap break-words text-sm leading-relaxed">{{ selectedMessage.content }}</p>
      </article>
    </BottomSheet>
  </MobileShell>
</template>
