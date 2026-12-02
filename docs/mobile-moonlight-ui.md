# 挽月云盘 · 月光轻拟态移动端实现

分支：`feat/mobile-moonlight-ui`，基于 `origin/main` / `7bd9958`。
设计依据：项目内 `design/mobile-luminous-v1` 的页面、设计规范与交互稿。

## 已落地

- 在既有 `styles/design-system.css` 中统一浅蓝/淡紫/浅青渐变、20px 页面边距、16px 控件圆角、20/24px 卡片、28px 抽屉、50px 主按钮、44px 最小触控区，兼容深色及紧凑布局。
- 首页接入品牌栏、问候语、云端容量、云朵插画、常用功能及继续浏览；数据来自原有用户、文件、收藏、快捷访问接口。
- 文件页重排标题、空间切换、分类与工具栏；网格改为正方形预览，继续复用 NodeThumb 的缓存、私密与缩略图处理。文件夹 SVG 与各格式图标沿用现有资源；上级目录通过原有面包屑访问，不再占一个文件格子。
- 现有 ActionSheet 增加下载/分享/收藏快捷区与 Lucide 图标，其余管理操作沿用原有权限和事件。新建、移动、复制、历史版本、详情等面板继续使用原组件。
- 相册使用统一标题、留白和圆角网格；保持筛选、多选、批量下载/删除及原有预览。
- 分享页增加清晰的协作层级；创建分享按钮固定在原 BottomSheet 的 footer，配置仍使用原表单，二维码由原有 qrcode 生成。
- 我的页调整资料卡、容量环与快捷入口；`/settings` 提供设置总览，复用 IosCell/IosCellGroup。密码与登录设备从长页拆入原有 BottomSheet。
- 备份页将策略、相册范围放入原有 BottomSheet，保持原有自动保存、同名冲突确认、权限检查与后台任务；原生备份主操作置于页面 footer。
- 登录/注册/找回密码共用原 AuthLayout，空态继续复用原 EmptyState/CloudIllustration；私密锁屏与会话过期面板统一视觉，保留原安全机制。
- 任务、搜索、回收站、消息、网络、缓存、文件偏好、系统概览以及各预览页通过现有基础组件和设计令牌统一外观。

## 复用约束

未增加依赖、图标库或基础组件封装。继续使用 Vue、Konsta、Lucide、IosButton/IosCell/IosSwitch、MobileShell、BottomSheet、ActionSheet、NodeThumb 和原业务组件。

`moonlight-cloud.webp` 复用已确认设计稿的透明云朵插画并优化为约 20 KB，只存一份，首页、认证页和空态共用。原品牌资源、Fluent 文件夹和 CloudIllustration 继续使用；没有把设计稿的演示文件、演示二维码或业务数据搬入产品。

字体优先 `PingFang SC`，Windows 使用已安装的中文字体回退，不附带苹果字体。

H5 保留能力判断：不会出现调用不到的原生自动备份、离线缓存等快捷入口，而是显示文件管理和传输任务。实际 App 保留原生入口。

## 验证与查看

从 `frontend` 运行：

```powershell
pnpm --filter @cloud/mobile dev
pnpm --filter @cloud/mobile check-types
pnpm --filter @cloud/mobile test
pnpm --filter @cloud/mobile build
```

开发地址：`http://localhost:3002/m/`，使用现有服务器/账号登录。新 UI 已接到真实接口。

Capacitor 构建仍使用仓库原有 `CAPACITOR_BUILD=1` 配置。两种资源基地址的生产构建均已验证。Windows 本机无法完成 Xcode IPA 编译或 iPhone 真机验收；原有 iOS 后台传输、Face ID、相册授权需沿用仓库 CI 和真机验证。

从仓库根目录运行浏览器回归（先启动开发服务）：

```powershell
python frontend/apps/mobile/tests/moonlight-browser.py
$env:PRIVATE_MOBILE_URL='http://127.0.0.1:3002/m'
python frontend/apps/mobile/tests/private-space-browser.py
```

浏览器回归使用隔离的 API fixture，不连接真实账号，包含文件/分享/创建、备份设置保存、密码校验、设备面板、主题和 360/430px 页面适配。结果和实际组件截图在 `test-results/mobile-moonlight/`；测试图片仅位于 tests/fixtures，不进入产品。

结果：107 项现有测试通过；54 项浏览器检查通过，无页面脚本错误；私密过期重新验证回归通过。生产构建保留已有的大文档/媒体依赖分包体积提示，本次没有新增这些依赖。本机 Node 22 低于项目声明的 Node 24，构建检查可通过，CI 继续使用项目既定环境。
