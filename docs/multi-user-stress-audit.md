# 10 用户重度模拟与跨用户联动压力审计及修复报告

## 1. 模拟用户画像（U1–U10）

| 用户 | 重度使用偏向 | 联动对象 |
|---|---|---|
| **U1** | 团队项目经理（共享空间/多层子目录授权/邀人/降权/踢人） | U2、U3、U4、U6、U7 |
| **U2** | 外部协作者（共享目录高频编辑/移动/复制/删除/跨空间转移） | U1、U3、U7 |
| **U3** | 外链分发者（公开/提取码/限次/限时链接、目录外链） | U1、U2、匿名访客 |
| **U4** | 摄影师/视频剪辑师（4K 视频/HEIC/实况照片/大文件断点续传/替换） | U1、U10 |
| **U5** | iOS 重度相册自动备份用户（上万张照片/实况/切后台/弱网/满配额） | U4、U10 |
| **U6** | 隐私重度用户（频繁隐藏/移入私密空间/改密/多端锁/离线缓存） | U1、U7 |
| **U7** | 高频版本与回收站用户（数十版本覆盖/恢复/清空回收站/10s 撤销） | U1、U6 |
| **U8** | 重度文档/全文检索/在线预览用户（海量文档/大 CSV/PDF/Office） | U10 |
| **U9** | 批量打包下载与批量操作用户（多选 ZIP/批量重命名/批量移动） | U1、U6 |
| **U10** | 平台管理员（活跃期切存储/调配额/封禁用户/孤儿 GC/清僵尸任务） | U1–U9 全体 |

---

## 2. 修复闭环总表（全部 34 项已修复）

### Batch 1 — 核心配额、孤儿 GC、搜索、上传、ZIP 与私密隔离（`9780c88`）
- **P0-01 上传配额双重计费**：`DriveService.pendingUploadBytes(user, excludeSessionId)` / `checkQuotaForSpace(..., excludeSessionId)` 在 `requestCompletion`、`prepareCompletion`、`complete`、`commitPreparedUpload` 中排除当前上传会话自身，彻底修复单文件大于剩余配额 50% 时合并必报 413 的问题。
- **P0-03 `privateOverview` 越权泄露共享空间隐藏文件**：收紧查询条件为仅 `s.owner_user_id=?`。
- **P0-04 移入私密空间后「最近使用」泄漏元数据**：`transfer(MOVE)` 清理 `user_recent_access` 与 `search_text_chunk`，`listRecent` 关联 `file_node` 增加 `AND n.space_id=r.space_id`。
- **P0-05 全局私密解锁后点击锁定发生“假锁定”**：`lockPrivateSpace` 同步撤销 `space_id IN (?, 0)`。
- **P0-06 删除/清回收站未保护隐藏子节点**：`trash`、`purgeTrashNode` 检查子树是否含 `hidden=TRUE`（强制 `OWNER` + Vault 会话）；`emptyTrash` 跳过含隐藏后代的整批 `deleted_batch`；`purgeTrashNode` 按 `deleted_batch` 精确清理；`restore` 增加目录深度校验；清理关联的 `preview_asset`/`media_metadata`/`live_photo_pair`。
- **P0-07 跨空间 `MOVE` 漏检配额与回收站孤儿化**：跨 owner 校验目标空间配额；限制共享空间跨空间 `MOVE` 仅允许 `OWNER`/`MANAGER`；拒绝移动含回收站子节点的目录。
- **P0-08 孤儿 GC 与秒传/复制/恢复竞态误删活跃 Blob**：复用 `blob_id` 的写入路径全部加 `SELECT id FROM blob_object WHERE id=? FOR SHARE`；`StorageGcService` 事务内加 `FOR SHARE` 核验后先删元数据提交事务，再删物理对象。
- **P0-09 全文索引误拉 S3 大文件雪崩**：`SearchIndexService.reindexNode` 先检查 `extractor.isIndexable(name, sizeBytes)` 再决定是否拉取远端对象；`rebuildAll`/`rebuildBySpace` 改为游标分页批处理；`deleteSpace` 同步清理搜索索引与外链/共享。
- **P0-10 批量 ZIP 无限占盘与私密上锁绕过**：`PersonalAndBatchService.createZipDownloadJob` 支持递归文件夹打包（自动跳过非解锁隐藏项）、增加 `Semaphore(3)` 并发限流；`resolveZipArtifact` 强制校验私密任务 Vault 会话与 1 小时过期；`CacheMaintenanceService` 纳管 `worker-tmp/batch-*.zip` 每 30 分钟定时清理。
- **P0-11 父目录上传中途被删漏检**：`UploadService` 与 `DirectUploadService` 全链路校验 `drive.parent(...)`。
- **P0-13 `cancel`/`adminForceCancel` 误删 `PROCESSING` 合并中分片**：拦截所有 `PROCESSING` 会话（含 PROXY 模式）。
- **其他联动修复**：`resolveNodeAccess` 支持空间 `VIEWER` + 子目录 `resource_share(EDITOR)` 权限合并；隐藏父目录新建/移入自动继承 `hidden=TRUE`；`list(query)` 过滤隐藏祖先；`copySubtreeFromPublicShare` 按目标空间所有者校验配额；`pruneVersionsForFile` 按空间所有者策略裁剪，`restoreVersion` 复用已有 Blob 免重复计配额；跳过实况内部组件搜索 `UPSERT`；`cleanStaleUploading` 安全下限提升至 15 分钟且接收大分片前刷新活跃时间。

### Batch 2 — 协作外链、封禁逃逸、Undo、CSV/HLS 预览与存储保护（`abe28ad`）
- **P0-02 协作者被移除/降权/撤享后外链永不失效**：在 `removeMember`、`updateMemberRole(VIEWER)`、`revokeResourceShare`、`convertToPersonalSpace` 中级联停用其创建的 `share_link`；`listMyLinks`/`disable` 允许空间 `OWNER`/`MANAGER` 查看和停用；`recoverLink` 校验节点当前访问权。
- **P1-01 管理员禁用用户 4 重逃逸**：`AdminController.status` 禁用时同步撤销 `auth_refresh_session`、`private_space_session`、停用 `share_link`、取消非终态 `upload_session`；`ShareLinkService.loadActiveLink`、`DriveService.validateMediaTicket`、`UploadService`/`DirectUploadService` 均实时校验 `sys_user.status=1`。
- **P1-02 外链 `maxDownloads` 与防爆破加固**：`saveToMyDrive` 扣减 `maxDownloads`；`publicContent` 先原子扣减（含 `expires_at` 校验）再拉取对象；`publicMeta` 传参验密接入 `SensitiveRateLimiter`；`publicNodes` 拦截隐藏/受保护子目录；`publicLiveDownloadTicket` 改用轻量 `claimDownloadCount` 避免白打 ZIP。
- **P0-13 Undo 乐观锁与两阶段回滚**：`VersionPinUndoService.executeUndo` 校验 `expectedRevision` 防止静默覆盖协作者修改，`BATCH_RENAME` 撤销改为两阶段临时名回滚；`previewBatchRename` 校验隐藏文件权限且过滤隐藏同级文件。
- **P1-10 邮箱重置密码撤销私密会话**：`AuthServiceImpl.resetPasswordWithEmail` 同步撤销 `private_space_session` 与 `auth_refresh_session`。
- **P1-12 CSV 预览 OOM 防护**：`ExcelPreviewService` 将 20MB 上限与并发信号量移到 `isCsv()` 之前，并限制单行长度与最大扫描行数。
- **P1-14 HLS 细粒度锁与清理**：`VideoStreamingService` 将 `getOrStart` 改为按 `versionId` 细粒度加锁，并提供 `cancelAndCleanup(long versionId)`。
- **P1-15 已投产存储实例定位字段保护**：`AdminController.updateStorageProfile` 对已关联对象或活跃上传的实例禁止修改 `provider`/`rootPath`/`bucket`。
- **P2 共享死锁与残余权限**：`ShareService.acceptInvitation` 统一按 `space -> share_invitation` 加锁防死锁；`cancelInvitation`/`revokeResourceShare` 校验操作人当前角色；`shareFolder` 复用历史行同步更新 `space_id`/`owner_user_id`。

### Batch 3 — Web、Mobile 与 iOS 原生并发/安全修复
- **P0-05 前端假锁定**：`packages/session/private-session.ts` 的 `clearPrivateSpaceToken(spaceId)` 同步清理全局 `vault` 令牌并广播。
- **P1-15 上传队列暂停后立即恢复竞态**：`packages/drive-core/src/upload-queue.ts` 引入递增 `runTokens` 防止旧任务 `finally` 误删新任务控制器和篡改状态。
- **P2 Web 私密解锁弹窗文案**：修正为“请输入私密空间密码”。
- **P1-11 移动端离线缓存用户隔离与登出清理**：`apps/mobile/src/native/offline-cache.ts` 按用户 ID 隔离离线索引并在 `cloudlane-session-reset` 时自动清空离线文件。
- **P0-12 & P1-15 iOS 原生备份与上传**：
  - `photo-backup-runner.ts` 切后台时先中止前台 JS 引擎，防止与 Swift 后台引擎并发重传。
  - `LivePhotoPlugin.swift` 修复 `isCharging()` 与 `drainCompleted()` 的 Main Thread ↔ `workQueue` AB-BA 死锁（改为电池通知缓存）。
  - `LivePhotoPlugin.swift` 新增 1 小时单资产失败退避表（避免坏图/超限视频卡死上万张照片），413 配额不足立即暂停，瞬时网络错误保留 `pendingUpload` 支持断点续传，`wifiOnly` 超时不默认放行。
  - 修复 `stageBegin` 丢弃 `sha256` 秒传哈希的问题。
