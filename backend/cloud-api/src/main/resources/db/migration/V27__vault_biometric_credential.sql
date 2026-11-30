CREATE TABLE vault_biometric_credential (
    user_id BIGINT NOT NULL,
    device_id VARCHAR(36) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
    credential_hash CHAR(64) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
    password_fingerprint CHAR(64) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
    session_version INT NOT NULL,
    expires_at DATETIME(3) NOT NULL,
    PRIMARY KEY (user_id, device_id),
    KEY idx_vault_biometric_expiry (expires_at)
) ENGINE=InnoDB;
