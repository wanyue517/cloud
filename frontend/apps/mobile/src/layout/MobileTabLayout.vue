<script setup lang="ts">
import { computed, watch } from 'vue'
import { useRoute, useRouter } from 'vue-router'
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
    await router.push(target)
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
    <nav v-show="!mobileUi.tabBarHidden" class="ios-tabbar" aria-label="主导航">
      <button v-for="tab in tabs" :key="tab.name" type="button" class="ios-tab-item"
        :aria-current="route.meta.tab === tab.name ? 'page' : undefined" @click="selectTab(tab.name)">
        <span class="relative inline-flex">
          <component :is="tab.icon" :size="22" :stroke-width="route.meta.tab === tab.name ? 2.2 : 1.7" />
          <span v-if="tab.name === 'me' && meBadge" class="ios-badge">{{ meBadge }}</span>
        </span>
        <span class="ios-tab-label">{{ tab.label }}</span>
      </button>
    </nav>
  </div>
</template>
