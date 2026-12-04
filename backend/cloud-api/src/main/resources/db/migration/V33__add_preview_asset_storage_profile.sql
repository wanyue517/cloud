-- 支持将轻量视频预览副本直接存储在远程对象存储（如 Cloudflare R2）中，实现零服务器出站带宽秒开播放
ALTER TABLE preview_asset
    ADD COLUMN storage_profile_id BIGINT NULL COMMENT '远程预览对象所属存储实例ID，为空表示后端本地 previewRoot' AFTER storage_key;
