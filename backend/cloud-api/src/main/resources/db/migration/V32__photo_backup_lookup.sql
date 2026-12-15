CREATE INDEX idx_backup_blob_content ON blob_object(sha256,size_bytes);
CREATE INDEX idx_backup_blob_version ON file_version(blob_id,file_id);
CREATE INDEX idx_backup_session_file ON upload_session(file_id,backup_conflict);
