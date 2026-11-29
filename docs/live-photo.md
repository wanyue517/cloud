# 实况图实验分支

分支：`feat/live-photo`。

## 当前可试用的流程

后端启动时由 Flyway 执行 `V22`、`V23`、`V24__live_photo_components.sql`。V24 将归属明确、同空间的既有配套资源纳入主照片，修复旧 HEIC MIME。沿用现有存储、上传会话、配额和鉴权配置；转换需要可执行的 FFmpeg 和 FFprobe，配置项仍为 `cloud.preview.ffmpeg-bin`、`cloud.preview.ffprobe-bin`。

iOS 原生上传、保存、云端 IPA 构建及 Windows 7 天续签步骤见 [iOS 打包与续签](ios-ipa-and-renewal.md)。仓库已包含 iOS 工程和插件，Windows 验证不代表 Swift 编译或真机验收通过。

1. 普通上传保留完整的 Android 动态 JPEG。首次打开图片预览时读取 JPEG APP1 XMP，支持 Google 相机命名空间下的 `MicroVideoOffset`，以及容器 Item 中位于文件末尾的 `MotionPhoto` MP4。校验偏移、长度和 `ftyp` 后异步生成 `LIVE_PHOTO_MP4`。
2. iOS App 使用统一“照片/视频”入口，一次最多混选 20 项。原生选择器先识别实况，完整导出照片、MOV 和 JPEG 预览；其他项作为普通照片或视频上传。原件通过 Filesystem 分块读取。绑定成功后配套资源成为主照片的内部子项，目录、搜索、时光轴、回收站只显示主照片，主照片大小包含内部资源；移动、复制、回收、恢复、分享转存均整体处理。失败项不会发布不完整配对，已上传的未绑定原件保留用于恢复。
3. 实况直接集成在图片查看器中，只有长按约 400 ms 播放、松手停止，播放结束恢复静态图。没有播放、静音、保存实况或下载动态照片的专用按钮。图片与实况准备并行，播放地址提前获取，播放器保留并预加载；反复长按复用播放器与有效票据，过期后刷新。长按不会触发照片单击、双击或切图。
4. 普通下载入口自动适配：iOS App 保存原始配对到相册；Android 浏览器/App 导出 Motion Photo JPEG；电脑与 iOS 浏览器下载包含照片和视频原件的 ZIP。iOS 浏览器不能直接写入系统实况相册，Android 相册识别取决于厂商。公开分享与批量打包保留完整原件配对。照片版本的配对固定；恢复历史版本及复制照片会保留对应配对。
5. 配对提交后后台开始准备播放 MP4，避免工作线程读取未提交的配对。已就绪文件丢失时自动重建，过期 PROCESSING 状态可重新排队。FFmpeg 失败保留服务端错误日志；查看器失败后长按可重试。

## API

- `GET /api/v1/spaces/{space}/nodes/{id}/live-photo?versionId=...`：检查当前或指定照片版本，返回 `livePhoto`、`status`、`errorMessage`；按需触发内嵌视频派生。`retry=true` 重试失败任务。
- `POST /api/v1/spaces/{space}/nodes/{id}/live-photo`：供 iOS 原生实况上传流程自动配对，JSON `{ "versionId": "照片版本ID", "videoNodeId": "视频节点ID", "posterNodeId": "预览图节点ID" }`。要求文件均有写权限、位于同一空间。固定绑定原件的当前版本。保留此接口以支持自动上传及已有配对，客户端不再提供手动绑定入口。
- `POST .../preview/stream-ticket?assetType=LIVE_PHOTO_MP4&versionId=...`：要求照片与配套视频均可读且派生资源就绪，返回短期播放地址。流端点支持 HEAD、HTTP Range。票据有效期沿用现有的 30 分钟授权快照；读取时仍检查原件是否被删除。
- 配对接口可传 `posterNodeId`，绑定原始 HEIC 的 JPEG 兼容预览图；预览图也固定其文件版本并校验权限。
- `GET .../live-photo/parts/{photo|video|poster}?versionId=...`：鉴权下载原件轨道。Android 动态 JPEG 返回精确切出的图像/视频区间；Apple 配对的视频返回原始 MOV，不用转码 MP4 替代。
- `GET .../live-photo/motion-photo?versionId=...`：播放资源就绪后，导出标准 XMP 目录 + 内嵌 MP4 的动态 JPEG，原文件不变。
- `GET .../live-photo/originals?versionId=...`：整体下载照片与视频原件，返回 ZIP，不依赖播放转码成功。
- `GET .../live-photo/image?versionId=...`：图片查看器统一静态预览；成对实况优先 JPEG 预览图，普通 HEIC 生成兼容 JPEG，动态 JPEG 去除视频尾段，避免将完整视频传给图片解码器。
- 公开分享的 `GET /public/shares/{token}/live-photo`、`POST .../live-photo/ticket` 和 `GET .../live-photo/image` 先校验分享范围、提取码和资源可见性，再复用实况查看器。iOS App 使用 `POST .../live-photo/download-ticket` 一次计数获取照片及视频原件的短期下载授权；两个轨道共用一次完整下载额度。Android 下载按请求系统导出动态 JPEG。

原始 JPEG、图片及视频均不改写。`preview_asset` 的 `live/` 子目录仅存放可重建的播放资产。

## 本轮边界

- 动态照片在首次预览时识别，不在上传完成时扫描。暂未添加列表、时光轴实况角标。
- 没有承诺所有 Android 厂商格式兼容；当前支持范围为上述 XMP JPEG 子集，暂不支持 HEIF Motion Photo、扩展 XMP、带尾部 padding 的容器视频或厂商私有封装。需要 Pixel、三星、小米等真实样本继续验证。
- 内部资源通过 `file_node.live_photo_owner_id` 归属主照片，闭包关系保证整体生命周期与共享权限。底层原件保持不可变，继续沿用文件版本、存储配额和 GC。内部资源不能单独修改、删除或创建分享。既有跨空间或被多个照片共用的异常配对不会强行迁移。
- 已新增 iOS PHPicker/Photos 插件及原生工程，支持成对选取和相册保存，已加入安卓 Motion Photo 导出。Windows 无法验证 Swift 编译及真机相册识别；请运行云端构建并按上述说明验收。安卓厂商兼容性不保证一致。
- 迁移和真实 FFmpeg 转码通过独立测试库验证，业务库部署时仍需执行 V24。Windows 无法验证手机原生相册；不将后端测试和浏览器验证视作 iPhone/Android 真机兼容证明。

## 验证

```powershell
# 后端解析、权限、版本及既有流播放回归
cd backend
mvn -B -pl cloud-api -am test "-Dtest=MotionPhotoReaderTest,MotionPhotoWriterTest,LivePhotoServiceTest,LivePhotoOriginalsTest,LivePhotoControllerTest,MediaStreamControllerTest,MediaPlaybackControllerTest"

# 在 frontend 中分别构建两端
pnpm --filter @cloud/web build
pnpm --filter @cloud/mobile build
pnpm --filter @cloud/mobile test

# 启动 Web Vite 服务后，在仓库根目录运行浏览器交互夹具
python scripts/verify-live-photo-ui.py

# 在独立临时 MySQL 库验证迁移、真实 FFmpeg 转码、整体文件操作与分享下载
python scripts/verify-live-photo-system.py
```

浏览器脚本默认使用 `http://127.0.0.1:5173`，可通过 `LIVE_PHOTO_QA_URL` 覆盖地址，默认使用本机 Edge。它播放真实 H.264 视频，覆盖桌面/手机视口的长按松手、复用播放器/票据、票据过期、旧请求隔离、错误重试与无专用按钮。移动端测试覆盖分块字节完整性、混选分类、失败项继续、取消及临时会话清理。系统脚本只操作随机命名的临时库，完成后删除，不迁移业务库。
