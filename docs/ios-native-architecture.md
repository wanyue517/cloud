# 挽月云盘 iOS 原生架构设计与迁移排期

> **目标**：在根目录新建独立 `ios/` 原生工程（Swift 6 / SwiftUI + UIKit 桥接，XcodeGen + SwiftPM 管理），保留 `frontend/apps/mobile` 过渡；复用并重构现有 5,122 行 Swift 底层能力，以“**高复用、零重复造轮子**”为核心原则，分阶段落地全部核心功能与 iOS 独占新特性，并支持 `git push` 自动构建未签名 IPA（默认适配 Sideloadly/SideStore 免费自签，Extensions 通过构建开关按需启用）。

---

## 一、总体分层架构（零重复造轮子原则）

```text
ios/
├── project.yml                         # XcodeGen 工程定义（主 App + 可选 Extensions）
├── Packages/
│   └── CloudlaneKit/                   # 本地 SwiftPM 核心包（主 App 与所有 Extensions 唯一共享层）
│       ├── Sources/CloudlaneKit/
│       │   ├── Config/                 # ServerConfig, BuildProfile (AppGroup 开关)
│       │   ├── Networking/             # APIClient actor, R<T>, TokenRefresher, SSEClient
│       │   ├── Auth/                   # KeychainStore, SessionManager, BiometricVaultManager
│       │   ├── Models/                 # Space, DriveNode, UploadSession, Share, Account, MediaTimeline
│       │   ├── Services/               # AuthAPI, DriveAPI, AccountAPI, ShareAPI
│       │   ├── Transfer/               # 唯一 TransferEngine actor（直传/分片/断点/后台会话/SHA-256）
│       │   ├── Media/                  # ThumbnailPipeline, OfflineCacheStore, LivePhotoComposer
│       │   ├── Backup/                 # PhotoBackupEngine (PhotoKit + BGTaskScheduler)
│       │   ├── Integration/            # SpotlightIndexer, TransferActivityAttributes
│       │   └── Utilities/              # Formatters, FileCategory, CryptoHelpers
│       └── Tests/CloudlaneKitTests/    # 核心逻辑单元测试（macOS CI 自动跑）
├── App/                                # 主 App（SwiftUI + UIKit 原生能力）
│   ├── CloudlaneApp.swift              # 入口、生命周期、URL Scheme / Universal Link、后台任务注册
│   ├── DesignSystem/                   # 统一设计 Token、空态/错误态/骨架屏、UndoToast、进度胶囊
│   ├── Navigation/                     # AppRouter, TabShell (首页/文件/共享/我的)
│   ├── SharedUI/                       # 【高复用核心】
│   │   ├── FileBrowserView.swift       # 唯一文件列表/网格组件（数据源参数化）
│   │   ├── FileBrowserViewModel.swift  # 唯一分页/排序/筛选/多选/缓存逻辑
│   │   ├── NodeActionCoordinator.swift # 唯一节点操作协调器（重命名/移动/删除+10s撤销/收藏/分享/版本/离线）
│   │   ├── FolderPickerSheet.swift     # 唯一目录选择器（移动/复制/备份目标/分享转存共用）
│   │   └── UnifiedPreviewRouter.swift  # 唯一全格式预览路由器
│   ├── Features/
│   │   ├── Auth/                       # 服务器配置、登录、注册、找回密码、扫码确认
│   │   ├── Home/                       # 首页工作台（快捷访问、最近浏览、空间入口）
│   │   ├── Files/                      # 多空间切换、目录树、私密空间解锁
│   │   ├── Photos/                     # 云端相册时间线 + 实况照片播放
│   │   ├── Preview/                    # QuickLook+批注回传、PDFKit、原生视频(复用)、后台音频、代码/MD/压缩包/Excel
│   │   ├── Transfer/                   # 传输任务中心（上传/下载/后台队列统一视图）
│   │   ├── Shared/                     # 共享中心、公开分享、消息中心（SSE）
│   │   ├── Tools/                      # VisionKit 原生文档扫描 + OCR 转 PDF
│   │   ├── Settings/                   # 个人资料、安全与面容锁、相册备份、缓存、网络、外观、服务器
│   │   └── Intents/                    # AppIntents（快捷指令 & Siri）
│   └── Resources/                      # Assets.xcassets, Info.plist, Entitlements
└── Extensions/                         # 【构建开关控制：ENABLE_EXTENSIONS=1 时编入】
    ├── FileProvider/                   # iOS 系统「文件」App 挂载（复用 CloudlaneKit）
    ├── ShareExtension/                 # 微信/Safari/相册一键存云盘（复用 CloudlaneKit + TransferEngine）
    └── Widgets/                        # 灵动岛 Live Activities + 桌面小组件
```

### 高复用防重复清单（核心约束）

| 能力 | 唯一实现位置 | 复用场景 |
| :--- | :--- | :--- |
| 网络请求 / `R<T>` 解包 / 单飞 Token 刷新 / `X-Private-Token` 注入 | `CloudlaneKit/Networking/APIClient.swift` | 主 App 全部接口 + 所有 Extensions |
| 文件上传（直传预签名 + 分片兜底 + `/finalize` 轮询 + SHA-256 + 断点续传） | `CloudlaneKit/Transfer/TransferEngine.swift` | 手动上传、相册自动备份、文档扫描 PDF 上传、Share Extension、File Provider |
| 文件下载与本地缓存（Range/直链、磁盘限额、LRU 清理） | `CloudlaneKit/Media/OfflineCacheStore.swift` | 离线文件、QuickLook 预览、音频/视频缓存、File Provider |
| 文件列表/网格展示、分页、排序、多选 | `App/SharedUI/FileBrowserView.swift` | 个人/共享空间、私密空间、收藏、最近、回收站、搜索结果、离线文件、与我共享 |
| 节点操作（重命名/移动/复制/删除+10秒撤销/收藏/置顶/隐藏/分享/版本/详情） | `App/SharedUI/NodeActionCoordinator.swift` | 上述全部列表场景 + 预览页右上角菜单 |
| 目标目录选择 | `App/SharedUI/FolderPickerSheet.swift` | 移动、复制、公开分享转存、相册备份目标目录、文档扫描保存目录 |
| 媒体与文档预览 | `App/SharedUI/UnifiedPreviewRouter.swift` | 文件列表、搜索、收藏、最近、相册、离线文件、公开分享 |
| 原生视频播放 & 实况照片合成 | 复用现有 `CloudlaneVideoPlayerController.swift` + `LivePhotoComposer.swift` | 云端视频、相册实况、离线视频、公开分享 |

---

## 二、免费自签（Sideloadly / SideStore）与 Extensions 兼容策略

免费 Apple ID 自签存在 **3 个 App ID 上限** 与 **无付费 Entitlements（App Groups / File Provider / Push）** 的限制，因此采用双 Profile 构建设计：

1. **`sideload`（默认 Profile，`ENABLE_EXTENSIONS=0`）**
   - 仅构建主 App Target（`WanyueCloud.app`），**不包含** App Groups 与 Extension Targets。
   - `KeychainStore` 自动回退到主 App 默认 Keychain（无 `accessGroup`），确保 Sideloadly / SideStore 100% 稳定签名安装。
   - 主 App 内所有新特性（QuickLook + Pencil 批注回传、VisionKit 文档扫描 + OCR、后台音频 + 锁屏控制、原生视频画中画 + AirPlay、Spotlight 搜索、快捷指令 AppIntents、Face ID + Keychain 私密空间、BGTaskScheduler 相册后台备份）**全部可用**。
2. **`full`（扩展 Profile，`ENABLE_EXTENSIONS=1`）**
   - 启用 App Groups（`group.com.wanyue.cloudlane`），同时编入 `FileProvider`、`ShareExtension`、`Widgets (Live Activities)` 三个扩展 Target。
   - 适用于付费开发者账号（TestFlight）或 TrollStore（巨魔）永久签。

---

## 三、分阶段实施排期

| 阶段 | 核心交付物 | 质量验收标准 |
| :--- | :--- | :--- |
| **Phase 1：工程骨架与 CloudlaneKit 核心层** | `ios/project.yml`、`CloudlaneKit`（Config / Networking / Auth / Models / Services）、App 壳子（服务器配置 + 登录/注册/找回密码 + TabShell）、`.github/workflows/ios-native.yml` + `scripts/build-ios-native.py` | 1. 严格对齐后端 `R<T>`、JWT 单飞刷新、`X-Client-Type: IOS`、`X-Private-Token`；<br>2. Swift 语法与协议完整；<br>3. 推送后 GitHub Actions 可编译产出未签名 IPA |
| **Phase 2：统一文件工作台与传输引擎** | `TransferEngine`（直传/分片/SHA-256/后台会话）、`OfflineCacheStore`、`ThumbnailPipeline`、`FileBrowserView`（唯一列表/网格）、`NodeActionCoordinator`（唯一操作+10s撤销）、`FolderPickerSheet`、多空间/收藏/最近/回收站/私密空间/搜索/传输中心 | 1. 9 大文件场景全部复用同一 `FileBrowserView` 与 `NodeActionCoordinator`；<br>2. 上传/下载全部收敛到 `TransferEngine` |
| **Phase 3：全格式原生预览与音视频/相册** | `UnifiedPreviewRouter`、QuickLook + Pencil 批注回传新版本、`PDFKit`、迁移复用 `CloudlaneVideoPlayerController` + `LivePhotoComposer`、原生 `AudioPlayerManager`（后台播放+锁屏控制+迷你浮条）、云端相册时间线、`PhotoBackupEngine`（PhotoKit + BGTaskScheduler） | 1. 零 WKWebView 预览依赖；<br>2. 音频支持后台与锁屏切歌；<br>3. 视频支持画中画、AirPlay、续播同步 |
| **Phase 4：iOS 新特性、协作设置与可选 Extensions** | `VisionKit` 文档扫描 + OCR 转 PDF、共享中心/公开分享/SSE 消息中心、完整设置页（个人资料/安全面容锁/相册备份/缓存/网络/外观/服务器）、`SpotlightIndexer`、`AppIntents` 快捷指令、`Extensions/`（FileProvider、ShareExtension、Live Activities） | 1. 新特性全部接入共享 `CloudlaneKit`；<br>2. `sideload` 与 `full` 两种构建 Profile 均可独立通过 XcodeGen 生成 |
| **Phase 5：统一代码审查、静态检查与调试** | 全量 Swift 文件跨模块引用检查、`project.yml` 与 CI 脚本核验、重复代码审计、内存/并发安全（`Sendable` / `@MainActor` / `actor`）审查、补齐 `CloudlaneKitTests` | 1. 无重复造轮子；<br>2. 无明显编译/并发隐患；<br>3. 提供清晰的推送构建与 Sideloadly/SideStore 安装指南 |
