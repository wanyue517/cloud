ALTER TABLE share_link ADD COLUMN token_encrypted VARCHAR(255) NULL COMMENT 'AES-GCM encrypted share token for creator recovery';
