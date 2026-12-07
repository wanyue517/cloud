-- Persistent admin operation audit log for governance and traceability.
CREATE TABLE IF NOT EXISTS sys_admin_audit_log (
    id BIGINT PRIMARY KEY,
    actor_user_id BIGINT NOT NULL,
    actor_name VARCHAR(120) NOT NULL DEFAULT '',
    action VARCHAR(64) NOT NULL,
    target_type VARCHAR(64) NOT NULL DEFAULT '',
    target_id VARCHAR(128) NOT NULL DEFAULT '',
    summary VARCHAR(500) NOT NULL DEFAULT '',
    trace_id VARCHAR(64) NULL,
    created_at DATETIME(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
    KEY idx_admin_audit_created (created_at DESC),
    KEY idx_admin_audit_actor (actor_user_id, created_at DESC),
    KEY idx_admin_audit_action (action, created_at DESC)
);
