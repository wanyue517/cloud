ALTER TABLE upload_session ADD COLUMN backup_conflict VARCHAR(16) NULL,
    ADD COLUMN backup_skipped BOOLEAN NOT NULL DEFAULT FALSE;
