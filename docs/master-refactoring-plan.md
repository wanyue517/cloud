# 挽月云盘全局架构重构与全站体验治理总方案

> 本文档在 [全栈架构与功能深度体检报告](./architecture-audit-report.md) 的 P0–P3 缺陷清单基础上，进一步从**全局复用、前端组件库化、后端严格 MVC 分层与模块化、前台零技术术语**四个大局维度出发，形成可按阶段顺序落地的总改造设计方案。  
> **实施原则**：确认本方案后，严格按 Phase 1 → Phase 5 顺序逐阶段改造并每阶段全量编译/测试验收。

---

## 一、全局五大治理原则

1. **安全与数据一致性优先（P0 先行）**：先堵住越权、误删、S3 泄漏、OOM 崩溃、iOS 强退与离线锁死，再做结构重构。
2. **前后端核心能力单一真源（Single Source of Truth）**：同类业务（私密与普通文件、多端 API、上传/下载/备份引擎、工具函数）必须收口到统一模块，禁止复制粘贴各自实现。
3. **前端组件库化（严禁重复造轮子）**：PC 前台与管理后台全面使用 `@repo/ui`（基于 `reka-ui` / shadcn-vue），缺失的通用原子组件统一沉淀到 `@repo/ui`；移动端统一使用 `konsta-vue` / 共享组件。
4. **后端严格 MVC + 按领域边界分包**：Controller 只做参数校验与协议适配，**零 SQL、零 `JdbcTemplate`、零跨 Controller 调用**；所有模块统一按 `controller / service / repository / model / worker` 划分目录，消除根目录大杂烩。
5. **前台 100% 用户视角（零架构/技术黑话）**：PC 前台、移动端 App 以及后端返回给普通用户的错误提示中，**严禁出现** `S3 / R2 / 直传 / 中转 / 分片 / 会话 / 持久化 / SHA-256 / 指纹 / Gotenberg / FFmpeg / Outbox / 派生资源 / 节点 ID / MIME / HTTP 状态码 / 凭证 / 沙箱 / Origin` 等任何后端或技术术语；所有提示必须直接对应用户能理解的操作意图。

---

## 二、后端严格 MVC 分层与模块化重构方案

### 2.1 当前核心架构违例清单
1. **6 个 Controller 直接注入 `JdbcTemplate` 写原生 SQL（严重违背 MVC）**：
   - `modules/drive/AdminController.java`（851 行，**48 处 SQL**，无 `AdminService`）
   - `modules/drive/AccountController.java`（184 行，10 处 SQL）
   - `modules/auth/controller/OAuthLoginController.java`（177 行，9 处 SQL + Controller 标 `@Transactional`）
   - `modules/ops/AdminOpsController.java`（164 行，7 处 SQL）
   - `modules/drive/SystemAssetController.java`（114 行，5 处 SQL）
   - `modules/drive/PublicSiteController.java`（44 行，4 处 SQL）
2. **Controller 之间互相注入 & 伪造 `Authentication`**：
   - `ShareLinkController` 直接 `@Autowired` 注入 `PreviewController`、`LivePhotoController`、`MediaStreamController`，并手造 `UsernamePasswordAuthenticationToken` 跨 Controller 调用。
   - `PreviewController`（397 行，注入 10 个 Bean）与 `MediaStreamController`（248 行）内嵌大量存储路由、流式 Range 与媒体判断逻辑。
3. **包根目录大杂烩 & 无 Repository 层**：
   - `modules/drive/` 根目录混放了 5 个不同领域：`AccountController`（账号）、`AdminController`（管理）、`PublicSiteController`/`SystemAssetController`（站点资源）、`Upload*`（上传）、`Drive*`/`LocalStorage`（网盘核心）。
   - `drive/preview/`（21 个文件）、`drive/search/`、`drive/share/`、`drive/sharelink/`、`drive/personal/`、`message/`、`ops/` 均为扁平目录，Controller/Service/Worker/Model/Filter 混放。
   - `cloud-worker` 目前为空壳（仅 3 个占位类），所有重 CPU/IO 异步任务均挤在 `cloud-api` 进程内。

### 2.2 目标目录结构与分层规范
严格对齐 `modules/auth`、`modules/space`、`modules/sys` 的分层模式，按领域边界拆分为清晰模块：

```text
com.wanyue.cloud
├── common/
│   ├── security/            # AccessTokenFilter, PrivateTokenFilter, TraceFilter, SecurityContextUtil(统一获取当前userId)
│   ├── util/                # TimeUtils(统一toIsoUtc), HashUtils(统一sha256Hex), MediaTypeUtils(统一MIME/扩展名), FileCleanupUtils
│   └── exception/           # BizException, GlobalExceptionHandler(屏蔽技术细节)
└── modules/
    ├── auth/                # 认证、登录、OAuth(拆分OAuthLoginService)、WebSession
    ├── account/             # 个人资料、改密、设备管理(从 drive/AccountController 迁出，拆 controller/service/repository/model)
    ├── site/                # 公开站点配置、系统静态资源(从 drive/PublicSiteController & SystemAssetController 迁出)
    ├── drive/               # 网盘核心（节点、目录树、回收站、版本、收藏、配额）
    │   ├── controller/      # DriveController, VersionPinUndoController, PersonalAndBatchController
    │   ├── service/         # DriveNodeService, DriveQuotaService, DriveTrashService, DriveAccessService(统一权限/私密校验), VersionPinUndoService, BatchTransferService
    │   ├── repository/      # FileNodeRepository, SpaceAccessRepository, BlobRepository
    │   └── model/           # DTO / VO / Records
    ├── upload/              # 上传域（从 drive/ 独立）
    │   ├── controller/      # UploadController
    │   ├── service/         # UploadSessionService, DirectUploadService
    │   ├── repository/      # UploadSessionRepository
    │   ├── worker/          # UploadCompletionWorker
    │   └── model/
    ├── storage/             # 存储抽象与路由（从 drive/storage 提升，移除冗余 LocalStorage.java）
    ├── preview/             # 媒体预览与缩略图（拆分 controller/service/parser/worker/model）
    │   ├── controller/      # PreviewController, MediaStreamController, HlsMediaController, LivePhotoController, MediaTimelineController
    │   ├── service/         # PreviewOrchestrationService(承接Controller内编排), MediaStreamService, ThumbnailService, PreviewAssetService, LivePhotoService, VideoStreamingService, ExcelPreviewService, ArchivePreviewService, MediaTimelineService
    │   ├── parser/          # MotionPhotoReader, MotionPhotoWriter, MediaMetadataExtractor, VideoContainerInspector, StreamingInputProxy
    │   └── worker/          # MediaMetadataWorker
    ├── share/               # 空间共享、文件夹共享、公开分享链接（合并 share & sharelink，消除跨Controller注入，统一调用 preview/service）
    ├── search/              # 全文检索（controller/service/worker/model）
    ├── message/             # 站内信与事件推送（controller/service/hub/model）
    └── admin/               # 管理后台与运维监控（合并 AdminController + ops/）
        ├── controller/      # AdminDashboardController, AdminUserController, AdminStorageController, AdminTaskController, AdminSettingsController, AdminAuditController, AdminMonitorController
        ├── service/         # AdminUserService, AdminStorageService, AdminTaskService, AdminSettingsService, AdminAuditService(新增持久化审计), ServerMonitorService, StorageGcService, CacheMaintenanceService, SystemPolicyService
        ├── repository/      # AdminAuditLogRepository, ...
        └── worker/          # AsyncJobWorkerService
```

### 2.3 后端公共逻辑统一抽离
| 重复逻辑 | 现状 | 统一收口方案 |
|---|---|---|
| **UTC 时间格式化** | 8+ 个文件各自写 `toIsoUtc` / `toIso` / `toUtcIso` | 收口至 `common/util/TimeUtils.toIsoUtc()` |
| **SHA-256 哈希** | 10+ 处各自 `MessageDigest` + 跨领域静态调 `ShareLinkService.sha256Hex` | 收口至 `common/util/HashUtils.sha256Hex()` |
| **当前用户 ID 提取** | 10 个 Controller 重复定义 `user(Authentication)` | 收口至 `common/security/SecurityContextUtil.currentUserId()` |
| **MIME 与媒体类型判定** | `MediaStreamController`、`ShareLinkController`、`PreviewController`（内部竟有两套不一致正则）、`ThumbnailService` 各自维护 | 收口至 `common/util/MediaTypeUtils` |
| **空间与私密权限校验** | `space_member` SQL 散落 20+ 处，导致 `setHidden` / `emptyTrash` 漏校验 | 收口至 `DriveAccessService`（统一 `requireSpaceAccess` / `requireOwner` / `requireHiddenAccess`） |
| **存储与临时文件操作** | 14+ 处零散 `Files.deleteIfExists`，冗余 `LocalStorage.java` | 删除 `LocalStorage.java`，统一走 `StorageRouterService` 与 `FileCleanupUtils` |

---

## 三、前端逻辑复用与组件库化方案

### 3.1 碎片化与重复业务逻辑统一收口

| 领域 | 现状问题 | 统一复用方案 |
|---|---|---|
| **API Client & DTO 类型** | `apps/web/src/api/*` 与 `apps/mobile/src/api/*` 1:1 重复编写 1,000+ 行接口封装与 30+ 个 DTO；`useSiteConfig` 和 SSE 退避重连各写两套 | 充实 `@repo/api-client`（`driveApi`, `shareApi`, `authApi`, `accountApi`, `siteConfigApi`, `subscribeSseWithBackoff`），Web 与 Mobile 直接复用同一份强类型客户端 |
| **通用工具函数** | `formatBytes`/`formatSize`/`formatDateTime` 在 Web(10) + Admin(5) 共 15 个文件重复定义（且部分漏 `TB`）；`e instanceof Error ? e.message : ...` 散落 30+ 处 | 全部删掉本地副本，统一使用 `@repo/drive-core/format` 与 `@repo/drive-core/errors` 的 `normalizeErrorMessage`；清理 `apps/web/src/lib/*` 下的 1 行透传壳文件 |
| **上传引擎与冲突处理** | 全站 4 套分片/直传上传实现；冲突检测与解决逻辑在 PC 与 Mobile 各写一套，且依赖中文子串 `"同名"` | 在 `@repo/drive-core` 统一上传协议引擎（结构化冲突错误码 `FILE_NAME_CONFLICT` + 显式上传阶段枚举 `preparing / uploading / finalizing / completed`） |
| **下载与实况图轮询** | `web/src/lib/download-node.ts` 与 `mobile/src/lib/download-node.ts` 重复 90×1500ms 轮询逻辑，且 Mobile H5 漏了直链下载优化 | 收口到 `@repo/drive-core/download-node.ts`，通过平台适配器注入保存动作（浏览器下载 / iOS 原生 `URLSessionDownloadTask` / 保存到相册） |
| **PC 私密与普通文件割裂** | `UserCenterPanel.vue` 单独写了私密上传（绕过主队列且两步上传易泄密）、单独目录选择器、单独回收站 | **彻底移除 `UserCenterPanel` 内的重复上传/目录选择/回收站实现**，私密空间上传统一走主 `uploadQueue`（支持上传时直接传 `hidden=true` 原子入库），回收站与目录树统一复用主工作台组件 |
| **Mobile 三套上传队列割裂** | `stores/uploads.ts` 拼凑 `jsQueueItems` + `nativeQueueItems` + `albumTasks` 3 套队列，导致相册上传冲突解决失效、无速度/ETA、切后台易断 | 统一抽象任务调度接口（`TransferTaskAdapter`），相册选取上传也统一接入原生后台 `URLSession` 或统一状态机，冲突解决、速度、ETA、进度展示完全一致 |
| **JS 与 Swift 备份双套逻辑** | JS 跑前台备份 + Swift 跑后台备份（1,250 行），两套 Live Photo 哈希/命名不一致且每传 1 张全量同步 `localStorage` 账本 | 统一 Live Photo `stem`/`requestId` 确定性算法；账本下沉至原生 SQLite/文件增量写入，JS 仅做轻量状态订阅，消除 5MB `localStorage` 爆仓与前后台重复上传 |
| **预览解析与缩略图缓存** | Web 与 Mobile 重复实现 Markdown/KaTeX/Mermaid 渲染、Archive 目录树解析、缩略图 LRU 缓存 | 抽离 `@repo/drive-core/markdown`、`@repo/drive-core/archive-tree`、`@repo/drive-core/thumb-cache` 共享复用 |

### 3.2 前端组件库化改造清单（`@repo/ui`）

1. **立即用现有 `@repo/ui` 组件替换手写原生控件**：
   - `apps/web/src/components/drive/UploadConflictDialog.vue:167`：原生 `<input type="checkbox">` → `@repo/ui/checkbox`
   - `apps/web/src/components/drive/PrivateLockPanel.vue:26-45`：手写 `role="dialog"` + `trapFocus` + 原生 `<input>`/`<button>` → `@repo/ui/dialog` + `@repo/ui/input` + `@repo/ui/button`
   - `apps/web/src/views/drive/index.vue:1768,1775,1854,1896`：行内原生 `<input>` → `@repo/ui/input`
   - `apps/admin/src/layout/AdminLayout.vue:125`：手写 `fixed inset-0` 侧边栏遮罩 → `@repo/ui/sheet`
2. **在 `@repo/ui` 新增 8 个标准组件（基于 `reka-ui` / shadcn-vue），替换全站 100+ 处手写片段**：
   - **`Tabs`**（`reka-ui` `TabsRoot/List/Trigger/Content`）→ 替换 Web 8 处 + Admin 3 处手写 Tab 栏
   - **`Table`**（`Table/Header/Body/Row/Head/Cell`）→ 替换 Web 5 处 + Admin 12 处原生 `<table>`
   - **`Progress`**（`reka-ui` `ProgressRoot/Indicator`）→ 替换 Web 4 处 + Admin 5 处手写进度条 `div`
   - **`Badge`**（统一语义色 variant：`default / secondary / success / warning / destructive / outline`）→ 替换 15 个文件手写状态胶囊
   - **`Card`**（`Card/Header/Title/Description/Content/Footer`）→ 替换 24 个文件重复的 `rounded-xl border bg-card`
   - **`Alert`**（统一提示横幅，并规范 Admin 页面与 Toast 的边界）→ 替换 20 个文件手写错误/成功提示条
   - **`RadioGroup`**（`reka-ui` `RadioGroupRoot/Item`）→ 替换 `MoveDialog.vue:185-186` 原生 `<input type="radio">`
   - **`EmptyState`** → 统一 Web / Admin 18+ 处手写空态与加载态

---

## 四、前台零技术/架构术语整改规范（用户视角文案全量对照）

> **铁律**：普通用户在 PC 前台、Mobile App 看到的任何标签、按钮、状态、Toast、弹窗与后端报错，**绝不出现**底层技术词；仅在 **PC 管理后台（面向运维管理员）** 中保留必要的系统/运维术语。

### 4.1 高频禁用词与标准替换规范
| 禁止在前台出现的词 | 标准用户语言替换 |
|---|---|
| `分片` / `分片进度` / `临时分片` / `备份分片` | `上传进度` / `未完成文件` / `临时文件` |
| `直传` / `对象直传` / `后端中转` / `直传回退` | **不向用户展示传输方式**；失败切换时提示 `上传通道异常，正在自动切换线路重试…` |
| `服务端会话` / `持久化上传会话` / `活跃会话` / `刷新会话` | `云端上传记录` / `已登录设备` / `登录状态` |
| `SHA-256` / `哈希` / `指纹` / `增量指纹` | `文件内容校验` / `已备份记录` |
| `节点 ID` / `用户 ID` / `修订版本 r3` / `MIME 类型` | 移除内部 ID（或改为 `文件编号`/`账号`）、`第 3 版`、`文件类型` |
| `Gotenberg` / `转换服务` / `流式` / `解码失败` / `安全沙箱` | `在线预览服务` / `在线播放` / `无法显示，请重试或下载原件` / `安全预览模式` |
| `派生资源` / `存储实例` / `对象存储` / `压缩炸弹` / `归档条目` | `预览文件` / `云端存储` / `文件存在安全风险，暂不支持在线解压` / `压缩包内容` |
| `HTTP 403/404/500` / `JSON` / `CORS` / `Origin` / `同源` / `HTTPS` / 裸 `e.getMessage()` | 统一转换为可操作的自然中文提示（如 `网络连接异常，请稍后重试`、`服务器地址`、`数据格式异常`） |
| `原生模块` / `原生插件` / `按块读取` / `凭证` / `令牌` | `当前设备暂不支持…` / `读取本地文件失败` / `快速解锁` / `登录状态` |

### 4.2 分端整改覆盖范围（已全部定位行号）
1. **后端用户态报错（35+ 处）**：整改 `DriveService`、`UploadService`、`DirectUploadService`、`PreviewController`、`PreviewAssetService`、`ExcelPreviewService`（禁止拼接 `e.getMessage()`）、`ArchivePreviewService`、`OAuthLoginController`（禁止拼接 `e.getMessage()`）、`LivePhotoService`、`StorageRouterService`（禁止拼接 `S3` + `e.getMessage()`）、`AccountController`、`GlobalExceptionHandler`；同时**彻底移除 `PreviewAssetService` / `ExcelPreviewService` 向用户暴露内部 `gotenbergUrl` 与 `ffmpegBin` 路径**。
2. **共享 `@repo/drive-core`（10+ 处）**：整改 `direct-upload.ts`、`upload-queue.ts`（同时将 `item.message === '正在合并与校验'` 改为显式状态阶段枚举，避免改文案破坏逻辑）、`media-playback.ts`、`video-streaming.ts`。
3. **PC Web（45+ 处）**：重点清理 `TaskCenterPanel.vue`（去掉“对象直传/中转”列、去掉分片数展示、改为“云端上传记录”）、`UserCenterPanel.vue`、`drive/index.vue`（文件详情隐藏节点 ID/修订版本）、`ShareLinkDialog.vue`、`share/public.vue`、`OfficePreviewer.vue`、`VideoPreviewer.vue`、`UnsupportedPreviewer.vue`。
4. **Mobile App（45+ 处）**：重点清理 `TransferTasksPanel.vue`（“服务端”→“云端记录”、去掉分片数与直传字样）、`MobileOfficePreviewer.vue`（去掉 `Gotenberg`）、`MobileImagePreviewer.vue`（去掉 `HTTP ${res.status}`）、`MobilePdfPreviewer.vue`、`MobileVideoPreviewer.vue`、`settings/security.vue`、`settings/cache.vue`、`settings/server.vue`（去掉 `Origin`/同源/H5）、`offline/index.vue`、`native/biometric.ts`、`native/live-photo.ts`、`SectionShellView.vue`（去掉 `当前路由` 展示）。

---

## 五、分阶段总改造实施路线图（按顺序执行）

> 每个阶段完成后均执行对应模块编译、单测与构建验收，确认无回归后再进入下一阶段。

### Phase 1：安全止血与 P0 严重 Bug 清零（最高优先级）
- **1.1 后端安全与数据一致性**：
  - 修复 `DriveService.setHidden` 越权（强制 `OWNER`）、`purgeTrashNode`/`emptyTrash` 私密校验。
  - 修复 `StorageGcService.purgeExpiredTrash` 误删已恢复文件竞态（事务 + `AND deleted_at IS NOT NULL` + 分布式锁）；修复 `StorageGcService.scanAndCollect` 真实删除 `S3/R2` 物理对象并加 `FOR UPDATE` 行锁。
  - 补全 `COPY` / `restoreVersion` 配额检查、共享空间按所有者扣配额、并发上传锁 `sys_user` 行。
  - 修复邮箱登录并发绕过锁定；为公开分享提取码、密码验证、保险箱重置增加速率限制与锁定。
  - 加固 Office(Gotenberg 流式转发)、Excel(体积上限 + 并发信号量)、Archive(真实解压字节流上限 + 并发信号量) 防 OOM 与炸弹。
  - 修复私密空间文件落盘缓存隔离/锁屏或删除即清，私密文件直链改走可吊销短时效代理或受控流。
- **1.2 iOS / Mobile App 稳定性止血**：
  - 统一 `LivePhotoPlugin.swift` 中 `NativeManualUploadManager` 与 `NativeBackgroundBackupManager` 的 Token 刷新 Key 并加互斥锁，消除切回前台强退。
  - 修复后台 `URLSession` 在异步 `Task` 完成前过早释放 `bgSessionCompletion`，引入 `UIBackgroundTask` 保护。
  - 修复 4K 视频后台 `finalizeUpload` 超 30s 被误标 `SKIPPED` 永久漏备。
  - 修复 `AppSecurityOverlay` 密码兜底调用 `unlockVault` 导致离线/无保险箱用户永久锁死。
  - 将 App 大文件下载改造为 iOS 原生 `URLSessionDownloadTask` 流式落盘，根治 WebView OOM 闪退。
- **1.3 PC 端数据安全止血**：
  - 修复 PC 拖拽文件夹递归上传（`webkitGetAsEntry`）；增加上传中 `beforeunload` 离开确认。
  - 增加私密空间跨标签页 `BroadcastChannel` 锁定同步；消除 `UserCenterPanel` 两步上传私密文件泄密风险（直接并入主队列原子上传）。

### Phase 2：后端严格 MVC 重构与核心架构规范补齐
- **2.1 后端 MVC 与目录规范化**：
  - 抽离 `TimeUtils`、`HashUtils`、`SecurityContextUtil`、`MediaTypeUtils`、`DriveAccessService`、`FileCleanupUtils`；删除冗余 `LocalStorage.java`。
  - 彻底清空 6 个 Controller 中的 `JdbcTemplate` / SQL（拆出 `Admin*Service`、`AccountService`、`OAuthLoginService`、`SiteAssetService`、`PreviewOrchestrationService`）；消除 `ShareLinkController` 跨 Controller 注入。
  - 按 `controller / service / repository / model / worker` 规整 `drive / upload / account / site / preview / share / search / message / admin` 目录边界。
- **2.2 核心网盘规范补齐**：
  - 多端独立 Session 吊销（JWT 携带 `sid`，单设备登出不再全端踢下线；改密/登出同步吊销私密会话与媒体票据）。
  - 将 S3 网络 IO 彻底移出 `@Transactional` 数据库事务，消除弱网/R2 抖动拖垮 HikariCP。
  - 修复 `preview_asset`、`search_outbox`、`async_job` 崩溃后 `PROCESSING/RUNNING` 租约超时自动恢复；修复 HLS `input/` 临时原视频清理；修复 `CacheMaintenanceService` 清理缓存时同步更新 DB 状态并原子保护活跃 HLS 目录；修复 `FAILED` 上传会话定期清理与删除空间物理回收。
  - 修复分享邀请过期校验、移除成员回收分享链、公开实况图匿名放行、Range 下载不重复扣下载次数、移除 URL Query 透传敏感 Token/密码。
  - 落地持久化 **管理员操作审计表**（`sys_admin_audit_log`），记录操作人、动作、目标、变更摘要与 TraceId；修复 `RequestObservabilityFilter` 顺序使 `userId` 正常落库。

### Phase 3：全站前台文案去技术化 & 前端复用与组件库化
- **3.1 全站零技术术语整改**：
  - 按第四章清单全量整改后端用户态 `BizException`、`@repo/drive-core`（状态机枚举化）、PC Web、Mobile App 全部 135+ 处技术/架构文案。
- **3.2 前端公共层统一复用**：
  - 充实 `@repo/api-client`，收口 Web 与 Mobile 重复 API 客户端、DTO、`useSiteConfig`、SSE 重连、`download-node`、Markdown/Archive 解析与缩略图缓存；清理 15 处重复 `formatBytes` 与 30+ 处手写错误提取。
  - 移除 `UserCenterPanel` 重复的私密上传/目录选择器/回收站逻辑，统一复用主工作台能力。
  - 移动端统一 `uploads.ts` 三套上传队列，修复相册上传冲突解决与大文件 staging 不可见问题；将相册账本迁出 `localStorage` 并统一 JS/Swift Live Photo 哈希算法、补全仅 Wi-Fi/仅充电全链路校验、修复 PDF 缩放变形与离线图片缓存误清。
- **3.3 `@repo/ui` 组件库化**：
  - 在 `@repo/ui` 新增 `Tabs / Table / Progress / Badge / Card / Alert / RadioGroup / EmptyState`，并替换 Web 与 Admin 中全部手写原生控件与重复模板片段。

### Phase 4：管理后台运维闭环 & 性能优化
- **4.1 管理后台补齐标准运维能力**：
  - 用户管理新增：管理员创建用户、单用户配额查看与调整、强制下线、重置密码、基础角色权限分级（超级管理员 / 运维 / 只读审计）。
  - 系统设置新增：SMTP 发送测试邮件、OAuth 配置校验、表单未保存离开提醒。
  - 存储管理新增：孤儿 GC 入口迁回存储页（支持指定存储方案、可配宽限期、演练样本列表）、存储对象迁移任务。
  - 后台任务新增：死信任务完整报错/载荷查看、批量重试与丢弃。
  - 管理审计接入持久化操作日志；站内信接入服务端分页与撤回；修复监控页切后台暂停轮询与 Redis 扫描上限保护。
- **4.2 全链路性能优化**：
  - 普通下载与公开分享下载改为流式透传/签名直链（不再同步全量落盘缓存）。
  - 分类查询与目录统计改为 SQL 聚合/分页，消除大空间全量拉堆内存；`AccessTokenFilter` 热点态短时缓存；`ErrorReportService` 异步批量写入并定时清理；全文检索切换至 Meilisearch。
  - `MediaMetadataWorker` 批量并发化 + 流式头部探测；HEIC/RAW 缩略图下采样与 `heif-convert` 防挂死。
  - PC 主文件列表虚拟滚动 + 单例浮动菜单 + 缩略图驱逐后自动重新观察；Mobile 照片时间轴虚拟滚动 + 离线 PDF 复用 `MobilePdfPreviewer`。
  - 启用 `cloud-worker` 独立进程承接重媒体/转码/搜索索引/GC 异步任务，与 `cloud-api` 交互流量隔离。

### Phase 5：PC & App 桌面/移动端标准体验打磨
- **PC 前台**：支持单文件夹下载与流式 ZIP、桌面标准交互（单击选中 / Shift 连选 / 方向键 / Backspace / Space 预览 / Delete 二次确认）、排序升降序、共享中心一键复制链接与改权限、文件替换走分片上传带进度条、拆分 2,330 行单体 `views/drive/index.vue`。
- **Mobile App**：照片多选直接“批量保存到系统相册”、HEIC 渐进式预览、文件夹上传、iOS Share Extension（其他 App 一键存挽月云盘）。

---

## 六、待确认事项

请审阅本方案后确认以下两点即可启动实施：
1. **是否按 Phase 1 → Phase 5 顺序逐阶段推进**（每阶段完成后验证并提交，确保主干始终可构建、可部署）？
2. **关于 Phase 2 的后端分包重构**：由于涉及大量类路径迁移（如 `AdminController` / `AccountController` / `Upload*` 移出 `modules/drive/` 根目录），接口 URL 路径将**保持 100% 向后兼容不变**，仅调整 Java 内部包结构与分层，确认按此规范执行即可。
