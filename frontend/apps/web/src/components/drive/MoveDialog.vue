<script setup lang="ts">
import { computed, onBeforeUnmount, onMounted, ref, watch } from 'vue'
import { ArrowLeft, ChevronRight, FolderPlus, LockKeyhole } from '@lucide/vue'
import { Button } from '@repo/ui/button'
import { Dialog, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle } from '@repo/ui/dialog'
import { Input } from '@repo/ui/input'
import { DataPagination } from '@repo/ui/pagination'
import { Select, type SelectOption } from '@repo/ui/select'
import { toast } from '@repo/ui/toast'
import { canWriteInRole } from '@repo/drive-core/categories'
import { drive, type DriveNode, type Space } from '@/api/drive'
import { opsApi } from '@/api/ops'
import { hasVaultToken, setVaultToken, onPrivateSessionChange } from '@repo/session/private-session'
import folderIllustration from '@/assets/illustrations/folder.svg'

const props = withDefaults(defineProps<{ nodes: DriveNode[]; mode?: 'MOVE' | 'COPY' }>(), { mode: 'MOVE' })
const emit = defineEmits<{ close: []; moved: [] }>()
const spaces = ref<Space[]>([])
const target = ref('')
const parent = ref('0')
const folders = ref<DriveNode[]>([])
const path = ref<DriveNode[]>([])
const page = ref(1)
const total = ref(0)
const busy = ref(false)
const loading = ref(false)
const error = ref('')
const creating = ref(false)
const newFolderName = ref('')
const privacy = ref<'HIDDEN' | 'NORMAL' | null>(null)
const password = ref('')
const vaultReady = ref(hasVaultToken())
const done = new Set<string>()
let generation = 0
let disposed = false
const label = computed(() => props.mode === 'MOVE' ? '移动' : '复制')
const sourceId = computed(() => props.nodes[0]?.spaceId || '')
const source = computed(() => spaces.value.find(s => s.id === sourceId.value))
const destination = computed(() => spaces.value.find(s => s.id === target.value))
const writable = computed(() => spaces.value.filter(s => canWriteInRole(s.role)))
const writableOptions = computed<SelectOption[]>(() =>
  writable.value.map(s => ({
    value: s.id,
    label: `${s.name}${s.kind === 'PRIVATE' ? '（私密）' : s.kind === 'SHARED' ? '（共享）' : ''}`,
  })),
)
const mixedSource = computed(() => props.nodes.some(n => n.spaceId !== sourceId.value))
const excludedIds = computed(() => new Set(props.nodes.filter(n => n.spaceId === target.value).map(n => n.id)))
const sameParent = computed(() => props.mode === 'MOVE' && props.nodes.every(n => n.spaceId === target.value && n.parentId === parent.value))
const exportPrivate = computed(() => source.value?.kind === 'PRIVATE' && destination.value?.kind !== 'PRIVATE' && sourceId.value !== target.value)
const needsVault = computed(() => (sourceId.value !== target.value && (source.value?.kind === 'PRIVATE' || destination.value?.kind === 'PRIVATE')) || props.nodes.some(n => n.hidden))
const hiddenAllowed = computed(() => destination.value?.kind === 'PERSONAL' && destination.value?.role === 'OWNER')
const canSubmit = computed(() => !busy.value && !loading.value && !mixedSource.value && !!destination.value && !sameParent.value &&
  !excludedIds.value.has(parent.value) && (!needsVault.value || vaultReady.value) &&
  (!exportPrivate.value || (privacy.value !== null && (privacy.value !== 'HIDDEN' || hiddenAllowed.value))))
const stopSession = onPrivateSessionChange(event => {
  vaultReady.value = hasVaultToken()
  if (event.reason === 'expired' || event.reason === 'lock') {
    if (needsVault.value || source.value?.kind === 'PRIVATE') { generation++; folders.value = []; path.value = []; password.value = ''; emit('close') }
  }
})
onBeforeUnmount(() => { disposed = true; generation++; stopSession() })
onMounted(async () => {
  try {
    spaces.value = await drive.spaces()
    if (disposed) return
    target.value = writable.value.some(s => s.id === sourceId.value) ? sourceId.value : writable.value[0]?.id || ''
  } catch (e) { error.value = e instanceof Error ? e.message : '读取空间失败' }
})
async function load() {
  if (!target.value || (needsVault.value && !vaultReady.value)) { folders.value = []; path.value = []; return }
  const current = ++generation
  loading.value = true; error.value = ''
  try {
    const [result, ancestors] = await Promise.all([
      drive.nodes(target.value, { parentId: parent.value, folders: true, page: page.value, pageSize: 50, hidden: destination.value?.kind === 'PRIVATE' }),
      parent.value === '0' ? Promise.resolve([]) : drive.ancestors(target.value, parent.value),
    ])
    if (disposed || current !== generation) return
    folders.value = result.items.filter(n => !excludedIds.value.has(n.id))
    total.value = result.total; path.value = ancestors
  } catch (e) { if (current === generation) error.value = e instanceof Error ? e.message : '读取目录失败' }
  finally { if (current === generation) loading.value = false }
}
function chooseSpace(id: string) { if (busy.value) return; generation++; target.value = id; parent.value = '0'; page.value = 1; privacy.value = null; folders.value = []; path.value = []; total.value = 0; loading.value = false; creating.value = false }
function enter(id: string) { page.value = 1; parent.value = id; creating.value = false }
async function unlock() {
  if (!password.value || busy.value) return
  busy.value = true; error.value = ''
  try {
    const res = await opsApi.unlockVault(password.value, 15)
    if (disposed) return
    setVaultToken(res.privateToken, res); password.value = ''
  } catch (e) { error.value = e instanceof Error ? e.message : '验证失败' }
  finally { busy.value = false }
}
async function createSubfolder() {
  const name = newFolderName.value.trim()
  if (!name || busy.value || !target.value || (needsVault.value && !vaultReady.value)) return
  busy.value = true; error.value = ''
  try {
    const created = await drive.folder(target.value, parent.value, name)
    newFolderName.value = ''; creating.value = false
    toast.success(`已新建文件夹「${created.name}」`)
    await load()
  } catch (e) { error.value = e instanceof Error ? e.message : '新建文件夹失败' }
  finally { busy.value = false }
}
async function transfer() {
  if (!canSubmit.value || (needsVault.value && !hasVaultToken())) return
  busy.value = true; error.value = ''
  const destinationId = target.value, destinationParent = parent.value
  const mode = exportPrivate.value ? privacy.value! : 'PRESERVE'
  const failures: string[] = []
  let ok = 0
  try {
    for (const node of props.nodes) {
      if (disposed || (needsVault.value && !hasVaultToken())) break
      if (done.has(node.id) || (props.mode === 'MOVE' && node.spaceId === destinationId && node.parentId === destinationParent)) continue
      try { await drive.transfer(node, destinationId, destinationParent, props.mode, mode); done.add(node.id); ok++ }
      catch (e) { failures.push(`${node.name}：${e instanceof Error ? e.message : '失败'}`) }
    }
    if (disposed) return
    if (failures.length) { error.value = failures.join('；'); if (ok) { toast.warning(`已${label.value} ${ok} 项，${failures.length} 项失败`); emit('moved') } return }
    toast.success(`已${label.value} ${ok} 项`); emit('moved'); emit('close')
  } finally { busy.value = false }
}
watch([target, parent, page, vaultReady], load)
</script>

<template>
  <Dialog :open="true" @update:open="v => { if (!v && !busy) emit('close') }">
    <DialogContent class="!max-w-lg max-h-[90dvh] overflow-y-auto">
      <DialogHeader>
        <DialogTitle>{{ nodes.length === 1 ? label + '「' + nodes[0]?.name + '」' : '批量' + label + ' ' + nodes.length + ' 项' }}</DialogTitle>
        <DialogDescription>选择目标空间和文件夹；复制不会改变源文件。</DialogDescription>
      </DialogHeader>
      <label class="grid gap-1.5 text-sm">目标空间
        <Select
          :model-value="target"
          :options="writableOptions"
          :disabled="busy"
          aria-label="目标空间"
          placeholder="选择目标空间"
          @update:model-value="chooseSpace"
        />
      </label>
      <form v-if="needsVault && !vaultReady" class="rounded-lg border p-3 space-y-2" @submit.prevent="unlock">
        <p class="flex gap-2 items-center text-sm font-medium"><LockKeyhole :size="16" /> 验证私密保险箱</p>
        <Input v-model="password" type="password" autocomplete="current-password" placeholder="输入账号密码" :disabled="busy" />
        <Button type="submit" size="sm" :disabled="busy || !password">验证身份</Button>
      </form>
      <template v-else>
        <div class="flex flex-wrap items-center justify-between gap-2">
          <nav class="flex flex-wrap items-center gap-1 text-sm" aria-label="目标路径">
            <Button variant="ghost" size="sm" @click="enter('0')">空间根目录</Button>
            <template v-for="item in path" :key="item.id"><ChevronRight :size="12" /><Button variant="ghost" size="sm" @click="enter(item.id)">{{ item.name }}</Button></template>
          </nav>
          <Button variant="outline" size="sm" :disabled="busy || !target" @click="creating = !creating; newFolderName = ''"><FolderPlus :size="14" /> 新建文件夹</Button>
        </div>
        <form v-if="creating" class="flex items-center gap-2" @submit.prevent="createSubfolder">
          <Input v-model="newFolderName" placeholder="输入新文件夹名称" :disabled="busy" />
          <Button type="submit" size="sm" :disabled="busy || !newFolderName.trim()">创建</Button>
        </form>
        <div class="min-h-32 max-h-48 overflow-auto rounded-lg border p-2">
          <p v-if="loading" class="p-5 text-center text-sm text-muted-foreground">正在加载…</p>
          <template v-else>
            <Button v-if="parent !== '0'" variant="ghost" class="w-full justify-start" @click="enter(path.length > 1 ? path[path.length - 2]!.id : '0')"><ArrowLeft :size="16" /> 上一级</Button>
            <Button v-for="folder in folders" :key="folder.id" variant="ghost" class="w-full justify-start" @click="enter(folder.id)"><img :src="folderIllustration" class="size-6 object-contain" alt="" /><span class="truncate">{{ folder.name }}</span></Button>
            <p v-if="!folders.length" class="p-4 text-center text-sm text-muted-foreground">此目录没有可选子文件夹</p>
          </template>
        </div>
        <DataPagination
          v-if="total > 50"
          :page="page"
          :page-size="50"
          :total="total"
          :loading="busy || loading"
          :show-size-changer="false"
          class="rounded-lg border border-border px-3 py-2"
          @update:page="p => { page = p }"
        />
        <fieldset v-if="exportPrivate" class="rounded-lg border p-3 space-y-2 text-sm">
          <legend class="font-semibold px-1">移出私密空间后的可见性</legend>
          <label class="flex gap-2 items-start rounded-md p-2 bg-muted/40" :class="{ 'opacity-50': !hiddenAllowed }"><input v-model="privacy" type="radio" value="HIDDEN" :disabled="!hiddenAllowed || busy" /><span>设为隐藏文件或文件夹<small class="block text-muted-foreground">仅本人普通空间支持，需再次验证才能查看。</small></span></label>
          <label class="flex gap-2 items-start rounded-md p-2 bg-muted/40"><input v-model="privacy" type="radio" value="NORMAL" :disabled="busy" /><span>设为普通文件或文件夹<small class="block text-destructive">{{ destination?.kind === 'SHARED' ? '共享成员可访问普通内容。' : '普通内容将不再受私密保护。' }}</small></span></label>
        </fieldset>
      </template>
      <p v-if="mixedSource" class="text-sm text-destructive">请选择同一来源空间的文件。</p>
      <p v-if="error" role="alert" class="text-sm text-destructive">{{ error }}</p>
      <DialogFooter><Button variant="outline" :disabled="busy" @click="emit('close')">取消</Button><Button :disabled="!canSubmit" @click="transfer">{{ busy ? '处理中…' : label + '到此处' }}</Button></DialogFooter>
    </DialogContent>
  </Dialog>
</template>
