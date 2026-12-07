<script setup lang="ts">
import { computed, onMounted, ref } from 'vue'
import { Megaphone, RefreshCw, Send } from '@lucide/vue'
import { Button } from '@repo/ui/button'
import { confirm } from '@repo/ui/confirm-dialog'
import { Input } from '@repo/ui/input'
import { Select } from '@repo/ui/select'
import { Textarea } from '@repo/ui/textarea'
import { toast } from '@repo/ui/toast'
import { request } from '@repo/session/request'
import AdminPagination from '@/components/AdminPagination.vue'

interface AdminMessageRecord {
  id: string
  scope: string
  category: string
  title: string
  content: string
  actionUrl: string
  recipientCount: number
  readCount: number
  createdAt: string
}

const loading = ref(true)
const publishing = ref(false)
const error = ref('')
const notice = ref('')
const records = ref<AdminMessageRecord[]>([])
const page = ref(1)
const pageSize = ref(10)
const pagedRecords = computed(() => {
  const start = (page.value - 1) * pageSize.value
  return records.value.slice(start, start + pageSize.value)
})

const scope = ref<'ALL' | 'DIRECT'>('ALL')
const target = ref('')
const title = ref('')
const content = ref('')
const actionUrl = ref('/app')

async function load() {
  loading.value = true
  error.value = ''
  try {
    records.value = await request.get<AdminMessageRecord[]>('/v1/admin/messages')
  } catch (e) {
    error.value = e instanceof Error ? e.message : '加载消息列表失败'
  } finally {
    loading.value = false
  }
}

async function publish() {
  if (!title.value.trim()) return
  if (scope.value === 'DIRECT' && !target.value.trim()) {
    toast.error('请输入目标用户的邮箱或 ID')
    return
  }
  if (scope.value === 'ALL') {
    const ok = await confirm({
      title: '确认发布全员广播',
      description: `消息「${title.value.trim()}」将立即推送给全站所有用户且发布后不可撤回，确定发布吗？`,
      confirmText: '确认发布',
      variant: 'destructive',
    })
    if (!ok) return
  }
  publishing.value = true
  error.value = ''
  notice.value = ''
  try {
    await request.post('/v1/admin/messages', {
      scope: scope.value,
      target: scope.value === 'DIRECT' ? target.value.trim() : undefined,
      title: title.value.trim(),
      content: content.value.trim(),
      actionUrl: actionUrl.value.trim(),
    })
    title.value = ''
    content.value = ''
    target.value = ''
    toast.success('系统消息已发布并推送给在线用户')
    await load()
  } catch (e) {
    const msg = e instanceof Error ? e.message : '发布消息失败'
    error.value = msg
    toast.error(msg)
  } finally {
    publishing.value = false
  }
}

onMounted(() => { void load() })
</script>

<template>
  <div class="space-y-6">
    <header class="flex flex-wrap items-center justify-between gap-3">
      <div>
        <h1 class="text-xl font-semibold flex items-center gap-2"><Megaphone :size="20" /> 系统消息管理</h1>
        <p class="text-xs text-muted-foreground">向全员或指定用户发布系统公告与通知，支持已读统计。</p>
      </div>
      <Button variant="outline" size="sm" :disabled="loading" @click="load"><RefreshCw :size="14" /> 刷新</Button>
    </header>

    <p v-if="error" role="alert" class="rounded-md bg-destructive/10 px-3 py-2 text-xs text-destructive">{{ error }}</p>
    <p v-if="notice" role="status" class="rounded-md bg-primary/10 px-3 py-2 text-xs text-primary">{{ notice }}</p>

    <form class="space-y-3 rounded-xl border border-border bg-card p-5" @submit.prevent="publish">
      <h2 class="text-sm font-semibold">发布新消息</h2>
      <div class="grid gap-3 md:grid-cols-2">
        <div class="block space-y-1 text-xs">
          <span>发送范围</span>
          <Select
            :model-value="scope"
            aria-label="发送范围"
            :options="[
              { value: 'ALL', label: '全员广播' },
              { value: 'DIRECT', label: '定向用户' },
            ]"
            @update:model-value="v => { scope = v as 'ALL' | 'DIRECT' }"
          />
        </div>
        <label v-if="scope === 'DIRECT'" class="block space-y-1 text-xs">
          <span>目标用户（邮箱或 ID）</span>
          <Input v-model="target" placeholder="请输入接收人邮箱或用户 ID" />
        </label>
        <label class="block space-y-1 text-xs">
          <span>消息标题</span>
          <Input v-model="title" placeholder="请输入通知标题" />
        </label>
        <label class="block space-y-1 text-xs">
          <span>点击跳转路径（可选）</span>
          <Input v-model="actionUrl" placeholder="可选，点击通知后跳转的站内路径" />
        </label>
      </div>
      <label class="block space-y-1 text-xs">
        <span>消息正文</span>
        <Textarea v-model="content" rows="3" placeholder="输入通知详情…" />
      </label>
      <Button type="submit" size="sm" :disabled="publishing || !title.trim()">
        <Send :size="14" /> {{ publishing ? '正在发布…' : '立即发布' }}
      </Button>
    </form>

    <section class="rounded-xl border border-border bg-card overflow-hidden">
      <div class="border-b border-border px-5 py-3 text-sm font-semibold">已发布消息记录 ({{ records.length }})</div>
      <div class="overflow-x-auto">
        <table class="w-full min-w-[760px] text-sm text-left">
          <thead class="text-muted-foreground bg-muted/50">
            <tr>
              <th class="px-4 py-2.5 font-medium whitespace-nowrap w-[220px]">标题</th>
              <th class="px-4 py-2.5 font-medium whitespace-nowrap">正文内容</th>
              <th class="px-4 py-2.5 font-medium whitespace-nowrap w-[100px]">范围</th>
              <th class="px-4 py-2.5 font-medium whitespace-nowrap w-[130px]">已读 / 触达</th>
              <th class="px-4 py-2.5 font-medium whitespace-nowrap w-[170px]">发布时间</th>
            </tr>
          </thead>
          <tbody>
            <tr v-if="loading && !records.length" class="border-t border-border">
              <td colspan="5" class="px-4 py-8 text-center text-xs text-muted-foreground">正在加载…</td>
            </tr>
            <tr v-else-if="!records.length" class="border-t border-border">
              <td colspan="5" class="px-4 py-8 text-center text-xs text-muted-foreground">暂无已发布系统消息</td>
            </tr>
            <tr v-for="r in pagedRecords" :key="r.id" class="border-t border-border hover:bg-muted/20">
              <td class="px-4 py-3 font-medium max-w-[220px]">
                <span class="block truncate" :title="r.title">{{ r.title }}</span>
              </td>
              <td class="px-4 py-3 text-xs text-muted-foreground max-w-[320px]">
                <span class="block truncate" :title="r.content || ''">{{ r.content || '—' }}</span>
              </td>
              <td class="px-4 py-3 whitespace-nowrap">
                <span class="px-2 py-0.5 rounded-full text-xs bg-muted">
                  {{ r.scope === 'ALL' ? '全员' : '定向' }}
                </span>
              </td>
              <td class="px-4 py-3 text-xs text-muted-foreground whitespace-nowrap tabular-nums">
                {{ r.readCount }} / {{ r.recipientCount }}
              </td>
              <td class="px-4 py-3 text-xs text-muted-foreground whitespace-nowrap tabular-nums">
                {{ new Date(r.createdAt).toLocaleString('zh-CN') }}
              </td>
            </tr>
          </tbody>
        </table>
      </div>
      <AdminPagination
        :page="page"
        :page-size="pageSize"
        :total="records.length"
        :loading="loading"
        @update:page="p => { page = p }"
        @update:page-size="s => { pageSize = s; page = 1 }"
      />
    </section>
  </div>
</template>
