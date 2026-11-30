# 媒体元数据 P0

## 版本与来源
- 文件节点 created_at / updated_at 不改变。media_metadata 保存原件解析的拍摄时间、原始本地时间、时区偏移、GPS、方向、宽高、视频时长和常见相机参数；media_asset_source 按文件版本、账号、平台、设备、资源身份保存相册侧的信息。相册归属 JSON 是用户自建相册快照，不是系统所有智能相册；设备及相册资源标识做哈希或随机 ID，不上传原始 PHAsset.localIdentifier。
- IOS 自动备份在文件完成后提交来源数据，服务端检查写权限和实际 SHA-256；实况仅关联照片版本。失败时原有上传 journal 保留，重试元数据而非重传原件。相同文件内容秒传仍可新增独立来源。Android 后续实现采集端可复用相同接口，不需要另建表。
- 系统相册位置同步默认关闭，可在相册备份开启。原文件的 GPS 始终保留并由服务端解析，开关不清理原件或既有位置；用户如需分享脱敏，仍需后续功能。没有向地图服务发送坐标。
- 时间线按请求账号的最新来源拍摄时间、原件时间、文件上传时间依次兜底；响应明确标记 NATIVE / EXIF_OFFSET / EXIF_LOCAL / QUICKTIME / LEGACY / UPLOAD。未知 EXIF 时区仅作本地墙钟排序，不声称是实际 UTC；captureLocalTime 和 timezoneOffset 保留来源。原生时间本身是 UTC 瞬间，App 以设备当前时区分组，不能保证旅行地原时区。
- 时间线 SQL 直接计数和分页，移除 2000 条限制，保持空间级访问范围，排除私密、隐藏祖先、删除项和实况组件。来源数据仅属于当前账号，不跨共享成员暴露。暂未开放 GPS 聚合接口。

## 后台补全
V28 Flyway。API 进程中独立单线程每 5 秒最多处理一份原件，MySQL 命名锁防止多实例重复处理；自动发现所有当前版本，不依赖客户端上传方式。可用 cloud.media.metadata-worker-enabled=false 暂停，cloud.media.metadata-max-source-bytes 默认 268435456，图片另限 64MiB。图片使用 metadata-extractor 与 ImageReader 尺寸读取，不进行整图像素解码，FFprobe 处理视频与部分未支持的图片。超过限制标记 TOO_LARGE，失败最多重试 5 次，无法解析标记 UNSUPPORTED。历史已删除或私密媒体不做后台预读。不会重写原件；R2 可能产生读取和缓存开销。版本删除时通过外键清理元数据。
- 后台状态可查询：SELECT metadata_status, COUNT(*) FROM media_metadata GROUP BY metadata_status; 未被发现的版本不计入该统计。需要重试失败项时，管理员确认原因后将对应 metadata_status 改为 PENDING、attempts=0、next_retry_at=NULL。
- 历史文件内元数据可自动补全；原件中不存在的 iOS 收藏、相册、手工修改位置不能凭文件推断，旧本地账本没有服务端版本映射，不自动重新上传或清空账本。后续可增加用户确认的仅元数据对账。
- HEIC/RAW/特殊容器支持依赖解析器与部署 FFprobe，不能保证全部字段可提取。P1 地点名称/逆地理编码、照片详情及年/月聚合，P2 地图和 Android 原生采集另行实现。

部署时先升级后端再安装新版 IPA。真机验证需检查普通照片、实况、视频、位置开关、秒传及旧文件。CI 包含实际 JPEG EXIF GPS/时区、来源隔离及 >2000 条分页用例。
