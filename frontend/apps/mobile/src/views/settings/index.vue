<script setup lang="ts">
import { computed } from 'vue'
import { Activity, FileSliders, HardDrive, Server, ShieldCheck, Wifi } from '@lucide/vue'
import IosCell from '@/components/ios/IosCell.vue'
import IosCellGroup from '@/components/ios/IosCellGroup.vue'
import { MobileShell } from '@/components/common'
import { userState } from '@/stores/user'
import { mobileCapabilities } from '@/native'

// 「我的」页只放高频入口（资料卡、主题与外观、照片备份等），这里只收纳低频设置，两边不重复。
const preferences = [
  { title: '文件与版本偏好', label: '默认视图、排序与历史版本', to: '/settings/files', icon: FileSliders, iconClass: 'text-blue-500' },
  { title: '网络与流量', label: '上传保护与媒体预加载', to: '/settings/network', icon: Wifi, iconClass: 'text-sky-500' },
  { title: '存储与缓存', label: '管理本机缓存，云端文件不受影响', to: '/settings/cache', icon: HardDrive, iconClass: 'text-amber-500' },
]

const showSystem = computed(() => mobileCapabilities.isNative || Boolean(userState.profile?.admin))
</script>

<template>
  <MobileShell title="更多设置" fallback-path="/me">
    <div class="flex flex-col gap-6 px-4 pt-3 pb-10">
      <section class="m-menu-section">
        <h2 class="m-section-title">账号与安全</h2>
        <IosCellGroup inset class="me-menu-group">
          <IosCell title="账户与安全" label="密码、登录设备与隐私保护" is-link to="/settings/security"><template #icon><ShieldCheck :size="20" class="text-emerald-600 dark:text-emerald-400" /></template></IosCell>
        </IosCellGroup>
      </section>

      <section class="m-menu-section">
        <h2 class="m-section-title">文件与传输</h2>
        <IosCellGroup inset class="me-menu-group">
          <IosCell v-for="item in preferences" :key="item.to" :title="item.title" :label="item.label" is-link :to="item.to"><template #icon><component :is="item.icon" :size="20" :class="item.iconClass" /></template></IosCell>
        </IosCellGroup>
      </section>

      <section v-if="showSystem" class="m-menu-section">
        <h2 class="m-section-title">系统与服务</h2>
        <IosCellGroup inset class="me-menu-group">
          <IosCell v-if="mobileCapabilities.isNative" title="服务器地址" label="切换或检查当前连接的服务器" is-link to="/settings/server"><template #icon><Server :size="20" class="text-slate-600 dark:text-slate-400" /></template></IosCell>
          <IosCell v-if="userState.profile?.admin" title="系统概览" label="查看云端运行状态" is-link to="/admin-overview"><template #icon><Activity :size="20" class="text-violet-500" /></template></IosCell>
        </IosCellGroup>
      </section>
    </div>
  </MobileShell>
</template>
