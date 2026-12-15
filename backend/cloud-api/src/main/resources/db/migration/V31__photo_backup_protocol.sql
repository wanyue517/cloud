ALTER TABLE upload_session
    ADD COLUMN backup_protocol TINYINT NOT NULL DEFAULT 1,
    ADD COLUMN backup_outcome VARCHAR(16) NULL;

CREATE TABLE photo_backup_live_claim (
    space_id BIGINT NOT NULL,
    parent_id BIGINT NOT NULL,
    pair_key BINARY(32) NOT NULL,
    user_id BIGINT NOT NULL,
    ticket CHAR(36) CHARACTER SET ascii NOT NULL,
    expires_at DATETIME(3) NOT NULL,
    PRIMARY KEY (space_id,parent_id,pair_key),
    KEY idx_backup_claim_expiry (expires_at)
) ENGINE=InnoDB;
