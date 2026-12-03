# 挽月云盘（Cloudlane）全栈性能排查报告

> 基于当前分支 `feat/mobile-moonlight-ui` 代码逐行核验，按 **体感收益 / 影响面** 分为 **P0（立竿见影）**、**P1（高收益）**、**P2（中长期优化）** 三个梯队。

---

## 一、P0 级（最影响流畅度、吞吐与内存，建议优先改造）

### 1. 移动端前端（iOS / Android / H5）

| # | 问题 | 代码位置 | 影响 | 优化方案 |
|---|---|---|---|---|
| **M1** | **IndexedDB 媒体/缩略图缓存每次写入全表反序列化所有 `ArrayBuffer`，每次读取重写整份二进制** | `frontend/apps/mobile/src/lib/media-cache.ts:99-137, 183-195`；`frontend/apps/mobile/src/lib/thumb-cache.ts:95-135` | 缓存上限 256 MiB 下，每写一张图就通过 `openCursor()` 把几十~上百 MB 的二进制全部拉进 JS 堆只为累加 `bytes`；每次命中还重写整份 `ArrayBuffer`。直接导致滑动卡顿、GC 抖动和 iOS WKWebView 闪退（OOM）。 | 将轻量元数据（`key/category/bytes/lastAccessed`）拆到独立 `meta` store，`blobs` store 只在真正存取二进制时访问；`pruneToLimit` 改为每 N 次写入或空闲防抖执行。 |
| **M2** | **冷启动串行清空持久缩略图缓存 + 串行桥接 + 重复请求 `/v1/me`** | `frontend/apps/mobile/src/main.ts:43-48`、`frontend/apps/mobile/src/lib/thumb-cache.ts:219-224`、`frontend/apps/mobile/src/views/home/index.vue:84-86` | 每次冷启动都删一次 Cache Storage + 清空 `cloudlane-thumb-cache-v1` IndexedDB，且串行等待原生存储；首屏挂载后首页又强制再发一次 `fetchUserProfile(true)`。 | 旧缓存清理改为一次性 `localStorage` 迁移标记且不阻塞启动；`hydrateNativeTokenStorage` 与 `hydrateServerOriginFromNative` 并行 `Promise.all`；首页首次激活复用已拉取的资料。 |
| **M3** | **每次切目录/排序/筛选都全量分页拉取空间所有收藏** | `frontend/apps/mobile/src/views/files/index.vue:391-407, 426` | `loadDirectory(true)` 无条件循环 `page=1..N` 串行拉取整个空间的收藏列表，进出文件夹/切排序/切 Tab 都会重复全量请求。 | 仅在 `spaceId !== favoriteSpace` 或超出 TTL 时拉取；更彻底的做法是后端 `/nodes` 直接返回 `favorite` 字段。 |
| **M4** | **切换底部 Tab 无条件全量刷新（抵消 `<KeepAlive>`）** | `frontend/apps/mobile/src/views/home/index.vue:84-86`、`files/index.vue:597-603`、`shared/index.vue:109-115`、`me/index.vue:45-47` | 每次切 Tab 触发 4~10+ 次请求：文件页会并行重拉已加载的 `1..N` 页 + `stats` + `ancestors` + 全部收藏；共享页每次断开重连 SSE。 | `onActivated` 增加 30~60s 过期节流或脏标记；SSE 提升到 Layout/Store 级保活，不随 Tab 切换重连。 |

---

### 2. 后端与数据库（Spring Boot + MySQL + 存储）

| # | 问题 | 代码位置 | 影响 | 优化方案 |
|---|---|---|---|---|
| **B1** | **每个认证请求直打 MySQL 2 次（`AccessTokenFilter` 无缓存）** | `backend/cloud-api/src/main/java/com/wanyue/cloud/common/security/AccessTokenFilter.java:33-40` | 每次 API、缩略图、分片上传、HLS 切片请求都要查 `sys_user + auth_user_security` 与 `auth_user_role + auth_role`。一屏 50 张缩略图就会产生 100+ 次鉴权 SQL。 | 用 Redis / 本地短 TTL（30~60s）缓存 `userId -> {status, sessionVersion, roles}`，改密/登出/改角色/禁用账号时主动驱逐。 |
| **B2** | **云端相册时间线全库扫描 + Filesort + 深分页 `OFFSET` + 每页 `COUNT(*)`** | `backend/cloud-api/src/main/java/com/wanyue/cloud/modules/drive/preview/MediaTimelineService.java:78-109` | `WHERE` 和 `ORDER BY` 使用 `COALESCE(...)` / `SUBSTRING_INDEX(...)` 跨 3 表计算，索引完全失效；每行还附带 4 个相关子查询，并执行完整 `COUNT(*)`。照片数上万时线性变慢。 | 在 `media_metadata` 冗余 `effective_taken_at` / `media_type` / `is_live_photo` / `is_visible` 并建联合索引 `(space_id, is_visible, media_type, effective_taken_at DESC, node_id DESC)`；改游标分页，用 `LIMIT pageSize+1` 替代每页 `COUNT(*)`。 |
| **B3** | **核心表缺失关键索引（秒传校验与 GC 触发 3 表全表扫描）** | `backend/cloud-api/src/main/java/com/wanyue/cloud/modules/drive/DriveService.java:940-949`、`backend/cloud-api/src/main/resources/db/migration/V4__create_drive_core.sql:7-32` | `blob_object(sha256, size_bytes)`、`file_version(blob_id)`、`file_node(current_version_id)` 及 `(space_id, parent_id, deleted_at, node_type, name)` 均无索引。每次上传初始化秒传校验与 GC 都会全表扫描。 | 新增 Flyway 迁移补齐上述 5 组核心联合索引（含 `upload_session(user_id, status, last_activity_at)`）。 |
| **B4** | **上传网络/磁盘 I/O 写在 `@Transactional` 和 `FOR UPDATE` 行锁内** | `backend/cloud-api/src/main/java/com/wanyue/cloud/modules/drive/UploadService.java:308-349`、`DriveService.java:861-871` | `UploadService.chunk` 先 `FOR UPDATE` 锁行再接收高达 64 MB 分片流并算 SHA-256，导致同文件并发分片被迫串行且长时间占用 HikariCP 连接；直传 `DriveService.upload` 全程锁 `space` 行阻塞整个空间写入。 | 先无锁校验会话 -> 事务外写临时文件并算哈希 -> 短事务原子重命名并更新 `last_activity_at`；`DriveService.upload` 去掉外层 `@Transactional`，把 `prepareUpload` 移出事务。 |
| **B5** | **每次 `/v1/me` 和上传都做 4 表全量 `SUM(size_bytes)` 算配额** | `backend/cloud-api/src/main/java/com/wanyue/cloud/modules/drive/DriveService.java:33-42`、`AccountController.java:111` | 每次拉取用户信息与每次上传最多 3 次全量汇总该用户所有文件及历史版本字节数。 | 在 `space` 表维护物化 `used_bytes`（或在 Redis 按 `userId` 缓存并在上传/删除/清理时失效）。 |
| **B6** | **S3 下载先整文件落盘到 2 GB 本地缓存，再判断 `304 Not Modified`** | `backend/cloud-api/src/main/java/com/wanyue/cloud/modules/drive/DriveController.java:60-74`、`StorageRouterService.java:197-218` | 大文件下载前必须等服务端从 S3 完整下完到本地磁盘才能发第一个字节，且 304 缓存命中也浪费整文件拉取与缓存淘汰扫描。 | 先查元数据判断 `checkNotModified(etag)`；S3 文件改为 `302` 预签名直链或 `openRange` 流式透传。 |

---

### 3. PC 端与管理后台前端（`web` & `admin`）

| # | 问题 | 代码位置 | 影响 | 优化方案 |
|---|---|---|---|---|
| **W1** | **PC 文件列表每行挂载 2 个 Reka-UI 菜单实例 + 勾选触发整页重渲染** | `frontend/apps/web/src/views/drive/index.vue:1542-1735` | 100 行目录会挂载约 200 个菜单 Provider 实例；勾选 1 项就重渲染 2000+ 行主视图并逐行重算日期与权限。 | 将右键菜单与更多菜单提升为全局单例，文件行拆分为带 `v-memo` 的子组件。 |
| **W2** | **PC 缩略图 Object URL 仅切空间时释放 + 无视口懒加载 + 无缓存** | `frontend/apps/web/src/views/drive/index.vue:738-820`、`frontend/apps/web/src/lib/thumb-cache.ts:7-9` | 同空间内浏览多个目录会持续累积成百上千个未释放的 `Blob URL`；一次进目录会并发请求整页 100 项（含屏外）。 | 引入有界 LRU（约 150~200 项，切换目录自动回收）+ `IntersectionObserver` 按需加载。 |
| **W3** | **全量导入 `highlight.js`（190+ 语言）且 `ExcelPreviewer` 静态拉入 `pdfjs-dist`** | `frontend/apps/web/src/components/drive/preview/MarkdownPreviewer.vue:5`、`TextCodePreviewer.vue:3`、`ExcelPreviewer.vue:7` | 打开代码/Markdown 预览加载 ~900 KB+ 未压缩语言包；打开 Excel 表格会连带下载整个 `pdfjs-dist`。 | 改用 `highlight.js/lib/core` 按需懒加载语言；`OfficePreviewer` / `PdfPreviewer` 改 `defineAsyncComponent`；配置 `manualChunks`。 |
| **W4** | **批量上传完成风暴 + 路由/分页双触发刷新** | `frontend/apps/web/src/views/drive/index.vue:412-415, 597-606` | 批量上传每完成 1 个文件就刷新整棵树 + 列表 + 面包屑 + 统计（100 文件 = 400+ 请求）；从第 2 页跳转时 `page=1` 与路由变化各触发一次 `refresh()`。 | 上传完成回调做 800ms~1s 合并防抖；合并路由与分页监听，避免双发请求。 |
| **W5** | **管理后台每次路由跳转都阻塞请求 `/v1/me`** | `frontend/apps/admin/src/router/index.ts:32-44`、`frontend/apps/admin/src/views/users/index.vue:112-118` | 切换任意后台菜单都要等一次 `/v1/me` 网络往返；用户管理页挂载后再查一次 `/v1/me`。 | 在共享 store 按 token 缓存 `/v1/me`（登出/401 时失效），后台各页直接复用。 |

---

## 二、P1 级（高收益体验与吞吐优化）

1. **移动端 `page-scroll.ts` 滚动恢复 70ms 轮询长达 6.5 秒**（`frontend/apps/mobile/src/lib/page-scroll.ts:43-81`）：`top === 0` 时应直接短路；`top > 0` 改用短生命周期 `ResizeObserver`，避免 6.5 秒持续强制同步回流。
2. **移动端 `NodeThumb.vue` 每张图新建 1 个 `IntersectionObserver` + 同步解码**（`frontend/apps/mobile/src/components/drive/NodeThumb.vue:11-15, 174-187`）：改为模块级共享单例 `IntersectionObserver` + `WeakMap`，给 `<img>` 加 `decoding="async"`，并把 `setDefaultPersistentThumbStore` 移出组件挂载。
3. **移动端滚动网格中重复使用 `backdrop-blur-*` + 600 项未虚拟化**（`frontend/apps/mobile/src/views/files/index.vue:1610-1634`、`photos/index.vue:267-326`）：网格角标去掉 `backdrop-blur-*` 改纯半透明底色（`bg-black/60`），大幅降低移动端 GPU 合成开销；对长网格增加 `content-visibility: auto`。
4. **移动端图片预览无条件探测实况 & 预下载整段实况 MP4**（`frontend/apps/mobile/src/components/preview/MobileImagePreviewer.vue:786-795`、`frontend/packages/ui/src/components/LivePhotoOverlay.vue:77-116`）：仅对可能为实况的照片挂载检测，延迟到长按/空闲再下载实况视频；适当收敛移动端内存 Blob 上限（当前累计 120 MiB）。
5. **后端搜索全表扫描 `MEDIUMTEXT` + 最多 1,200 次 N+1 鉴权查询**（`backend/cloud-api/src/main/java/com/wanyue/cloud/modules/drive/search/SearchQueryService.java:68-133`）：为 `search_text_chunk(content)` 加 MySQL `FULLTEXT (ngram)` 索引；将权限与隐藏祖先过滤下推到主 SQL，按 `space_id` 批量校验替代逐条循环。
6. **后端 `DriveService.ancestors` N+1 循环 & `stats`/`list(category)` 全量拉入内存**（`backend/cloud-api/src/main/java/com/wanyue/cloud/modules/drive/DriveService.java:275-284, 382-411, 475-486`）：`ancestors` 改单条 `file_node_closure` JOIN；`stats` 改 SQL `GROUP BY`；`NODE_SELECT` 仅对 `FOLDER` 执行子目录 `EXISTS`。
7. **后端 `PersonalAndBatchService.listRecent` 150+ 次 N+1 查询 & 同步 500 MB ZIP 打包阻塞 HTTP 线程**（`backend/cloud-api/src/main/java/com/wanyue/cloud/modules/drive/personal/PersonalAndBatchService.java:305-350, 421-429`）：权限过滤下推 SQL，ZIP 打包改为后台线程池异步执行。
8. **后端 `UploadCompletionWorker` 单线程全局锁 & `VideoStreamingService` 全局 `synchronized` + $O(N^2)$ `stat()`**（`backend/cloud-api/src/main/java/com/wanyue/cloud/modules/drive/UploadCompletionWorker.java:31-90`、`VideoStreamingService.java:54-73`）：完成队列改 `FOR UPDATE SKIP LOCKED` + 有界线程池；HLS 改为按 `versionId` 分段加锁并增量统计切片。

---

## 三、P2 级（包体积与细节打磨）

1. **移动端包体积与弹窗懒加载**：`frontend/apps/mobile/src/views/files/index.vue:76-93` 静态引入了 15+ 个弹窗和 `MobilePreviewShell`，`qrcode`（70 KB）被主包静态拉入，且 `web`/`mobile` 的 `package.json` 均残留未使用的 `xgplayer` 依赖。
2. **移动端 `lifecycle.ts` 重复 1 秒定时器**：`frontend/apps/mobile/src/native/lifecycle.ts:42` 每个订阅者各起一个 `setInterval(1000)` 轮询原生状态，应合并为单例并优先响应 `visibilitychange`。
3. **PC 上传队列进度高频克隆 + 拖拽侧栏每像素写 `localStorage`**：`frontend/packages/drive-core/src/upload-queue.ts:125-127` 进度通知节流；`frontend/apps/web/src/views/drive/index.vue:145` 仅在 `pointerup` 持久化宽度。
4. **管理后台日志/任务/消息未分页 + `logs/index.vue` 筛选重拉全部接口**：`frontend/apps/admin/src/views/logs/index.vue:123-172` 拆分为独立加载并补齐分页。
5. **后端带密码公开分享每次请求重算 BCrypt + `storage_profile` 无缓存 + `private_space_session` 每次读请求写库**：`ShareLinkService.java:181-187` 签发短时 HMAC 解锁令牌；`StorageRouterService.java:63-85` 加内存缓存；私密会话续期节流至 60s。

---

## 四、建议实施顺序

1. **第一批（移动端流畅度 & 内存）**：M1（IDB 元数据分离）+ M2（冷启动优化）+ M3/M4（切目录/切 Tab 节流）+ P1（`page-scroll` / `NodeThumb` / 去网格 `backdrop-blur`）。
2. **第二批（后端热路径 & 数据库索引）**：B1（鉴权缓存）+ B3（Flyway 核心索引）+ B4（上传 I/O 移出事务）+ B5（配额缓存/物化）+ B6（S3 304 与流式/直链）+ P1（`ancestors` 闭包 JOIN）。
3. **第三批（PC 与管理后台）**：W1~W5 + P2 包体积与依赖清理。
