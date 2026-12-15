# 挽月云盘全栈架构与功能深度体检报告

> 审计范围：`backend/cloud-api`、`backend/cloud-common`、`backend/cloud-worker`、`frontend/apps/mobile`（含 iOS Swift 原生插件）、`frontend/apps/web`、`frontend/apps/admin`、`frontend/packages/*`。  
> 所有问题均已对照源码定位到具体文件与行号，按 **P0（严重 Bug/安全/崩溃/丢数据）→ P1（架构与网盘规范偏差/边界故障）→ P2（性能与资源隐患）→ P3（产品交互与工程治理）** 分级梳理。

---

## 一、全局体检总览

| 级别 | 数量 | 核心风险画像 |
|---|---:|---|
| **P0 严重缺陷** | **16 项** | 权限越权、回收站误删已恢复文件、S3 永久泄漏、iOS 强退/后台被杀/大视频下载 OOM、锁屏离线永久锁死、Office/Excel/压缩包 OOM 与炸弹、私密文件明文落盘 |
| **P1 架构与规范偏差** | **22 项** | 多端会话吊销错乱、单机假设阻塞多实例、DB 事务内做 S3 网络 IO、任务崩溃后永久卡死、三套上传队列割裂、备份防重账本爆 `localStorage`、后台缺创建用户/配额/存储迁移 |
| **P2 性能与资源隐患** | **14 项** | 下载同步全量落盘缓存、分类/统计全量拉堆内存、认证与列表 N+1 查询、前端大目录无虚拟滚动、缩略图 LRU 驱逐永久白块、相册 O(N log N) 全库重排 |
| **P3 交互与治理优化** | **11 项** | 缺失桌面快捷键/单文件夹下载/批量相册保存/iOS Share Extension、2330 行单体主视图、`cloud-worker` 空壳未解耦、管理后台文案与反馈方式不统一 |

---

## 二、P0 — 严重 Bug、安全漏洞、数据丢失与崩溃风险（最高优先级）

### 2.1 后端安全与数据一致性

1. **共享空间越权：EDITOR/MANAGER 可取消隐藏空间所有者的私密文件**
   - 位置：[DriveService.java](../backend/cloud-api/src/main/java/com/wanyue/cloud/modules/drive/DriveService.java#L1295-L1302)
   - 问题：`setHidden()` 仅校验 `requireVaultSession(user)`（任意用户解锁自己的个人保险箱即可）和 `access(user, space, true, true)`（允许 `EDITOR`/`MANAGER`），**未校验 `OWNER` 身份**。
   - 触发场景：共享空间内的 `EDITOR` 解锁自己的个人保险箱后，调用 `PUT /spaces/{space}/nodes/{id}/hidden?enabled=false`，即可把空间所有者隐藏的私密文件公开给全员；也能把别人的共享文件藏起来。

2. **回收站定时清理可永久误删“刚恢复的正常文件”**
   - 位置：[StorageGcService.java](../backend/cloud-api/src/main/java/com/wanyue/cloud/modules/ops/StorageGcService.java#L40-L53)
   - 问题：`purgeExpiredTrash()` 非事务、无行锁，先查出到期 ID 列表，循环删 `file_node_closure`/`file_version`，最后 `DELETE FROM file_node WHERE id=?` **未再次校验 `AND deleted_at IS NOT NULL`**；且 03:30 定时任务无分布式锁。
   - 触发场景：03:30 清理扫描到文件 X 后、循环删除前，用户将 X 从回收站恢复；定时任务仍把 X 永久删除。

3. **回收站彻底删除/清空绕过私密/隐藏文件保护**
   - 位置：[DriveService.java](../backend/cloud-api/src/main/java/com/wanyue/cloud/modules/drive/DriveService.java#L862-L894)
   - 问题：`purgeTrashNode()` 和 `emptyTrash()` 未校验 `requireVaultSession` / `requireHiddenRead`，未解锁私密空间或共享空间 `EDITOR` 直接清空回收站即可永久销毁隐藏文件。

4. **孤儿 GC 永久泄漏 S3/R2 物理对象，且存在删除竞态**
   - 位置：[StorageGcService.java](../backend/cloud-api/src/main/java/com/wanyue/cloud/modules/ops/StorageGcService.java#L55-L98)
   - 问题：`scanAndCollect()` 仅处理 `DB` 和 `LOCAL`（且忽略自定义 `root_path`），**完全跳过 `S3` 物理删除**，却在随后执行 `DELETE FROM blob_object WHERE id=?`，并吞掉所有删除异常，导致 R2/S3 对象永远无法再被追踪和回收；同时无 `FOR UPDATE` 锁，存在与并发上传复用 blob 的 TOCTOU 竞态。

5. **容量配额（Quota）多处绕过与并发超写**
   - 位置：[DriveService.java](../backend/cloud-api/src/main/java/com/wanyue/cloud/modules/drive/DriveService.java#L35-L50)、[DriveService.java](../backend/cloud-api/src/main/java/com/wanyue/cloud/modules/drive/DriveService.java#L684-L686)、[DriveService.java](../backend/cloud-api/src/main/java/com/wanyue/cloud/modules/drive/DriveService.java#L1281-L1293)、[UploadService.java](../backend/cloud-api/src/main/java/com/wanyue/cloud/modules/drive/UploadService.java#L142)
   - 问题：`COPY` 与 `restoreVersion` **完全不检查配额**；共享空间上传校验的是上传者而非空间所有者的配额；并发上传到不同空间时未锁 `sys_user` 行且不计入在途 `upload_session`，可轻松突破配额上限。

6. **登录锁定并发绕过 & 分享提取码/密码校验接口无限暴破**
   - 位置：[AuthServiceImpl.java](../backend/cloud-api/src/main/java/com/wanyue/cloud/modules/auth/service/impl/AuthServiceImpl.java#L133-L163)、[ShareLinkService.java](../backend/cloud-api/src/main/java/com/wanyue/cloud/modules/drive/sharelink/ShareLinkService.java#L182-L213)、[AccountController.java](../backend/cloud-api/src/main/java/com/wanyue/cloud/modules/drive/AccountController.java#L135-L171)
   - 问题：邮箱登录未加事务和行锁，并发请求可绕过失败次数锁定；公开分享提取码验证（`permitAll`）、`/me/verify-password`、保险箱重置密码均无频率限制和失败锁定。

7. **私密空间文件明文落盘共享缓存 + 直链不可吊销**
   - 位置：[StorageRouterService.java](../backend/cloud-api/src/main/java/com/wanyue/cloud/modules/drive/storage/StorageRouterService.java#L244-L255)、[PreviewController.java](../backend/cloud-api/src/main/java/com/wanyue/cloud/modules/drive/preview/PreviewController.java#L184-L187)
   - 问题：私密文件预览/缩略图/转码会落盘到 `data/worker-tmp/storage-cache` 与 `data/previews/`，锁保险箱或删除文件后最长留存 30 天；签发 10–30 分钟的 S3 直链后，即使立即锁定保险箱或吊销会话也无法失效。

8. **Office/Excel 预览与压缩包解压存在 OOM 及 Zip/Gzip 炸弹 DoS**
   - 位置：[PreviewAssetService.java](../backend/cloud-api/src/main/java/com/wanyue/cloud/modules/drive/preview/PreviewAssetService.java#L395-L424)、[ExcelPreviewService.java](../backend/cloud-api/src/main/java/com/wanyue/cloud/modules/drive/preview/ExcelPreviewService.java#L39-L85)、[ArchivePreviewService.java](../backend/cloud-api/src/main/java/com/wanyue/cloud/modules/drive/preview/ArchivePreviewService.java#L159-L243)
   - 问题：Gotenberg 转换将最大 200MB 文件多次全量拷贝进堆内存（并发 2 个即可飙升至 1.2–1.6GB）；Excel 预览用 Apache POI DOM 在 Tomcat 线程同步解析且**无大小与并发限制**；`.tar.gz` 解压无压缩比与解压字节上限，ZIP 压缩比校验依赖不可信 Header 字段。

### 2.2 移动端 App 与 iOS 原生

9. **iOS 原生手动上传与后台备份 Token 刷新 Key 不一致 → 切回前台直接强退登录**
   - 位置：[LivePhotoPlugin.swift](../frontend/apps/mobile/ios/App/App/LivePhotoPlugin.swift#L1680)、[LivePhotoPlugin.swift](../frontend/apps/mobile/ios/App/App/LivePhotoPlugin.swift#L3531-L3533)
   - 问题：`NativeManualUploadManager` 刷新 Refresh Token 后写入 `cloudlane.native.backup.tokenRefreshed`，而 JS 侧 `drainNativeBackupCompletions` 读取的是 `cloudlane.native.bgBackup.tokenRefreshed.v1`，导致 JS 仍持有已轮换失效的旧 Refresh Token，下次 401 立刻被踢出登录；且两个 Manager 刷新 Token 未互斥。

10. **iOS 后台 `URLSession` 提前回调 `completionHandler` → 多分片后台上传中途被系统挂起杀死**
    - 位置：[LivePhotoPlugin.swift](../frontend/apps/mobile/ios/App/App/LivePhotoPlugin.swift#L2514-L2578)、[LivePhotoPlugin.swift](../frontend/apps/mobile/ios/App/App/LivePhotoPlugin.swift#L4066-L4159)
    - 问题：`didCompleteWithError` 里只启了无结构化 `Task` 去续传下一片或轮询合并，未持有 `UIBackgroundTask`，`urlSessionDidFinishEvents` 立刻调用系统 `bgSessionCompletion()`，iOS 随即冻结进程，导致后台多片备份和手动上传中断并残留孤儿临时文件。

11. **App 下载大视频/打包 ZIP 全量进 WebView 内存 + Base64 跨桥 → 必现 OOM 白屏闪退**
    - 位置：[downloads.ts](../frontend/apps/mobile/src/stores/downloads.ts#L178-L220)、[download.ts](../frontend/apps/mobile/src/native/download.ts#L15-L32)、[photos/index.vue](../frontend/apps/mobile/src/views/photos/index.vue#L157-L180)
    - 问题：下载 500MB–4GB 视频时整文件读入 JS `Blob`（3 并发时同时占 3 份内存），再逐块转 Base64 过 Capacitor 桥落盘，iOS WKWebView 超过 ~300–600MB 直接被 Jetsam 杀进程；且不走原生 `URLSessionDownloadTask`，锁屏/切后台即断且不可续传。

12. **App 启动锁密码兜底调错接口（调了私密保险箱）且离线永久锁死**
    - 位置：[AppSecurityOverlay.vue](../frontend/apps/mobile/src/components/common/AppSecurityOverlay.vue#L67-L82)、[LivePhotoPlugin.swift](../frontend/apps/mobile/ios/App/App/LivePhotoPlugin.swift#L81-L94)
    - 问题：Face ID 失败后界面提示“输入登录密码解锁”，实际调用的是 `unlockVault()`（校验私密保险箱密码而非登录密码）；且未开通保险箱的用户或**无网络/飞行模式下**，Face ID 一旦失败就永久进不去 App（包括离线文件）。

13. **后台备份大 4K 视频合并超 30 秒会被永久标记为 `SKIPPED` 丢备份**
    - 位置：[LivePhotoPlugin.swift](../frontend/apps/mobile/ios/App/App/LivePhotoPlugin.swift#L2392-L2404)、[LivePhotoPlugin.swift](../frontend/apps/mobile/ios/App/App/LivePhotoPlugin.swift#L2492-L2510)
    - 问题：`finalizeUpload` 轮询 25 次（~30s）超时返回 `""`，调用方把空 `fileId` 当成 `SKIPPED` 写入账本，在 `SKIP` 策略下该视频**永远不会再被备份**。

### 2.3 PC 前台与管理后台

14. **PC 拖拽文件夹上传失效 & 刷新无拦截保护**
    - 位置：[drive/index.vue](../frontend/apps/web/src/views/drive/index.vue#L1154-L1199)、[drive/index.vue](../frontend/apps/web/src/views/drive/index.vue#L1288)
    - 问题：拖拽事件直接读 `dataTransfer.files` 而非递归遍历 `webkitGetAsEntry()`，拖文件夹会传 0 字节或失败；上传队列无 `beforeunload` 提示，误按 F5 静默中断全部传输。

15. **PC 私密空间跨标签页不同步 & 个人中心上传私密文件失败时明文暴露**
    - 位置：[private-session.ts](../frontend/packages/session/private-session.ts#L4-L72)、[UserCenterPanel.vue](../frontend/apps/web/src/components/drive/UserCenterPanel.vue#L491-L518)
    - 问题：Tab A 锁定保险箱，Tab B 仍展示缓存列表与预览；个人中心上传私密文件分两步（先传到普通空间根目录，再调 `setHidden`），第二步失败会导致私密文件暴露在普通空间根目录。

16. **管理后台缺少持久化审计日志与 RBAC 权限分级**
    - 位置：[logs/index.vue](../frontend/apps/admin/src/views/logs/index.vue#L703-L793)、[router/index.ts](../frontend/apps/admin/src/router/index.ts#L6-L11)
    - 问题：“管理审计”页没有持久化记录管理员关键变更（谁在何时改了哪项配置/禁用哪个用户/删了哪个 Redis Key），请求日志仅为 500 条内存环形队列，重启即丢；后台只有单一 `isAdmin` 布尔开关，无法做只读审计员/运维角色隔离。

---

## 三、P1 — 架构不合理、网盘规范偏差与边界故障

### 3.1 认证、会话与分享规范
- **多设备登出与单设备踢下线语义错乱**：单设备吊销不令 Access Token 立即失效（JWT 无 `sessionId`）；单设备退出登录反而会全局递增 `session_version` 把 PC/iOS/Android **全端踢下线**；修改密码/登出不吊销 `private_space_session` 和已签发的 `media_stream` 票据（[AccessTokenFilter.java](../backend/cloud-api/src/main/java/com/wanyue/cloud/common/security/AccessTokenFilter.java#L31-L36)、[WebSessionService.java](../backend/cloud-api/src/main/java/com/wanyue/cloud/modules/auth/service/WebSessionService.java#L165-L179)）。
- **分享与邀请边界漏洞**：接受空间邀请未检查过期时间与空间状态（[ShareService.java](../backend/cloud-api/src/main/java/com/wanyue/cloud/modules/drive/share/ShareService.java#L173-L199)）；移除空间成员不回收其创建的公开分享链；多线程/断点下载会重复扣减分享 `download_count`；`/api/v1/public/live-photo/part` 未放行匿名访问导致公开实况图下载 401（[SecurityConfig.java](../backend/cloud-api/src/main/java/com/wanyue/cloud/common/security/SecurityConfig.java#L96-L97)）；URL Query 透传 `?privateToken=` 和 `?password=` 容易泄漏进 Nginx 日志与历史记录。

### 3.2 上传、存储与多实例架构
- **强单机假设，无法直接水平扩展**：中转分片存本地目录、批量打包 ZIP 存本地临时目录且不清理、SSE 事件中心（`ShareEventHub`/`MessageEventHub`）仅驻留单机 JVM、`UploadCompletionWorker` 使用库级单把 `GET_LOCK` 串行锁导致一个大文件合并阻塞全站所有用户完成上传（[UploadCompletionWorker.java](../backend/cloud-api/src/main/java/com/wanyue/cloud/modules/drive/UploadCompletionWorker.java#L58-L67)）。
- **DB 事务内执行远程 S3 网络 IO**：`DirectUploadService.info`/`fallback`、`UploadService.cancel`/`expireSessions` 在 `@Transactional` + `FOR UPDATE` 内同步调 S3 HTTP，R2 抖动时会瞬间拖垮 20 连接的 HikariCP 连接池。
- **直传跳过 SHA-256 校验 & `FAILED` 会话永久泄漏**：普通直传不校验 `completion_sha256` 且 `blob_object.sha256=NULL` 失去秒传复用能力；合并失败进入 `FAILED` 的任务从不被清理，临时分片/S3 分段永久残留；删除空间后无定时物理清理任务。
- **HLS 原视频临时目录永久双倍占盘**：`StreamingInputProxy` 写入 `data/previews/hls/<versionId>/input/chunk-*.bin` 后从不主动删除（[StreamingInputProxy.java](../backend/cloud-api/src/main/java/com/wanyue/cloud/modules/drive/preview/StreamingInputProxy.java#L138-L169)）。

### 3.3 后台任务、搜索与缓存一致性
- **三处异步流水线崩溃后永久卡死**：`preview_asset` 的 `OFFICE_PDF`/`VIDEO_MP4`、`search_outbox`、`async_job` 均缺少 `PROCESSING`/`RUNNING` 超时租约回收机制，服务重启即永久卡死（[PreviewAssetService.java](../backend/cloud-api/src/main/java/com/wanyue/cloud/modules/drive/preview/PreviewAssetService.java#L95-L110)、[AsyncJobWorkerService.java](../backend/cloud-api/src/main/java/com/wanyue/cloud/modules/ops/AsyncJobWorkerService.java#L36-L71)）。
- **搜索索引静默丢失且未真正使用 Meilisearch**：Tika 不可用时吞异常并把 outbox 标成 `DONE`（永久漏索引）；Meilisearch 同步失败吞异常导致删/藏文件仍残留；`SearchQueryService` 实际仍在做 MySQL `LOCATE(LOWER(...))` 全表扫描（[SearchQueryService.java](../backend/cloud-api/src/main/java/com/wanyue/cloud/modules/drive/search/SearchQueryService.java#L68-L116)）。
- **缓存定时清理破坏 DB 状态与在线播放**：[CacheMaintenanceService.java](../backend/cloud-api/src/main/java/com/wanyue/cloud/modules/ops/CacheMaintenanceService.java#L186-L248) 清理磁盘文件后不更新 `preview_asset` 导致后续预览永久 404；按单文件驱逐可能误删正在播放的 HLS `.ts` 分片。

### 3.4 移动端相册备份、上传与预览可靠性
- **相册账本爆 `localStorage` 5MB 上限 + 每传 1 张全量跨桥同步**：3–6 万张照片的 JSON 账本达 2–4MB，每传一张全量跨桥重写 `ledger.json`，超限后陷入无限重复上传死循环（[photo-backup.ts](../frontend/apps/mobile/src/native/photo-backup.ts#L100-L115)、[photo-backup-runner.ts](../frontend/apps/mobile/src/native/photo-backup-runner.ts#L230)）。
- **前后台备份并发冲突 & 实况照片命名哈希不统一**：切回前台时不暂停在途原生后台任务，且 JS 与 Swift 生成的 Live Photo `stem`/`requestId` 算法不一致，跨前后台过渡会产生重复孤儿 `.heic`/`.MOV`。
- **仅 Wi-Fi / 仅充电约束多处穿透**：后台连续传下一张时不复检条件、PhotoKit 导出允许走蜂窝下 iCloud 原图、中转模式与 `NativeManualUploadManager` 未设置 `allowsCellularAccess = false`。
- **三套上传队列割裂**：`jsQueueItems` / `nativeQueueItems` / `albumTasks` 各自为政，导致相册选取上传遇到同名冲突点击“自动重命名”实际无效果；大文件原生 staging 期间任务列表空白 15–40 秒易诱导重复选择；直传预签名 URL 403 过期未自动续签直接失败。
- **预览器缺陷**：PDF 缩放被 `max-w-full` 压扁变形且 5 页高 DPI Canvas 易 OOM（[MobilePdfPreviewer.vue](../frontend/apps/mobile/src/components/preview/MobilePdfPreviewer.vue#L523-L526)）；离线时打开已缓存图片因 `imageCacheAllowed` 请求失败反而把本地缓存清掉（[MobileImagePreviewer.vue](../frontend/apps/mobile/src/components/preview/MobileImagePreviewer.vue#L349-L363)）；私密空间原生 `AVPlayerViewController` 切后台锁屏后未关闭且继续出声。

### 3.5 PC 前台与管理后台核心流程缺失
- **PC 前台**：不支持**单文件夹下载**（必须多选 ≥2 项才出现打包下载，且打包下载全量进浏览器内存）；单文件“替换”不走分片上传且无进度条；冲突弹窗依赖中文子串 `"同名"` 且对嵌套子目录查错父 ID；多选拖拽只移动 1 项；按 `Delete` 键无二次确认且多选删除无撤销。
- **PC 管理后台**：
  - 关闭公开注册后文案提示“仅管理员可创建账号”，但**后台根本没有创建用户入口**，也没有**单用户配额调整、强制下线、重置密码**（[users/index.vue](../frontend/apps/admin/src/views/users/index.vue#L153-L213)）。
  - **无存储迁移功能**：有对象的存储方案无法删除，也无法迁移下线（[storage/index.vue](../frontend/apps/admin/src/views/storage/index.vue#L492-L501)）。
  - **无 SMTP 测试发信 / OAuth 连通测试**（[auth.vue](../frontend/apps/admin/src/views/settings/auth.vue#L215-L334)）；死信任务无法看完整报错/载荷、不能批量重试或丢弃；孤儿 GC 入口藏在审计页而非存储页，且演练看不到样本路径。

---

## 四、P2 — 性能瓶颈与资源消耗隐患

1. **下载接口同步全量落盘 S3 对象**：普通下载与公开分享下载（[DriveController.java](../backend/cloud-api/src/main/java/com/wanyue/cloud/modules/drive/DriveController.java#L60-L75)、[ShareLinkService.java](../backend/cloud-api/src/main/java/com/wanyue/cloud/modules/drive/sharelink/ShareLinkService.java#L312)）先把整文件从 S3 拉到 `storage-cache` 再回传，极易打爆 512MB 缓存盘并阻塞 Tomcat 线程（应像 `MediaStreamController` 一样直接流式代理或 302 签名直链）。
2. **分类筛选与目录统计全量拉入 JVM 堆**：[DriveService.java](../backend/cloud-api/src/main/java/com/wanyue/cloud/modules/drive/DriveService.java#L426-L525) 无 `LIMIT` 拉全量行在内存筛选/聚合，大空间（5 万+文件）触发严重 GC 或 OOM。
3. **高频 N+1 数据库查询**：[AccessTokenFilter.java](../backend/cloud-api/src/main/java/com/wanyue/cloud/common/security/AccessTokenFilter.java#L33-L40) 每次鉴权打 2 次 DB；`NODE_SELECT` 每行 4 个相关子查询；`listRecent` / `listQuickAccess` 循环查权限。
4. **错误上报同步 `REQUIRES_NEW` 放大雪崩**：[ErrorReportService.java](../backend/cloud-api/src/main/java/com/wanyue/cloud/modules/ops/ErrorReportService.java#L35-L55) 每次 4xx/5xx 同步另开连接写库且无定时清理，DB 慢时反向耗尽连接池。
5. **媒体处理慢速阻塞**：`MediaMetadataWorker` 每 5 秒只处理 1 个文件且全量下载远程视频（500 张照片需 40+ 分钟）；HEIC/RAW 缩略图解码未做下采样且 `heif-convert` 存在 stdout 阻塞泄漏信号量风险；客户端上传的视频预览未校验真实媒体格式。
6. **PC 前端大列表无虚拟滚动 + 缩略图 LRU 驱逐永久白块**：[drive/index.vue](../frontend/apps/web/src/views/drive/index.vue#L1780-L1976) 每行挂 2 个 Radix 菜单组件，数千文件直接卡顿；缩略图达到 180/240 上限被驱逐后因已 `unobserve`，滚回顶部永久空白。
7. **App 相册全库 O(N log N) 重排 & 时间轴无虚拟滚动**：原生后台备份每传一张重扫全相册并排序；照片时间轴返回页面时并发重拉前 20 页；离线缓存整文件单次 Base64 易 OOM 且 PDF 用 `<iframe>` 在 iOS 仅显第一页。
8. **管理后台监控与列表性能**：监控页初次打开同时发 4 个重接口、切后台不暂停轮询；Redis Key 扫描在大库下可能全量阻塞；站内信页无服务端分页；用户页改每页条数触发重复请求。

---

## 五、P3 — 产品交互与工程治理优化

- **PC 前台体验补齐**：支持标准文件管理器交互（单击选中、Shift 连选、方向键导航、Backspace 返回上级、Space 快速预览）；列表排序支持升降序切换；共享中心补齐“复制分享链接”和“修改协作者权限”；任务中心纳入下载任务；拆分 2,330 行的单体 `views/drive/index.vue`；统一全站 `TB` 容量单位格式。
- **App 端标准网盘能力补齐**：补齐 iOS Share Extension（微信/Safari/相册一键存网盘）、文件夹上传、照片多选直接“批量保存到相册”、相册选图上传的速度/剩余时间显示、HEIC 渐进式预览图（目前仅 JPEG 生效）。
- **后端与管理后台治理**：
  - [RequestObservabilityFilter.java](../backend/cloud-api/src/main/java/com/wanyue/cloud/modules/ops/RequestObservabilityFilter.java#L27) 执行顺序在 Security 链之外，导致链路日志里的 `userId` 永远为 `null`。
  - `cloud-worker` 目前为空壳模块，所有重 CPU/IO 任务（FFmpeg、Gotenberg、搜索索引、元数据提取）均与交互 API 共进程竞争资源。
  - 管理后台统一使用 `toast` 反馈、为配置页增加未保存离开提示、清理未注册冗余视图及避免报错文案暴露内部 `gotenbergUrl`/`ffmpegBin` 路径。

---

## 六、三大环境因素风险矩阵

| 环境维度 | 典型场景 | 当前最容易触发的故障链路 |
|---|---|---|
| **网络环境** | 弱网 / Wi-Fi 切 5G / 离线 / R2 抖动 | ① R2 抖动时 `DirectUploadService`/`expireSessions` 事务持锁打爆 HikariCP；② 离线打开已缓存图片反而清空本地缓存；③ 离线+Face ID 失败被启动锁永久锁死；④ 切 5G 后仅 Wi-Fi 开关失效偷跑流量；⑤ 预签名 URL 403 过期导致原生手动上传直接失败。 |
| **客户端环境** | iOS 退后台 / 大 4K 视频 / 5 万张相册 / 浏览器刷新多标签 | ① iOS 后台 `URLSession` 提前 `completionHandler` 杀多片上传；② 后台 Token 刷新 Key 不一致导致切回前台强退；③ 下载 1GB 视频 WKWebView OOM 闪退；④ 5 万张照片爆 `localStorage` 5MB 死循环重传；⑤ PC 刷新无拦截丢队列、私密空间跨 Tab 不同步。 |
| **服务器环境** | 内存紧张 / 磁盘小 / 服务重启 / 多实例集群 | ① Office/Excel/压缩包预览并发触发 JVM OOM；② HLS `input/` 与 S3 孤儿对象持续占满磁盘与账单；③ 重启后 `OFFICE_PDF`/`search_outbox`/`async_job` 永久卡在 `PROCESSING`；④ 多实例部署时中转分片 404、ZIP 404、SSE 丢消息、回收站定时任务竞态误删。 |

---

## 七、建议的分阶段修复路线图

> [!IMPORTANT]
> 建议按“**先止血防丢数据/防崩溃 → 再补齐网盘核心规范 → 最后做性能与体验打磨**”的顺序分 4 个阶段推进，避免一次性大改引入回归。

- **Phase 1（立即止血 · P0 安全与稳定性）**：
  1. 后端：修 `setHidden` 越权、修 `purgeExpiredTrash` 竞态与 `emptyTrash` 私密校验、修 `StorageGcService` S3 物理删除、补配额校验与分享/密码接口限流、限制 Excel/Gotenberg/Archive 内存与炸弹防护。
  2. iOS/App：统一原生 Token 刷新 Key 与互斥锁、修后台 `URLSession` `UIBackgroundTask` 续命、修 `finalizeUpload` 超时误标 `SKIPPED`、修启动锁密码验证接口与离线可用性、将大文件下载改为原生流式 `URLSessionDownloadTask`。
  3. PC：补齐拖拽文件夹递归上传、上传中 `beforeunload` 拦截、私密空间跨 Tab `BroadcastChannel` 同步。

- **Phase 2（核心架构与标准网盘规范 · P1）**：
  1. 后端：改造多端独立 Session 吊销（JWT 携带 `sid`）、移出 DB 事务内的 S3 网络 IO、给 `preview_asset`/`search_outbox`/`async_job` 增加租约超时恢复、清理 HLS `input/` 临时文件、补齐持久化管理操作审计表。
  2. 管理后台：补齐用户创建/单用户配额/强制下线、SMTP 测试发信、死信详情与批量操作、孤儿 GC 移至存储页。
  3. 移动端：将相册账本从 `localStorage` 迁移到 SQLite/原生文件增量同步、统一三套上传队列与 Live Photo 哈希规则、修 PDF 缩放与离线图片缓存。

- **Phase 3（性能与多实例演进 · P2）**：
  1. 下载改为流式/签名直链不落盘、`AccessTokenFilter` 缓存化、`ErrorReportService` 异步化、检索切换至 Meilisearch。
  2. PC 大目录虚拟滚动 + 缩略图驱逐重新观察；App 照片时间轴虚拟化；重媒体任务拆分到 `cloud-worker`。

- **Phase 4（产品体验与打磨 · P3）**：
  - PC 快捷键/单文件夹下载/共享链接复制；App iOS Share Extension/照片批量存相册/HEIC 渐进预览；拆分 `drive/index.vue`。

