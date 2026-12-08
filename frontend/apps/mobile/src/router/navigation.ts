import { reactive } from 'vue'

export const navigation = reactive({ visible: false, error: false, target: '', transition: '', instant: false })
const folderParentMap = new Map<string, string>()

export function recordFolderParent(folderPath: string, parentPath: string) {
  if (!folderPath || !parentPath || folderPath === parentPath) return
  folderParentMap.set(folderPath, parentPath)
  if (folderParentMap.size > 200) {
    const first = folderParentMap.keys().next().value
    if (first) folderParentMap.delete(first)
  }
}

export function getFolderParentPath(folderPath: string): string | undefined {
  return folderParentMap.get(folderPath)
}
let timer: ReturnType<typeof setTimeout> | undefined
export function beginNavigation(target: string, transition: string, silent = false) {
  clearTimeout(timer)
  navigation.target = target
  navigation.transition = transition
  navigation.error = false
  if (silent) {
    navigation.visible = false
    return
  }
  timer = setTimeout(() => {
    navigation.visible = true
  }, 150)
}
export function finishNavigation() {
  clearTimeout(timer)
  navigation.visible = false
}
export function failNavigation() {
  finishNavigation()
  navigation.error = true
}
export function retryNavigation() {
  // A failed dynamic import may be cached by the browser; reload the requested URL.
  window.location.assign(`${import.meta.env.BASE_URL.replace(/\/$/, '')}${navigation.target}`)
}
