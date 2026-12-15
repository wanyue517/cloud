<script setup lang="ts">
import { onMounted, ref } from 'vue'
import { RouterLink } from 'vue-router'
import { RefreshCw } from '@lucide/vue'
import { Button } from '@repo/ui/button'
import { Skeleton } from '@repo/ui/skeleton'
import { request } from '@repo/session/request'
import { ADMIN_NAV_ITEMS } from '@/layout/navigation'

const stats = ref<Record<string, number>>({})
const loading = ref(true)
const error = ref('')

const metrics = [
  { key: 'users', label: '注册用户' },
  { key: 'spaces', label: '存储空间' },
  { key: 'files', label: '文件总数' },
  { key: 'bytes', label: '物理存储占用' },
] as const

function formatBytes(bytes: number) {
  if (!bytes) return '0 B'
  const units = ['B', 'KB', 'MB', 'GB', 'TB']
  const index = Math.min(units.length - 1, Math.floor(Math.log(bytes) / Math.log(1024)))
  return `${(bytes / 1024 ** index).toFixed(index ? 1 : 0)} ${units[index]}`
}

async function load() {
  loading.value = true
  error.value = ''
  try {
    stats.value = await request.get<Record<string, number>>('/v1/admin/stats')
  } catch (e) {
    error.value = e instanceof Error ? e.message : '加载统计失败'
  } finally {
    loading.value = false
  }
}

onMounted(() => {
  void load()
})
</script>

<template>
  <div class="space-y-6">
    <div class="flex flex-wrap items-center justify-between gap-3">
      <div>
        <h2 class="text-xl font-semibold">系统概览</h2>
        <p class="text-sm text-muted-foreground mt-1">实时汇总当前实例的用户、空间、文件与物理存储占用情况。</p>
      </div>
      <Button variant="outline" size="sm" :disabled="loading" @click="load">
        <RefreshCw class="size-4" :class="{ 'animate-spin': loading }" />
        刷新数据
      </Button>
    </div>

    <p v-if="error" role="alert" class="rounded-lg border border-destructive/30 bg-destructive/10 px-4 py-3 text-sm text-destructive">
      {{ error }}
    </p>

    <div class="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-4 gap-4">
      <section v-for="metric in metrics" :key="metric.key" class="rounded-xl border border-border bg-card p-5">
        <p class="text-sm text-muted-foreground">{{ metric.label }}</p>
        <Skeleton v-if="loading && !Object.keys(stats).length" class="mt-3 h-9 w-28" />
        <template v-else>
          <p class="text-3xl font-semibold mt-3 tabular-nums">
            {{ metric.key === 'bytes' ? formatBytes(stats.bytes || 0) : (stats[metric.key] || 0).toLocaleString() }}
          </p>
          <p v-if="metric.key === 'bytes'" class="text-xs text-muted-foreground mt-2 tabular-nums">
            精确 {{ (stats.bytes || 0).toLocaleString() }} B
          </p>
        </template>
      </section>
    </div>

    <div class="grid grid-cols-1 sm:grid-cols-3 gap-4">
      <RouterLink to="/logs" class="rounded-xl border border-border bg-card p-4 hover:bg-muted/40 transition-colors">
        <p class="text-xs text-muted-foreground">待处理异常上报</p>
        <p class="text-2xl font-semibold mt-1.5 tabular-nums" :class="(stats.unresolvedErrors || 0) > 0 ? 'text-destructive' : ''">
          {{ (stats.unresolvedErrors || 0).toLocaleString() }}
        </p>
      </RouterLink>
      <RouterLink to="/tasks" class="rounded-xl border border-border bg-card p-4 hover:bg-muted/40 transition-colors">
        <p class="text-xs text-muted-foreground">进行中上传会话</p>
        <p class="text-2xl font-semibold mt-1.5 tabular-nums text-primary">
          {{ (stats.activeUploads || 0).toLocaleString() }}
        </p>
      </RouterLink>
      <RouterLink to="/tasks" class="rounded-xl border border-border bg-card p-4 hover:bg-muted/40 transition-colors">
        <p class="text-xs text-muted-foreground">死信队列任务</p>
        <p class="text-2xl font-semibold mt-1.5 tabular-nums" :class="(stats.deadLetterJobs || 0) > 0 ? 'text-destructive' : ''">
          {{ (stats.deadLetterJobs || 0).toLocaleString() }}
        </p>
      </RouterLink>
    </div>

    <section class="rounded-xl border border-border bg-card p-5 space-y-4">
      <div class="flex items-center justify-between gap-2">
        <h3 class="font-semibold text-base">快捷入口</h3>
      </div>
      <div class="grid grid-cols-1 md:grid-cols-2 lg:grid-cols-3 gap-3">
        <RouterLink
          v-for="item in ADMIN_NAV_ITEMS.filter(n => n.name !== 'admin-dashboard')"
          :key="item.name"
          :to="item.to"
          class="rounded-lg border border-border p-4 hover:bg-muted/60 transition-colors flex flex-col gap-1.5"
        >
          <span class="font-medium text-sm">{{ item.label }}</span>
          <p class="text-xs text-muted-foreground leading-relaxed">{{ item.description }}</p>
        </RouterLink>
      </div>
    </section>
  </div>
</template>
