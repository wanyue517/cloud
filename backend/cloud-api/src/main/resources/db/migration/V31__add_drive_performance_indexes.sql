-- Core drive & upload hot-path performance indexes.
-- 1. Instant-upload deduplication & GC blob reference lookups
CREATE INDEX idx_blob_sha256_size ON blob_object (sha256, size_bytes);
CREATE INDEX idx_file_version_blob ON file_version (blob_id);
CREATE INDEX idx_file_node_current_version ON file_node (current_version_id);

-- 2. Directory listing & subfolder existence checks without filesort
CREATE INDEX idx_file_node_space_parent_del_type_name ON file_node (space_id, parent_id, deleted_at, node_type, name);
CREATE INDEX idx_file_node_space_parent_del_updated ON file_node (space_id, parent_id, deleted_at, updated_at);

-- 3. Upload session active-queue & user history lookups
CREATE INDEX idx_upload_session_user_status_activity ON upload_session (user_id, status, last_activity_at);
CREATE INDEX idx_upload_session_user_created ON upload_session (user_id, created_at);
