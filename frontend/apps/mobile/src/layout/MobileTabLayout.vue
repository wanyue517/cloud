<script setup lang="ts">
import { computed, watch } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import { kIcon, kTabbar, kTabbarLink, kToolbarPane } from 'konsta/vue'
import { Folder, Home, Share2, User } from '@lucide/vue'
import { mobileUi } from '@/stores/mobile-ui'
import { navigation } from '@/router/navigation'
const route = useRoute()
defineOptions({ name: 'MobileTabLayout' })
const router = useRouter()
const tabs = [
  { name: 'home', label: '首页', icon: Home },
  { name: 'files', label: '文件', icon: Folder },
  { name: 'shared', label: '共享', icon: Share2 },
  { name: 'me', label: '我的', icon: User },
]
const meBadge = computed(() => Math.min(99, mobileUi.unreadMessageCount + mobileUi.activeUploadCount))
const lastTabPaths = new Map<string, string>()
watch(() => route.fullPath, () => {
  const tab = route.meta.tab
  if (typeof tab === 'string' && !route.query.preview && (tab === 'files' || route.path === `/${tab}`)) {
    lastTabPaths.set(tab, route.fullPath)
  }
}, { immediate: true })
async function selectTab(name: string) {
  const target = lastTabPaths.get(name) || `/${name}`
  if (route.fullPath === target) return
  navigation.instant = true
  try {
    // 底部一级标签切换使用 replace，避免历史栈跨标签页回退到首页；
    // 若切回文件标签页时恢复的是子文件夹，先放入空间根路径再 push 子文件夹，确保 iOS 左滑返回可正常回到上一级文件夹。
    const folderMatch = name === 'files' ? target.match(/^\/files\/(\d+)\/folders\/\d+/) : null
    if (folderMatch) {
      await router.replace(`/files/${folderMatch[1]}`)
      await router.push(target)
    } else {
      await router.replace(target)
    }
  } finally {
    navigation.instant = false
  }
}
</script>
<template>
  <div
    class="ios-tab-layout min-h-dvh flex flex-col bg-background text-foreground"
    :class="{ 'ios-tabs-hidden': mobileUi.tabBarHidden }"
  >
    <div class="ios-tab-content relative flex-1 min-h-0 flex flex-col">
      <RouterView v-slot="{ Component }">
          <KeepAlive :include="['TabHome', 'TabFiles', 'TabShared', 'TabMe']" :max="4">
            <component :is="Component" :key="route.meta.tab === 'files' ? 'files' : route.name" />
          </KeepAlive>
      </RouterView>
    </div>
    <k-tabbar
      v-show="!mobileUi.tabBarHidden"
      component="nav"
      labels
      icons
      class="ios-tabbar !fixed bottom-0 left-0 right-0 !z-30"
      :colors="{ bgIos: 'bg-gradient-to-t from-background/85 to-transparent dark:from-background/70' }"
      aria-label="主导航"
    >
      <k-toolbar-pane class="max-w-[480px]">
        <k-tabbar-link
          v-for="tab in tabs"
          :key="tab.name"
          component="button"
          :active="route.meta.tab === tab.name"
          :label="tab.label"
          :link-props="{ type: 'button', 'aria-current': route.meta.tab === tab.name ? 'page' : undefined }"
          @click="selectTab(tab.name)"
        >
          <template #icon>
            <k-icon
              :badge="tab.name === 'me' && meBadge ? meBadge : undefined"
              :badge-colors="{ bg: 'bg-[#ff3b30]' }"
            >
              <template #ios>
                <component :is="tab.icon" :size="22" :stroke-width="route.meta.tab === tab.name ? 2.2 : 1.7" />
              </template>
            </k-icon>
          </template>
        </k-tabbar-link>
      </k-toolbar-pane>
    </k-tabbar>
  </div>
</template>
