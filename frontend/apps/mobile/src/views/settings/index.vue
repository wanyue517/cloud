<script setup lang="ts">
import { Activity, ChevronRight, FileSliders, HardDrive, Palette, ShieldCheck, UserRound, Wifi } from '@lucide/vue'
import IosCell from '@/components/ios/IosCell.vue'
import IosCellGroup from '@/components/ios/IosCellGroup.vue'
import { MobileShell } from '@/components/common'
import { userState } from '@/stores/user'
import { mobileCapabilities } from '@/native'

const preferences = [
  { title: '主题与外观', label: '颜色模式、强调色与显示密度', to: '/settings/appearance', icon: Palette },
  { title: '文件与版本偏好', label: '默认视图、排序与历史版本', to: '/settings/files', icon: FileSliders },
  { title: '网络与流量', label: '上传保护与媒体预加载', to: '/settings/network', icon: Wifi },
  { title: '存储与缓存', label: '管理本机缓存，云端文件不受影响', to: '/settings/cache', icon: HardDrive },
]
</script>

<template>
  <MobileShell title="设置" fallback-path="/me" padded>
    <div class="space-y-5 pb-6">
      <p class="m-page-description">让云盘更合你的习惯。</p>
      <IosCellGroup inset class="!mx-0 !my-0">
        <IosCell title="个人资料" label="昵称与头像" is-link to="/settings/profile"><template #icon><UserRound :size="20" class="text-primary" /></template></IosCell>
        <IosCell title="账户与安全" label="密码、登录设备与隐私保护" is-link to="/settings/security"><template #icon><ShieldCheck :size="20" class="text-emerald-600 dark:text-emerald-400" /></template></IosCell>
      </IosCellGroup>
      <h2 class="m-section-title">使用偏好</h2>
      <IosCellGroup inset class="!mx-0 !my-0">
        <IosCell v-for="item in preferences" :key="item.to" :title="item.title" :label="item.label" is-link :to="item.to"><template #icon><component :is="item.icon" :size="20" class="text-primary" /></template></IosCell>
      </IosCellGroup>
      <IosCellGroup v-if="userState.profile?.admin" inset class="!mx-0 !my-0">
        <IosCell title="系统概览" label="查看云端运行状态" is-link to="/admin-overview"><template #icon><Activity :size="20" class="text-primary" /></template></IosCell>
      </IosCellGroup>
      <RouterLink v-if="mobileCapabilities.photoAutoBackup" to="/settings/photo-backup" class="m-panel flex items-center justify-between gap-3 text-sm"><span>照片备份设置</span><ChevronRight :size="18" class="text-muted-foreground" /></RouterLink>
    </div>
  </MobileShell>
</template>
