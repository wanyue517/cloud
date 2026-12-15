# 挽月云盘 iOS 原生版 vs 旧版移动端全量功能对照与修复排期

> 对照基准：`frontend/apps/mobile/src/{views,components,native,stores}` vs `ios/App` & `ios/Packages/CloudlaneKit`。
> 目标：逐模块、逐功能 100% 对齐旧版核心逻辑与交互，不再出现新旧版行为出入。

---

## 一、相册备份“从最新开始、未沿用旧版逻辑”根因定位

核对 `photo-backup.vue` / `photo-backup-runner.ts` / `LivePhotoPlugin.swift` 与新版 `PhotoBackupEngine.swift`，发现 6 处不一致：
1. **旧版配置迁移被跳过**：此前 `legacyMigratedKey` 置为 `true` 后不再读取旧版 `cloudlane.native.bgBackup.config.v1` 中的 `order`（`OLDEST` / `NEWEST`）、`albums`、`conflictPolicy`、`includeLocation`、`notificationsEnabled`；且新版默认 `newestFirst = true`。
2. **仅 Wi-Fi / 仅充电开关未生效**：`runBackupPass()` 未用 `NWPathMonitor` 检查 Wi-Fi、未用 `UIDevice.batteryState` 检查充电状态。
3. **指定相册筛选未实现**：UI 缺少「需要备份的相册」选择弹窗，引擎始终扫描全部 `PHAsset`，忽略了 `selectedAlbumIds`。
4. **同名冲突策略未对齐**：旧版默认 `KEEP_BOTH` 且支持 `KEEP_BOTH` / `SKIP` / `REPLACE` 三选一弹窗；新版写死默认 `SKIP` 且无策略选择 UI。
5. **账本未按账号 + 目标目录隔离**：旧版按 `[accountId, targetSpaceId, targetParentId]` 隔离账本，新版是全局单 Key，切换目标目录会误跳过。
6. **单文件失败即中断整轮 + 无前台自动续跑**：旧版单文件失败记录退避并继续下一项（连续 3 次才暂停），且支持前台自动触发、实时单文件进度、重置二次确认弹窗。

---

## 二、分批逐项修复排期（P0 → P1 → P2）

### Batch 1：P0 阻塞级差异（优先第一批全部解决）

| 编号 | 模块 | 旧版实现 | 修复内容 |
| :--- | :--- | :--- | :--- |
| **B1-1** | **相册自动备份** | `photo-backup.vue` + `photo-backup-runner.ts` | 1. 强制重读旧版 `order`/`albums`/`conflictPolicy`/`includeLocation`/`notificationsEnabled`/`ledger.json`/`completed.json`；<br>2. 真正执行 `wifiOnly`（`NWPathMonitor`）与 `chargingOnly`（`UIDevice.batteryState`）条件校验；<br>3. 补齐「需要备份的相册」多选弹窗并按选中相册扫描；<br>4. 补齐「备份策略」弹窗（`KEEP_BOTH` 默认 / `SKIP` / `REPLACE` + `NEWEST` / `OLDEST`）；<br>5. 账本按 `(userId, targetSpaceId, targetParentId)` 隔离；<br>6. 单文件失败跳过继续（连续 3 次暂停）、支持实时单文件进度、重置账本加二次确认弹窗。 |
| **B1-2** | **文件工作台安全与操作** | `views/files/index.vue` | 1. 点击「隐藏项」必须先校验私密令牌，未解锁时弹出密码/面容解锁；<br>2. 节点菜单补齐「设为隐藏/取消隐藏（`setHidden`）」「替换文件（`replaceFile`）」「共享文件夹给成员」「直接导出/保存到文件」；<br>3. 删除/彻底删除增加二次确认弹窗；<br>4. 回收站补齐「清空回收站」。 |
| **B1-3** | **私密空间完整流程** | `views/private/index.vue` | 1. 进入先查 `vaultPasswordStatus()`：未设置时走两步设置密码，锁定态显示剩余倒计时，提供「使用登录密码重置」；<br>2. 423 过期自动清内存并回锁；<br>3. 从私密空间移出/复制到普通空间时弹出隐私模式选择（保持隐藏 / 转为普通）；<br>4. 隐藏项目列表补齐完整操作菜单，支持新建私密空间。 |
| **B1-4** | **共享中心核心交互** | `views/shared/index.vue` & `received.vue` | 1. 「与我共享」列表项可点击进入共享目录浏览与预览；<br>2. 「我共享的」列表项补齐「撤销共享」按钮与确认弹窗；<br>3. 「分享链接」点击可恢复完整链接、生成二维码并复制，停用加确认弹窗。 |
| **B1-5** | **云端相册分页与排序** | `views/photos/index.vue` | 1. 补齐无限滚动分页（解除 120 张硬上限）；<br>2. 补齐「按拍摄时间 / 按上传时间」切换并持久化；<br>3. 网格卡片补齐实况角标。 |
| **B1-6** | **安全设置补全** | `views/settings/security.vue` | 补齐「修改登录密码」「设置/修改/重置私密空间密码」「面容解锁私密空间开关」，设备下线加二次确认。 |

---

### Batch 2：P1 重点体验与功能补齐

| 编号 | 模块 | 修复内容 |
| :--- | :--- | :--- |
| **B2-1** | **媒体预览升级** | 1. 支持同目录/相册**左右滑动切换相邻图片/视频**；<br>2. 图片放大后支持 **DragGesture 拖动浏览** + 旋转 + 「查看原图」按钮；<br>3. 预览顶栏补齐收藏、系统分享、详情；<br>4. 视频区分流畅（`VIDEO_MP4`）与原画（`ORIGINAL`）双源切换；<br>5. 音频迷你条点击可展开全屏播放器，私密音频锁屏隐藏标题且锁库自动停止。 |
| **B2-2** | **Markdown / 压缩包 / Excel** | 1. Markdown 原生富文本渲染（`AttributedString(markdown:)`）+ 原文/渲染切换 + 大文本分页加载；<br>2. 压缩包支持树形目录钻取 + 点击解压预览/下载；<br>3. Excel 支持滚动加载更多行。 |
| **B2-3** | **文件工作台完整能力** | 1. 面包屑每一级可点击跳转；<br>2. 视图模式（列表/网格）与排序方式持久化并同步服务端偏好；<br>3. 新建面板补齐「拍照上传」「录像上传」；<br>4. 空间管理补齐编辑/删空间/个人与共享互转/成员管理；<br>5. 多选批量栏补齐 ZIP 打包下载与确认弹窗；上传完成自动刷新当前目录。 |
| **B2-4** | **个人资料 / 扫码登录 / 文件偏好 / 网络设置** | 1. 「我的」顶部卡片加载真实 `avatarUrl`，点击进入个人资料编辑（改昵称、传头像）；<br>2. 补齐「扫一扫登录 PC」相机扫码确认页；<br>3. 补齐「文件偏好（默认视图/排序/空间 + 历史版本上限）」与「网络与流量（仅 Wi-Fi 上传 / 蜂窝视频提醒 / 省流缩略图）」；<br>4. 退出登录时自动清理本地缓存。 |
| **B2-5** | **传输中心 & 公开分享** | 1. 传输中心补齐实时速度/剩余时间、全部暂停/全部重试、云端上传会话 Tab（`listUploadsPaged`）、私密任务名称脱敏；<br>2. 补齐 `/s/:token` 公开分享查看与转存到我的网盘。 |

---

### Batch 3：P2 细节打磨与全量回归

- 主题与外观（浅色 / 深色 / 跟随系统 + 5 种强调色 + 紧凑密度）
- 缓存上限（LRU 限额）与分项清理二次确认
- 后台备份完成系统通知（`UNUserNotificationCenter`）与相册地点信息同步（`includeLocation`）
- 管理员系统概览入口
- 逐项核对清单全量自检 + CI 编译绿灯验收
