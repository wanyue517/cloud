import { createRouter, createWebHistory, type RouteRecordRaw } from 'vue-router'
import { getAccessToken } from '@repo/session/auth'
import { request } from '@repo/session/request'
import { adminAccess } from '@repo/session/navigation'

export interface AdminMeProfile {
  id: string
  admin: boolean
  displayName?: string
  avatarUrl?: string
}

const ME_CACHE_TTL_MS = 60_000
let cachedToken = ''
let cachedMe: AdminMeProfile | null = null
let cachedAt = 0
let inflightMe: Promise<AdminMeProfile> | null = null

export function clearAdminMeCache() {
  cachedToken = ''
  cachedMe = null
  cachedAt = 0
  inflightMe = null
}

export async function getAdminMe(force = false): Promise<AdminMeProfile> {
  const token = getAccessToken() || ''
  if (!token) {
    clearAdminMeCache()
    return request.get<AdminMeProfile>('/v1/me')
  }
  const now = Date.now()
  if (!force && cachedMe && cachedToken === token && now - cachedAt < ME_CACHE_TTL_MS) {
    return cachedMe
  }
  if (!force && inflightMe && cachedToken === token) {
    return inflightMe
  }
  cachedToken = token
  const task = request.get<AdminMeProfile>('/v1/me').then(me => {
    if (cachedToken === token) {
      cachedMe = me
      cachedAt = Date.now()
    }
    return me
  }).catch(err => {
    if (cachedToken === token) clearAdminMeCache()
    throw err
  }).finally(() => {
    if (inflightMe === task) inflightMe = null
  })
  inflightMe = task
  return task
}

const routes: RouteRecordRaw[] = [
  {
    path: '/',
    component: () => import('@/layout/AdminLayout.vue'),
    children: [
      { path: '', name: 'admin-dashboard', component: () => import('@/views/dashboard/index.vue') },
      { path: 'users', name: 'admin-users', component: () => import('@/views/users/index.vue') },
      { path: 'messages', name: 'admin-messages', component: () => import('@/views/messages/index.vue') },
      { path: 'storage', name: 'admin-storage', component: () => import('@/views/storage/index.vue') },
      { path: 'settings/site', name: 'admin-settings-site', component: () => import('@/views/settings/site.vue') },
      { path: 'settings/auth', name: 'admin-settings-auth', component: () => import('@/views/settings/auth.vue') },
      { path: 'settings/files', name: 'admin-settings-files', component: () => import('@/views/settings/files.vue') },
      { path: 'tasks', name: 'admin-tasks', component: () => import('@/views/tasks/index.vue') },
      { path: 'logs', name: 'admin-logs', component: () => import('@/views/logs/index.vue') },
      { path: 'monitor', name: 'admin-monitor', component: () => import('@/views/monitor/index.vue') },
    ],
  },
  { path: '/unavailable', name: 'admin-unavailable', component: () => import('@/views/unavailable.vue') },
  { path: '/404', name: 'admin-not-found', component: () => import('@/views/not-found.vue') },
  { path: '/:pathMatch(.*)*', redirect: '/404' },
]

const router = createRouter({
  history: createWebHistory(import.meta.env.BASE_URL),
  routes,
})

router.beforeEach(async to => {
  if (to.path === '/404' || to.path === '/unavailable') return
  try {
    const result = await adminAccess(to.fullPath, getAccessToken, () => getAdminMe())
    if (result === 'not-found') return '/404'
    if (result !== 'allow') {
      window.location.replace(result)
      return false
    }
  } catch {
    return getAccessToken() ? '/unavailable' : false
  }
})

router.onError(error => {
  console.error('后台路由加载失败', error)
})

export default router
