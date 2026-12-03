-- Store the immediately preceding refresh token hash for a short 60-second mobile rotation grace window,
-- preventing accidental iOS/Android logouts when a refresh response is dropped or races with background backup.
ALTER TABLE auth_session
    ADD COLUMN prev_refresh_token_hash CHAR(64) CHARACTER SET ascii COLLATE ascii_bin NULL AFTER refresh_token_hash,
    ADD KEY idx_auth_session_prev_refresh (prev_refresh_token_hash);
