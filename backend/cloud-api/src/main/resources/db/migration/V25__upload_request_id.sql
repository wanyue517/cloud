ALTER TABLE upload_session ADD COLUMN request_id VARCHAR(36) NULL,
    ADD COLUMN last_activity_at DATETIME(3) NULL,
    ADD UNIQUE KEY uk_upload_user_request (user_id, request_id);
