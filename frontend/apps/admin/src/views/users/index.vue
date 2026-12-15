<script setup lang="ts">
import { onMounted, reactive, ref, watch } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import { HardDrive, KeyRound, LogOut, Plus, RefreshCw, Search } from '@lucide/vue'
import { formatBytes } from '@/utils/format'
import { Button } from '@repo/ui/button'
import { confirm } from '@repo/ui/confirm-dialog'
import { Dialog, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle } from '@repo/ui/dialog'
import { Input } from '@repo/ui/input'
import { toast } from '@repo/ui/toast'
import { request } from '@repo/session/request'
import { getAdminMe } from '@/router'
import { DataPagination } from '@repo/ui/pagination'

interface AdminUser {
  id: string
  displayName: string
  email?: string
  isAdmin?: boolean
  status: number
  registeredAt: string
  usedBytes?: number
  quotaBytes?: number
  customQuotaBytes?: number | null
}

const route = useRoute()
const router = useRouter()
const pageSize = ref(20)

function parsePage(raw: unknown): number {
  const num = Number(Array.isArray(raw) ? raw[0] : raw)
  return Number.isInteger(num) && num >= 1 ? num : 1
}

const page = ref(parsePage(route.query.page))
const query = ref('')
const statusFilter = ref<'all' | '1' | '0'>('all')
const users = ref<AdminUser[]>([])
const total = ref(0)
const myUserId = ref('')
const loading = ref(false)
const busyId = ref('')
const error = ref('')
let searchTimer: ReturnType<typeof setTimeout> | undefined

// 新建用户弹窗
const createOpen = ref(false)
const createBusy = ref(false)
const createForm = reactive({ email: '', displayName: '', password: '', quotaGb: '' })

// 调整配额弹窗
const quotaTarget = ref<AdminUser | null>(null)
const quotaInputGb = ref('')
const quotaBusy = ref(false)

// 重置密码弹窗
const resetTarget = ref<AdminUser | null>(null)
const resetPasswordVal = ref('')
const resetBusy = ref(false)

async function load() {
  loading.value = true
  error.value = ''
  try {
    const params: Record<string, unknown> = { page: page.value, pageSize: pageSize.value }
    if (query.value.trim()) params.query = query.value.trim()
    if (statusFilter.value !== 'all') params.status = Number(statusFilter.value)
    const countParams: Record<string, unknown> = {}
    if (query.value.trim()) countParams.query = query.value.trim()
    if (statusFilter.value !== 'all') countParams.status = Number(statusFilter.value)
    const [list, count] = await Promise.all([
      request.get<AdminUser[]>('/v1/admin/users', params),
      request.get<number>('/v1/admin/users/count', countParams),
    ])
    users.value = list
    total.value = Number(count || 0)
  } catch (e) {
    error.value = e instanceof Error ? e.message : '加载用户列表失败'
  } finally {
    loading.value = false
  }
}

async function submitCreateUser() {
  if (createBusy.value) return
  if (!createForm.email.trim() || createForm.password.length < 8) {
    toast.error('请填写有效邮箱和 8–32 位初始密码')
    return
  }
  createBusy.value = true
  try {
    const rawGb = String(createForm.quotaGb ?? '').trim()
    const quotaGb = rawGb === '' ? null : Math.max(0, Math.floor(Number(rawGb)))
    await request.post('/v1/admin/users', {
      email: createForm.email.trim(),
      displayName: createForm.displayName.trim() || undefined,
      password: createForm.password,
      quotaGb,
    })
    toast.success(`已创建用户 ${createForm.email.trim()}`)
    createOpen.value = false
    createForm.email = ''
    createForm.displayName = ''
    createForm.password = ''
    createForm.quotaGb = ''
    await load()
  } catch (e) {
    toast.error(e instanceof Error ? e.message : '创建用户失败')
  } finally {
    createBusy.value = false
  }
}

function openQuotaModal(user: AdminUser) {
  quotaTarget.value = user
  if (user.customQuotaBytes == null) {
    quotaInputGb.value = ''
  } else {
    quotaInputGb.value = String(Math.round(Number(user.customQuotaBytes) / (1024 ** 3)))
  }
}

async function submitQuota() {
  if (!quotaTarget.value || quotaBusy.value) return
  quotaBusy.value = true
  try {
    const raw = String(quotaInputGb.value ?? '').trim()
    const quotaGb = raw === '' ? null : Math.max(0, Math.floor(Number(raw)))
    await request.put(`/v1/admin/users/${quotaTarget.value.id}/quota`, { quotaGb })
    toast.success(`已更新「${quotaTarget.value.displayName}」的存储配额`)
    quotaTarget.value = null
    await load()
  } catch (e) {
    toast.error(e instanceof Error ? e.message : '更新配额失败')
  } finally {
    quotaBusy.value = false
  }
}

function openResetPassword(user: AdminUser) {
  resetTarget.value = user
  resetPasswordVal.value = ''
}

async function submitResetPassword() {
  if (!resetTarget.value || resetBusy.value) return
  if (resetPasswordVal.value.length < 8 || resetPasswordVal.value.length > 32) {
    toast.error('新密码长度须为 8–32 位')
    return
  }
  resetBusy.value = true
  try {
    await request.post(`/v1/admin/users/${resetTarget.value.id}/reset-password`, {
      newPassword: resetPasswordVal.value,
    })
    toast.success(`已重置「${resetTarget.value.displayName}」的密码并强制其下线`)
    resetTarget.value = null
    resetPasswordVal.value = ''
  } catch (e) {
    toast.error(e instanceof Error ? e.message : '重置密码失败')
  } finally {
    resetBusy.value = false
  }
}

async function forceLogout(user: AdminUser) {
  const ok = await confirm({
    title: '强制下线全部设备',
    description: `确定将用户「${user.displayName}」的所有在线设备强制下线并撤销其私密空间授权吗？`,
    confirmText: '确认强制下线',
    variant: 'destructive',
  })
  if (!ok) return
  busyId.value = user.id
  try {
    await request.post(`/v1/admin/users/${user.id}/force-logout`)
    toast.success(`已强制下线用户「${user.displayName}」的全部设备`)
  } catch (e) {
    toast.error(e instanceof Error ? e.message : '强制下线失败')
  } finally {
    busyId.value = ''
  }
}

async function updateStatus(user: AdminUser, value: number) {
  const disabling = value === 0
  const ok = await confirm({
    title: disabling ? '禁用账号' : '启用账号',
    description: disabling
      ? `确定禁用用户「${user.displayName}」吗？禁用后服务端将立即撤销其所有访问权限并强制下线。`
      : `确定重新启用用户「${user.displayName}」吗？`,
    confirmText: disabling ? '确认禁用' : '确认启用',
    variant: disabling ? 'destructive' : 'default',
  })
  if (!ok) return
  busyId.value = user.id
  error.value = ''
  try {
    await request.put(`/v1/admin/users/${user.id}/status`, { status: value })
    toast.success(disabling ? `已禁用用户「${user.displayName}」` : `已启用用户「${user.displayName}」`)
    await load()
  } catch (e) {
    const msg = e instanceof Error ? e.message : '保存失败'
    error.value = msg
    toast.error(msg)
  } finally {
    busyId.value = ''
  }
}

function goPage(next: number) {
  const safe = Math.max(1, next)
  const changed = safe !== page.value
  page.value = safe
  const targetQuery = safe === 1 ? undefined : String(safe)
  if (route.query.page !== targetQuery) {
    void router.replace({ query: { ...route.query, page: targetQuery } })
  } else if (changed) {
    void load()
  }
}

function changePageSize(nextSize: number) {
  pageSize.value = nextSize
  if (page.value !== 1 || route.query.page !== undefined) {
    page.value = 1
    void router.replace({ query: { ...route.query, page: undefined } })
  }
  void load()
}

watch(
  () => route.query.page,
  raw => {
    const parsed = parsePage(raw)
    if (parsed !== page.value) page.value = parsed
    void load()
  },
)

watch([query, statusFilter], () => {
  if (searchTimer) clearTimeout(searchTimer)
  searchTimer = setTimeout(() => {
    page.value = 1
    if (route.query.page !== undefined) {
      void router.replace({ query: { ...route.query, page: undefined } })
    } else {
      void load()
    }
  }, 250)
})

onMounted(async () => {
  try {
    const me = await getAdminMe()
    myUserId.value = me.id
  } catch { /* ignore */ }
  void load()
})
</script>

<template>
  <div class="space-y-6">
    <div class="flex flex-wrap items-center justify-between gap-3">
      <div>
        <h2 class="text-xl font-semibold">用户管理</h2>
        <p class="text-sm text-muted-foreground mt-1">支持创建账号、查看与分配个人空间配额、重置密码、强制下线及启用/禁用管理。</p>
      </div>
      <div class="flex items-center gap-2 shrink-0">
        <Button size="sm" @click="createOpen = true">
          <Plus class="size-4" /> 新建用户
        </Button>
        <Button variant="outline" size="sm" :disabled="loading" @click="load">
          <RefreshCw class="size-4" :class="{ 'animate-spin': loading }" />
          刷新列表
        </Button>
      </div>
    </div>

    <div class="flex flex-wrap items-center gap-2">
      <div class="relative min-w-[220px] flex-1 max-w-sm">
        <Search :size="15" class="pointer-events-none absolute left-3 top-1/2 -translate-y-1/2 text-muted-foreground" />
        <Input v-model="query" class="pl-9 h-9" placeholder="搜索昵称、邮箱或用户 ID…" />
      </div>
      <div class="inline-flex items-center gap-1 rounded-md border border-input p-0.5">
        <Button size="sm" class="h-7 px-2.5 text-xs" :variant="statusFilter === 'all' ? 'default' : 'ghost'" @click="statusFilter = 'all'">全部</Button>
        <Button size="sm" class="h-7 px-2.5 text-xs" :variant="statusFilter === '1' ? 'default' : 'ghost'" @click="statusFilter = '1'">正常</Button>
        <Button size="sm" class="h-7 px-2.5 text-xs" :variant="statusFilter === '0' ? 'default' : 'ghost'" @click="statusFilter = '0'">禁用</Button>
      </div>
      <span class="ml-auto text-xs text-muted-foreground">共 {{ total.toLocaleString() }} 位用户</span>
    </div>

    <p v-if="error" role="alert" class="rounded-lg border border-destructive/30 bg-destructive/10 px-4 py-3 text-sm text-destructive">
      {{ error }}
    </p>

    <section class="rounded-xl border border-border bg-card overflow-hidden">
      <div class="overflow-x-auto">
        <table class="w-full min-w-[960px] text-sm text-left">
          <thead class="text-muted-foreground bg-muted/50">
            <tr>
              <th class="px-4 py-3 font-medium whitespace-nowrap w-[240px]">用户</th>
              <th class="px-4 py-3 font-medium whitespace-nowrap w-[110px]">角色</th>
              <th class="px-4 py-3 font-medium whitespace-nowrap w-[190px]">已用 / 配额</th>
              <th class="px-4 py-3 font-medium whitespace-nowrap w-[90px]">状态</th>
              <th class="px-4 py-3 font-medium whitespace-nowrap w-[165px]">注册时间</th>
              <th class="px-4 py-3 font-medium text-right whitespace-nowrap w-[240px]">操作</th>
            </tr>
          </thead>
          <tbody>
            <tr v-if="loading && !users.length" class="border-t border-border">
              <td colspan="6" class="px-4 py-10 text-center text-muted-foreground">正在加载用户列表…</td>
            </tr>
            <tr v-else-if="!loading && users.length === 0" class="border-t border-border">
              <td colspan="6" class="px-4 py-10 text-center text-muted-foreground">未找到符合条件的用户记录</td>
            </tr>
            <tr v-for="user in users" :key="user.id" class="border-t border-border hover:bg-muted/20">
              <td class="px-4 py-3 max-w-[240px]">
                <div class="font-medium truncate" :title="user.displayName">{{ user.displayName }}</div>
                <div class="text-xs text-muted-foreground truncate" :title="user.email || `ID: ${user.id}`">{{ user.email || `ID: ${user.id}` }}</div>
              </td>
              <td class="px-4 py-3 whitespace-nowrap">
                <span
                  class="inline-flex items-center px-2 py-0.5 rounded-full text-xs font-medium whitespace-nowrap"
                  :class="user.isAdmin ? 'bg-primary/15 text-primary' : 'bg-muted text-muted-foreground'"
                >
                  {{ user.isAdmin ? '超级管理员' : '普通成员' }}
                </span>
              </td>
              <td class="px-4 py-3 text-xs tabular-nums whitespace-nowrap">
                <span class="font-medium text-foreground">{{ formatBytes(Number(user.usedBytes || 0)) }}</span>
                <span class="text-muted-foreground">
                  / {{ Number(user.quotaBytes || 0) > 0 ? formatBytes(Number(user.quotaBytes)) : '不限' }}
                </span>
                <span v-if="user.customQuotaBytes != null" class="ml-1 text-[11px] text-primary">(自定义)</span>
              </td>
              <td class="px-4 py-3 whitespace-nowrap">
                <span
                  class="inline-flex items-center px-2 py-0.5 rounded-full text-xs font-medium whitespace-nowrap"
                  :class="user.status === 1
                    ? 'bg-emerald-500/15 text-emerald-700 dark:text-emerald-300'
                    : 'bg-destructive/15 text-destructive'"
                >
                  {{ user.status === 1 ? '正常' : user.status === 0 ? '禁用' : '冻结' }}
                </span>
              </td>
              <td class="px-4 py-3 text-xs text-muted-foreground whitespace-nowrap tabular-nums">{{ new Date(user.registeredAt).toLocaleString('zh-CN') }}</td>
              <td class="px-4 py-3 text-right whitespace-nowrap">
                <div class="inline-flex items-center gap-1.5">
                  <Button variant="outline" size="sm" class="h-7 px-2 text-xs" @click="openQuotaModal(user)">
                    <HardDrive class="size-3" /> 配额
                  </Button>
                  <template v-if="!user.isAdmin && user.id !== myUserId">
                    <Button variant="outline" size="sm" class="h-7 px-2 text-xs" @click="openResetPassword(user)">
                      <KeyRound class="size-3" /> 重置密码
                    </Button>
                    <Button variant="outline" size="sm" class="h-7 px-2 text-xs" :disabled="busyId === user.id" @click="forceLogout(user)">
                      <LogOut class="size-3" /> 下线
                    </Button>
                    <Button
                      :variant="user.status === 1 ? 'outline' : 'default'"
                      size="sm"
                      class="h-7 px-2 text-xs"
                      :class="user.status === 1 ? 'text-destructive' : ''"
                      :disabled="busyId === user.id"
                      @click="updateStatus(user, user.status === 1 ? 0 : 1)"
                    >
                      {{ user.status === 1 ? '禁用' : '启用' }}
                    </Button>
                  </template>
                </div>
              </td>
            </tr>
          </tbody>
        </table>
      </div>
      <DataPagination
        :page="page"
        :page-size="pageSize"
        :total="total"
        :loading="loading"
        @update:page="goPage"
        @update:page-size="changePageSize"
      />
    </section>

    <!-- 新建用户弹窗 -->
    <Dialog :open="createOpen" @update:open="v => { createOpen = v }">
      <DialogContent>
        <DialogHeader>
          <DialogTitle>新建平台用户</DialogTitle>
          <DialogDescription>创建完成后将自动初始化该用户的个人默认空间，无需经过公开注册流程。</DialogDescription>
        </DialogHeader>
        <form class="space-y-3" @submit.prevent="submitCreateUser">
          <label class="block space-y-1 text-sm">
            <span>登录邮箱</span>
            <Input v-model="createForm.email" type="email" placeholder="user@example.com" required :disabled="createBusy" />
          </label>
          <label class="block space-y-1 text-sm">
            <span>显示昵称（可选）</span>
            <Input v-model="createForm.displayName" maxlength="60" placeholder="留空默认取邮箱前缀" :disabled="createBusy" />
          </label>
          <label class="block space-y-1 text-sm">
            <span>初始密码（8–32 位）</span>
            <Input v-model="createForm.password" type="password" minlength="8" maxlength="32" placeholder="请输入 8–32 位密码" required :disabled="createBusy" />
          </label>
          <label class="block space-y-1 text-sm">
            <span>空间配额 GB（留空遵循系统默认，0 为不限）</span>
            <Input v-model="createForm.quotaGb" type="number" min="0" max="102400" placeholder="留空使用全局默认配额" :disabled="createBusy" />
          </label>
          <DialogFooter>
            <Button type="button" variant="outline" :disabled="createBusy" @click="createOpen = false">取消</Button>
            <Button type="submit" :disabled="createBusy">{{ createBusy ? '创建中…' : '确认创建' }}</Button>
          </DialogFooter>
        </form>
      </DialogContent>
    </Dialog>

    <!-- 调整配额弹窗 -->
    <Dialog :open="!!quotaTarget" @update:open="v => { if (!v) quotaTarget = null }">
      <DialogContent>
        <DialogHeader>
          <DialogTitle>调整空间配额</DialogTitle>
          <DialogDescription>为用户「{{ quotaTarget?.displayName }}」设置独立空间容量上限。</DialogDescription>
        </DialogHeader>
        <form class="space-y-3" @submit.prevent="submitQuota">
          <label class="block space-y-1 text-sm">
            <span>容量上限（GB，留空恢复遵循系统默认，填 0 表示不限）</span>
            <Input v-model="quotaInputGb" type="number" min="0" max="102400" placeholder="例如 200（留空恢复默认）" :disabled="quotaBusy" />
          </label>
          <DialogFooter>
            <Button type="button" variant="outline" :disabled="quotaBusy" @click="quotaTarget = null">取消</Button>
            <Button type="submit" :disabled="quotaBusy">{{ quotaBusy ? '保存中…' : '保存配额' }}</Button>
          </DialogFooter>
        </form>
      </DialogContent>
    </Dialog>

    <!-- 重置密码弹窗 -->
    <Dialog :open="!!resetTarget" @update:open="v => { if (!v) resetTarget = null }">
      <DialogContent>
        <DialogHeader>
          <DialogTitle>重置用户密码</DialogTitle>
          <DialogDescription>重置「{{ resetTarget?.displayName }}」的登录密码后，该用户所有已登录设备将自动退出登录。</DialogDescription>
        </DialogHeader>
        <form class="space-y-3" @submit.prevent="submitResetPassword">
          <label class="block space-y-1 text-sm">
            <span>新登录密码（8–32 位）</span>
            <Input v-model="resetPasswordVal" type="password" minlength="8" maxlength="32" placeholder="请输入 8–32 位新密码" required :disabled="resetBusy" />
          </label>
          <DialogFooter>
            <Button type="button" variant="outline" :disabled="resetBusy" @click="resetTarget = null">取消</Button>
            <Button type="submit" variant="destructive" :disabled="resetBusy">{{ resetBusy ? '提交中…' : '确认重置并下线' }}</Button>
          </DialogFooter>
        </form>
      </DialogContent>
    </Dialog>
  </div>
</template>
