-- Adopt the selected built-in brand for existing installations as well as fresh databases.
-- Empty site_logo_url means each client uses its bundled, offline-capable brand asset.
INSERT INTO sys_policy (policy_key, policy_value) VALUES
    ('site_name', '挽月云盘'),
    ('site_logo_url', '')
ON DUPLICATE KEY UPDATE policy_value = VALUES(policy_value);
