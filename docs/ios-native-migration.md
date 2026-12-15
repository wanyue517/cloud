# 挽月云盘 iOS 原生迁移与验收

基线为 main 的 a9a4abd。原生工程、构建脚本与工作流从 229a033 迁入，后端在此基线上增补备份协议 v2，Vue3 保留增量恢复逻辑并合入月光 UI 和 R2 分支的后台上传功能。下表是源代码对照结果，未经过真机逐页截图验收。

## 01 页面与交互对照

| Vue3 视图（相对 views） | 原生入口 | 本次核对的范围与差异 |
|---|---|---|
| auth/login、register、forgot-password | AuthView | 邮箱、验证码、找回密码合并成一个状态切换页 |
| auth/qr-confirm | QRScanLoginView | 扫码、确认与相机权限，返回走统一导航 |
| settings/server | ServerConfigView | 首次连接、历史服务器、重新配置 |
| home/index | HomeDashboardView | 空间用量、固定、收藏、最近、搜索、消息与传输 |
| files/index | FilesTabRootView、FileBrowserView | 目录、空间切换、分类、排序、网格、隐藏项、批量操作与上传。创建面板保留文件、照片及新建文件夹，录音与拍摄面板未迁移 |
| shared/index、shared/received | SharedCenterView、FileBrowserView | 共享邀请、收到与发出、公开链接管理、目录和预览。成员管理完整流程待对齐 |
| share/public | H5 公开页 | 原生可生成、复制和管理链接。访客提取码、转存与公开预览仍由 H5 承载 |
| me/index | MeHubView | 我的、头像、空间用量、工具、设置与退出 |
| search/index | FileBrowserView.search | 文件检索，Vue 的细分筛选与历史管理未完整迁移 |
| tasks/index | TransferCenterView | 本机与服务器传输、任务重试、暂停与清理 |
| messages/index | MessagesInboxView | SSE、消息内容与已读。详情操作与深链待对齐 |
| private/index | PrivateVaultGateView | 生物识别、密码、隐藏项、私密目录 |
| trash/index | FileBrowserView.trash | 恢复、清空、彻底删除确认 |
| photos/index | PhotosTimelineView | 时间线、媒体筛选、拍摄或上传时间、多选与回收。批量保存需单独验收 |
| offline/index | FileBrowserView.offline | 本地离线记录、缓存与预览。联网失效清理策略需进一步对齐 |
| tools/doc-scan | DocumentScannerToolView | 系统扫描、生成 PDF、选择保存目录 |
| settings/profile、security | ProfileEditView、SecuritySettingsView | 头像、昵称、会话管理、私密空间与应用保护 |
| settings/appearance、files | AppearanceSettingsView、FilePreferencesView | 明暗、强调色、视图、排序与版本上限。紧凑密度未完整覆盖 |
| settings/network、cache | NetworkSettingsView、CacheSettingsView | 网络、流量偏好、预览上限与离线清理 |
| settings/photo-backup | PhotoBackupSettingsView | 自动、手动、指定照片、范围、顺序、冲突、地点、通知、充电、Wi-Fi、同步、只读重复检测与重置 |
| admin/overview | AdminOverviewView | 按 main 的 /v1/admin/stats 显示用户、空间、文件和存储，普通账号不发请求。当前接口不返回失败任务数 |
| SectionShellView、bootstrap、not-found、auth/AuthLayout | CloudlaneApp、MainTabView、AuthView | Web 容器、404、跳转桌面端没有独立原生页面 |

## 02 组件

- MoonHeader 以系统导航栈管理历史，隐藏默认返回，统一标题和 44 pt 热区。文件多选、根页和模态入口单独处理。
- MoonDrawer、MoonMenu、MoonHold、MoonChoice 提供表单、确认、危险操作、长按及选择。弹层使用系统 sheet 承载，内容自行绘制。MoonSwitch 和 MoonPrimaryButton 负责开关和主操作。
- 复用 MoonlightCard、MoonlightSegmentedControl、ToastOverlayView、EmptyStateView、FolderPickerSheet。底部标签栏、部分 Form、文件选择、权限、生物识别、扫描及 Quick Look 保留系统能力。
- UnifiedPreviewSheet 分派图片、实况、音视频、文本、Markdown、压缩包和表格。预览失败、后台恢复和超大文件的实际表现需用设备验证。

## 03 首次安装和回退

合并版本沿用 main 的 V31、V32。原 R2 分支的性能索引和会话刷新迁移改为 V38、V39，已由 V32 覆盖的索引不再重复建立。V33 至 V37 沿用 R2 的预览存储、私密空间、上传追踪、管理审计与配额迁移。

升级前可用以下只读查询核对迁移来源。

```sql
SELECT version, script, success
FROM flyway_schema_history
WHERE version IN ('19', '29', '31', '32', '38', '39')
ORDER BY installed_rank;
```

若历史中已有 R2 的 V31__add_drive_performance_indexes.sql、V32__add_auth_session_refresh_grace.sql 或 codex 的 V19__recoverable_share_tokens.sql，请暂停直接升级。它们与主线同编号脚本不同，需在数据库副本上先核对表结构和迁移历史。不可直接跳过校验或重跑同名列的迁移。

1. 先备份数据库，在测试环境升级同分支后端，确认 Flyway 已迁移到 V39，再安装新客户端。V31 扩展上传会话并新增实况预约表，V32 为文件哈希、版本和上传记录增加索引。大库请预留建索引时间和磁盘空间。新客户端要求 GET /api/v1/media/backup/changes 返回版本 2，接口缺失或分页校验失败时停止上传。
2. 关闭旧 App 自动备份。新客户端按服务器、账号、空间和目录隔离本机记录，首次选择目录后默认关闭自动上传。选择原目录及相册权限。
3. 点击“同步增量记录 · 只读预检”。该操作读取相册、云端快照并写入本机 SQLite，不创建上传会话，不改云端文件。未命中身份的资源会读取原件，可能下载 iCloud 数据。检查核验明细，有限权限只覆盖授权资源。
4. 先选择少量已知文件和新文件手动备份。云端身份与内容已匹配的文件不重新上传，冲突跳过单独记录。本机记录、云端复用、新增、更新和跳过分别统计。秒传创建新的目录文件时计入新增，不能据此推断传输流量。
5. 如需回退，先停用本版自动备份，再切换到旧版。不要删除云端旧文件、合并同名照片或清除未完成会话。旧版同名推断账本保留在原位置，不直接作为新版本的成功凭据。

### 兼容性与数据边界

- 旧版 Vue3 继续使用原快照与同名策略。新版普通相册上传在创建和最终提交时均按目标目录、媒体类型、原件 SHA-256 和大小查重。已开始的旧会话沿用原协议。不同目录独立处理。
- 快照按游标逐页核验。每页最多 2000 行，摘要一致时省略明细。客户端按服务器、账号和目录隔离缓存，损坏后重取。服务端仍需查询并计算摘要，分页之间不保证同一时刻的视图。
- 只读预检不提交来源。正式备份发现已有同内容文件时，服务端重新核对当前版本，仅新增缺失的设备来源，保留旧行。不会用文件名、日期或相似度自动合并。对缺少可靠哈希或发生转码的旧件，无法保证内容匹配。
- 实况先验证双轨。两小时内同目录同一对原件只允许一个预约持有者继续，最终绑定再次验证预约、目录和双轨。超时需重新核验。旧客户端不参与预约，混用期间应关闭旧客户端自动备份。未完成的组件不自动清理。
- 设置 → 相册自动备份 → 重复文件检测。只检查目标目录可见文件的当前版本，不递归，不计历史版本，不合并或删除。已绑定实况按一组展示，缺失配对的实况不计入确认重复。

## 04 真机验收

| 场景 | 预期 |
|---|---|
| Vue 前台、后台和独立 iOS 混合历史，原文件改名 | 同内容普通原件按 SHA-256 和字节数匹配。相同文件名不同内容按冲突配置处理 |
| Live Photo | 已绑定且资源完整时按身份或双轨内容恢复。仅找到同内容静图但无可确认配对时列入待核验 |
| 飞行模式、iCloud 暂不可用、相册权限扩大 | 不将读取失败标记为已完成，恢复连接或授权后重试 |
| 普通文件成功后断网、实况绑定失败 | 保留各资源请求号、节点及版本，重试补写来源或绑定。不要单凭进度数判断云端已完成 |
| 切换账号、目标目录、服务器 | 旧任务停发，跨作用域不得复用本地完成标记 |
| 首次预检、卸载重装再次预检 | 预检不产生上传会话。核对服务端目录文件数与实况绑定数 |
| 锁屏、切后台、被系统终止 | 对照后台分片和下次调度的续传记录。系统不会保证持续后台运行 |
| 只读空间、私密空间、多人共享 | 备份选择器仅列出可写非私密空间，最终以服务端校验为准 |

## 05 Vue3 静态扫描清单

共扫描 88 个 Vue 文件。下表摘录直接引用的组件和本地 API 调用，不包含间接调用。

| 文件 | 直接组件（去重） | 直接请求方法 |
|---|---|---|
| App.vue | AppSecurityOverlay、FeedbackHost、FloatingAudioBar、KeepAlive、OfflineBanner、PwaInstallBanner、RouterView、UndoToast、UploadProgressCapsule | — |
| components/common/ActionSheet.vue | BottomSheet、IosButton | — |
| components/common/AppSecurityOverlay.vue | CloudIllustration、Fingerprint、IosButton、Teleport | lockCurrentPrivateSession、unlockVault |
| components/common/BottomSheet.vue | Teleport、Transition、X | — |
| components/common/DirectoryLoading.vue | — | — |
| components/common/EmptyState.vue | CloudIllustration、IosButton | — |
| components/common/ErrorState.vue | CloudIllustration、IosButton、RefreshCw | — |
| components/common/FloatingActionButton.vue | Plus | — |
| components/common/FloatingAudioBar.vue | Music2、Pause、Play、Transition、X | — |
| components/common/InfiniteList.vue | — | — |
| components/common/MobileShell.vue | ChevronLeft | — |
| components/common/OfflineBanner.vue | WifiOff | — |
| components/common/PullRefresh.vue | — | — |
| components/common/PwaInstallBanner.vue | Download、X | — |
| components/common/SkeletonList.vue | — | — |
| components/common/UndoToast.vue | Transition、Undo2、X | — |
| components/common/UploadProgressCapsule.vue | CloudUpload、Play、Transition | — |
| components/drive/CapturePreviewSheet.vue | BottomSheet、IosButton | — |
| components/drive/CreateActionSheet.vue | BottomSheet、Camera、FolderPlus、ImagePlus、Mic、Upload、Video | — |
| components/drive/FolderPickerSheet.vue | BottomSheet、ChevronRight、DirectoryLoading、EmptyState、Folder、FolderPlus、IosButton、NodeThumb、Users | createFolder、nodes |
| components/drive/NodeDetailSheet.vue | BottomSheet、LoadingSurface、NodeThumb | — |
| components/drive/NodeThumb.vue | CloudIllustration | thumbnail |
| components/drive/ParentFolderIcon.vue | — | — |
| components/drive/PrivateExpiryOverlay.vue | CloudIllustration、IosButton、Teleport | lockCurrentPrivateSession |
| components/drive/RenameDialogSheet.vue | BottomSheet、IosButton | — |
| components/drive/SortSheet.vue | ArrowDown、ArrowUp、BottomSheet、Check | — |
| components/drive/SpaceFormSheet.vue | BottomSheet、IosButton、Trash2、Users | convertToPersonal、convertToShared、createSpace、deleteSpace、updateSpace |
| components/drive/SpaceSwitcherSheet.vue | BottomSheet、Check、Folder、IosButton、Plus、Settings2、Users | — |
| components/drive/UnlockHiddenSheet.vue | BottomSheet、IosButton、Lock | unlockVault |
| components/drive/VersionsSheet.vue | BottomSheet、DirectoryLoading、EmptyState、ErrorState、Eye、History、IosButton、MobilePreviewShell、RotateCcw | restoreVersion、versions |
| components/drive/VoiceRecorderSheet.vue | BottomSheet、IosButton、Mic、Pause、Play、RotateCcw、Square、Upload | — |
| components/ios/FeedbackHost.vue | Teleport | — |
| components/ios/IosButton.vue | — | — |
| components/ios/IosCell.vue | — | — |
| components/ios/IosCellGroup.vue | — | — |
| components/ios/IosCheckbox.vue | — | — |
| components/ios/IosStepper.vue | — | — |
| components/ios/IosSwitch.vue | — | — |
| components/ios/LoadingSurface.vue | — | — |
| components/ios/PreviewLoadError.vue | IosButton | — |
| components/ios/PreviewLoading.vue | — | — |
| components/preview/ManagedMediaPreview.vue | ActionSheet、MobilePreviewShell、NodeDetailSheet、ShareLinkSheet | ancestors、favoriteNodes、setFavorite |
| components/preview/MobileArchivePreviewer.vue | BottomSheet、ChevronRight、Download、EmptyState、ErrorState、File、Folder、IosButton | archiveEntries、archiveExtract |
| components/preview/MobileAudioPreviewer.vue | Disc3、FastForward、Pause、Play、Rewind | saveProgress |
| components/preview/MobileExcelPreviewer.vue | EmptyState、ErrorState、FileText、IosButton、MobileOfficePreviewer、Table2 | excelRows、excelSheets |
| components/preview/MobileImagePreviewer.vue | LivePhotoOverlay | imageCacheAllowed、imagePreview、livePhoto、livePhotoAddress、screenImage、thumbnail |
| components/preview/MobileMarkdownPreviewer.vue | BottomSheet、Code2、ErrorState、FileText、IosButton、ListTree | textChunk |
| components/preview/MobileOfficePreviewer.vue | DirectDocxPreview、IosButton、Loader2、MobilePdfPreviewer、RefreshCw | downloadContent、previewAsset、previewAssetContent、retryPreviewAsset |
| components/preview/MobilePdfPreviewer.vue | BottomSheet、ChevronDown、ChevronUp、ErrorState、ListTree、Minus、Plus、Search、X | downloadContent、saveProgress |
| components/preview/MobilePreviewShell.vue | ArrowLeft、Download、ImageIcon、Info、Loader2、MobileArchivePreviewer、MobileAudioPreviewer、MobileExcelPreviewer、MobileImagePreviewer、MobileMarkdownPreviewer、MobileOfficePreviewer、MobilePdfPreviewer、MobileTextCodePreviewer、MobileUnsupportedPreviewer、MobileVideoPreviewer、MoreHorizontal、RotateCcw、RotateCw、Share2、Star、Teleport、Transition、ZoomIn | recordAccess |
| components/preview/MobileTextCodePreviewer.vue | ErrorState、IosButton、Minus、Plus、Search、WrapText、X | textChunk |
| components/preview/MobileUnsupportedPreviewer.vue | CloudIllustration、Download、ExternalLink、IosButton | downloadContent |
| components/preview/MobileVideoPreviewer.vue | IosButton、Loader2、Maximize2、Pause、Play、RefreshCw、Transition、WifiOff、X | previewAsset、retryPreviewAsset、saveProgress、streamTicket、thumbnail、videoProbe、videoSession |
| components/share/FolderShareSheet.vue | BottomSheet、IosButton | shareFolder |
| components/share/ShareLinkSheet.vue | BottomSheet、Copy、Dices、IosButton、IosSwitch、Link2、QrCode | createShareLink |
| components/share/SpaceMembersSheet.vue | BottomSheet、DirectoryLoading、EmptyState、IosButton、Trash2、UserPlus | cancelInvitation、inviteToSpace、removeMember、spaceMembers、updateMemberRole |
| layout/MobileTabLayout.vue | KeepAlive、RouterView | — |
| views/SectionShellView.vue | ArrowLeft、IosButton、Monitor | — |
| views/admin/overview.vue | DirectoryLoading、ErrorState、ExternalLink、IosButton、MobileShell、NotFoundView | adminStats |
| views/auth/AuthLayout.vue | Cloud、Monitor | — |
| views/auth/forgot-password.vue | AuthLayout、CheckCircle2、Eye、EyeOff、IosButton、KeyRound、Lock、Mail、RouterLink | — |
| views/auth/login.vue | AuthLayout、Eye、EyeOff、IosButton、Lock、Mail、RouterLink | — |
| views/auth/qr-confirm.vue | Camera、CheckCircle2、CloudIllustration、IosButton、Loader2、MobileShell | — |
| views/auth/register.vue | AuthLayout、Eye、EyeOff、IosButton、KeyRound、Lock、Mail、RouterLink | — |
| views/bootstrap.vue | Cloud、IosButton | — |
| views/files/index.vue | ActionSheet、ArrowUpDown、CapturePreviewSheet、CheckSquare、ChevronDown、ChevronRight、Copy、CreateActionSheet、DirectoryLoading、Download、EmptyState、ErrorState、Eye、EyeOff、FloatingActionButton、Folder、FolderInput、FolderPickerSheet、FolderPlus、FolderShareSheet、InfiniteList、IosCheckbox、LayoutGrid、List、MobilePreviewShell、MoreVertical、NodeDetailSheet、NodeThumb、ParentFolderIcon、PrivateExpiryOverlay、PullRefresh、RenameDialogSheet、Search、Settings2、ShareLinkSheet、SortSheet、SpaceFormSheet、SpaceMembersSheet、SpaceSwitcherSheet、Star、Transition、Trash2、UnlockHiddenSheet、Upload、Users、VersionsSheet、VoiceRecorderSheet | ancestors、createFolder、createZipBatch、downloadZipBatch、executeBatch、executeUndo、favoriteNodes、listQuickAccess、nodes、replaceFile、setFavorite、setHidden、setPin、stats、transferNode、trashNode、updateNode、updatePreferences |
| views/home/index.vue | Bell、Clock、DirectoryLoading、EmptyState、NodeThumb、Pin、PullRefresh、Search、Star、UploadCloud、X | allFavorites、listQuickAccess、listRecent、setFavorite、setPin |
| views/me/index.vue | Activity、Bell、ChevronRight、CloudUpload、DownloadCloud、FileScan、HardDrive、ImageIcon、IosCell、IosCellGroup、LoadingSurface、LockKeyhole、LogOut、MobileShell、Monitor、Palette、PullRefresh、QrCode、Shield、SlidersHorizontal、Trash2、UploadCloud、User、Wifi | — |
| views/messages/index.vue | ArrowUpRight、Bell、BottomSheet、CheckCheck、DirectoryLoading、EmptyState、ErrorState、MobileShell、PullRefresh | — |
| views/not-found.vue | FileQuestion、IosButton | — |
| views/offline/index.vue | EmptyState、FileText、IosButton、MobileShell、RefreshCw、Trash2、WifiOff | downloadContent、versions |
| views/photos/index.vue | Check、CheckSquare、DirectoryLoading、Download、EmptyState、ErrorState、ManagedMediaPreview、MobileShell、NodeThumb、Trash2、X | createZipBatch、downloadZipBatch、executeBatch、mediaTimeline |
| views/private/index.vue | ActionSheet、BottomSheet、ChevronDown、ChevronRight、CloudIllustration、DirectoryLoading、EmptyState、Eye、Fingerprint、FolderPickerSheet、FolderPlus、IosButton、IosSwitch、LayoutGrid、List、Loader2、Lock、ManagedMediaPreview、MobileShell、MoreVertical、NodeDetailSheet、NodeThumb、ParentFolderIcon、Plus、PrivateExpiryOverlay、RenameDialogSheet、Transition、Upload、VersionsSheet | ancestors、createFolder、createSpace、lockCurrentPrivateSession、lockVault、nodes、privateOverview、setHidden、setSpacePrivate、spaces、transferNode、trashNode、updateNode |
| views/search/index.vue | ArrowLeft、DirectoryLoading、EmptyState、ErrorState、FolderOpen、InfiniteList、NodeThumb、Search、Trash2、X | search |
| views/settings/appearance.vue | Check、IosSwitch、MobileShell | — |
| views/settings/cache.vue | ChevronDown、HardDrive、IosButton、MobileShell、Trash2 | — |
| views/settings/files.vue | IosButton、IosStepper、LoadingSurface、MobileShell | getPreferences、getVersionPolicy、listSpaces、updatePreferences、updateVersionPolicy |
| views/settings/network.vue | IosButton、IosSwitch、MobileShell、Trash2、Wifi、WifiOff | — |
| views/settings/photo-backup.vue | CloudIllustration、FolderOpen、FolderPickerSheet、ImageIcon、IosButton、IosSwitch、MobileShell、RefreshCw、Trash2、Wifi | — |
| views/settings/profile.vue | ActionSheet、Camera、IosButton、LoadingSurface、MobileShell | updateMe、uploadAvatar |
| views/settings/security.vue | CloudIllustration、DirectoryLoading、EmptyState、Eye、EyeOff、Fingerprint、IosButton、IosSwitch、MobileShell、RefreshCw、Shield、Trash2 | changePassword、listSessions、revokeSession |
| views/settings/server.vue | CheckCircle2、CloudIllustration、Globe、IosButton、MobileShell、RotateCcw | — |
| views/share/public.vue | BottomSheet、ChevronRight、CloudDownload、DirectoryLoading、Download、EmptyState、ErrorState、FolderPickerSheet、FolderPlus、IosButton、LayoutGrid、List、LivePhotoOverlay、Lock、NodeThumb | publicImage、publicLiveAddress、publicLiveDownloadTicket、publicLivePart、publicLivePhoto、publicMediaUrl、publicShareContent、publicShareMeta、publicShareNodes、publicShareThumbnail、savePublicShare、verifySharePassword |
| views/shared/index.vue | Ban、BottomSheet、Check、ChevronRight、DirectoryLoading、EmptyState、ErrorState、Folder、IosButton、Link2、Mail、PullRefresh、Trash2、Users、X | acceptInvitation、disableShareLink、listMyShareLinks、receivedInvitations、recoverShareLink、rejectInvitation、revokeResourceShare、sharedByMe、sharedWithMe |
| views/shared/received.vue | ChevronRight、DirectoryLoading、EmptyState、ErrorState、ManagedMediaPreview、MobileShell、NodeThumb、PullRefresh | ancestors、nodes、sharedWithMe |
| views/tasks/index.vue | DirectoryLoading、EmptyState、ErrorState、IosButton、MobileShell、Pause、Play、PullRefresh、RefreshCw、RotateCcw、Trash2、X | cancelUploadSession、listUploads |
| views/tools/doc-scan.vue | Camera、FileText、FolderOpen、FolderPickerSheet、IosButton、MobileShell、Plus、Trash2 | — |
| views/trash/index.vue | DirectoryLoading、EmptyState、ErrorState、IosButton、IosCheckbox、MobileShell、NodeThumb、PullRefresh、RotateCcw、Trash2 | emptyTrash、nodes、purgeTrashNode、restoreNode |
