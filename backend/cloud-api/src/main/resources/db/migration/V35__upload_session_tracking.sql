-- Track upload session origin, trace_id for audit timeline correlation, and optimize per-user status queries.
ALTER TABLE upload_session
    ADD COLUMN trace_id VARCHAR(64) NULL,
    ADD COLUMN client_type VARCHAR(16) NULL;

CREATE INDEX idx_upload_user_status_created ON upload_session (user_id, status, created_at DESC);
CREATE INDEX idx_upload_status_activity ON upload_session (status, last_activity_at);
