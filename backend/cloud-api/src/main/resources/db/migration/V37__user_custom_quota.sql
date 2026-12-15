ALTER TABLE sys_user
    ADD COLUMN quota_bytes BIGINT NULL DEFAULT NULL COMMENT '自定义空间配额（字节）；NULL 表示遵循系统默认配额，0 表示不限';
