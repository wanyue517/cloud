package com.wanyue.cloud.modules.drive;

import com.baomidou.mybatisplus.core.toolkit.IdWorker;
import com.wanyue.cloud.common.exception.BizException;
import org.springframework.http.HttpStatus;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.security.crypto.password.PasswordEncoder;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

import java.util.Locale;

/**
 * 后台管理员用户管理服务（创建用户、自定义配额、强制下线、密码重置）。
 */
@Service
public class AdminUserService {
    private static final long BYTES_PER_GB = 1024L * 1024L * 1024L;
    private final JdbcTemplate db;
    private final PasswordEncoder passwordEncoder;

    public AdminUserService(JdbcTemplate db, PasswordEncoder passwordEncoder) {
        this.db = db;
        this.passwordEncoder = passwordEncoder;
    }

    @Transactional
    public String createUser(String rawEmail, String rawDisplayName, String password, Long quotaGb) {
        String email = rawEmail == null ? "" : rawEmail.strip().toLowerCase(Locale.ROOT);
        if (email.isEmpty() || !email.contains("@")) {
            throw new BizException(HttpStatus.BAD_REQUEST, 400, "请输入有效的邮箱地址");
        }
        if (password == null || password.length() < 8 || password.length() > 32) {
            throw new BizException(HttpStatus.BAD_REQUEST, 400, "初始密码长度须为 8–32 位");
        }
        Long dup = db.queryForObject(
                "SELECT COUNT(*) FROM auth_identity WHERE identity_type='EMAIL' AND identifier=? AND deleted=0",
                Long.class, email);
        if (dup != null && dup > 0) {
            throw BizException.conflict("该邮箱已被注册");
        }
        String displayName = (rawDisplayName == null || rawDisplayName.isBlank())
                ? email.substring(0, email.indexOf('@'))
                : rawDisplayName.strip();
        Long quotaBytes = quotaGb == null ? null : Math.max(0L, quotaGb) * BYTES_PER_GB;

        long userId = IdWorker.getId();
        db.update(
                "INSERT INTO sys_user(id, display_name, status, quota_bytes, registered_at, created_at, updated_at, deleted, version) "
                        + "VALUES (?, ?, 1, ?, UTC_TIMESTAMP(3), UTC_TIMESTAMP(3), UTC_TIMESTAMP(3), 0, 0)",
                userId, displayName, quotaBytes);
        db.update(
                "INSERT INTO sys_user_profile(id, user_id, created_at, updated_at, deleted, version) "
                        + "VALUES (?, ?, UTC_TIMESTAMP(3), UTC_TIMESTAMP(3), 0, 0)",
                IdWorker.getId(), userId);
        db.update(
                "INSERT INTO sys_user_setting(id, user_id, created_at, updated_at, deleted, version) "
                        + "VALUES (?, ?, UTC_TIMESTAMP(3), UTC_TIMESTAMP(3), 0, 0)",
                IdWorker.getId(), userId);
        db.update(
                "INSERT INTO auth_identity(id, user_id, identity_type, identifier, verified_at, is_primary, created_at, updated_at, deleted, version) "
                        + "VALUES (?, ?, 'EMAIL', ?, UTC_TIMESTAMP(3), 1, UTC_TIMESTAMP(3), UTC_TIMESTAMP(3), 0, 0)",
                IdWorker.getId(), userId, email);
        db.update(
                "INSERT INTO auth_password_credential(id, user_id, password_hash, created_at, updated_at, deleted, version) "
                        + "VALUES (?, ?, ?, UTC_TIMESTAMP(3), UTC_TIMESTAMP(3), 0, 0)",
                IdWorker.getId(), userId, passwordEncoder.encode(password));
        db.update(
                "INSERT INTO auth_user_security(id, user_id, session_version, failed_login_count, created_at, updated_at, deleted, version) "
                        + "VALUES (?, ?, 1, 0, UTC_TIMESTAMP(3), UTC_TIMESTAMP(3), 0, 0)",
                IdWorker.getId(), userId);

        var roleIds = db.queryForList("SELECT id FROM auth_role WHERE role_code='USER' AND deleted=0 LIMIT 1", Long.class);
        if (!roleIds.isEmpty()) {
            db.update(
                    "INSERT INTO auth_user_role(id, user_id, role_id, created_at, updated_at, deleted, version) "
                            + "VALUES (?, ?, ?, UTC_TIMESTAMP(3), UTC_TIMESTAMP(3), 0, 0)",
                    IdWorker.getId(), userId, roleIds.get(0));
        }

        db.update(
                "INSERT INTO space(id, owner_user_id, kind, name, icon, color, description, creation_request_key, created_at, updated_at, deleted, version) "
                        + "VALUES (?, ?, 'PERSONAL', '我的空间', 'folder', '#ffffff', '个人默认空间', ?, UTC_TIMESTAMP(3), UTC_TIMESTAMP(3), 0, 0)",
                IdWorker.getId(), userId, "ADMIN_CREATE:" + userId);

        return String.valueOf(userId);
    }

    @Transactional
    public void updateQuota(long userId, Long quotaGb) {
        Long quotaBytes = quotaGb == null ? null : Math.max(0L, quotaGb) * BYTES_PER_GB;
        int updated = db.update(
                "UPDATE sys_user SET quota_bytes=?, updated_at=UTC_TIMESTAMP(3) WHERE id=? AND deleted=0",
                quotaBytes, userId);
        if (updated != 1) throw BizException.notFound("用户不存在");
    }

    @org.springframework.beans.factory.annotation.Autowired(required = false)
    private com.wanyue.cloud.modules.message.MessageEventHub messageEventHub;
    @org.springframework.beans.factory.annotation.Autowired(required = false)
    private com.wanyue.cloud.modules.drive.share.ShareEventHub shareEventHub;

    @Transactional
    public void forceLogout(long adminId, long userId) {
        if (adminId == userId) throw BizException.conflict("不能对当前登录管理员执行强制下线");
        Long exists = db.queryForObject("SELECT COUNT(*) FROM sys_user WHERE id=? AND deleted=0", Long.class, userId);
        if (exists == null || exists == 0) throw BizException.notFound("用户不存在");
        db.update("UPDATE auth_user_security SET session_version=session_version+1 WHERE user_id=? AND deleted=0", userId);
        db.update("UPDATE auth_session SET revoked_at=UTC_TIMESTAMP(3), revoke_reason='ADMIN_FORCE_LOGOUT' WHERE user_id=? AND revoked_at IS NULL AND deleted=0", userId);
        db.update("UPDATE private_space_session SET revoked_at=UTC_TIMESTAMP(3) WHERE user_id=? AND revoked_at IS NULL", userId);
        if (messageEventHub != null) messageEventHub.closeUser(userId);
        if (shareEventHub != null) shareEventHub.closeUser(userId);
    }

    @Transactional
    public void resetPassword(long adminId, long userId, String newPassword) {
        if (adminId == userId) throw BizException.conflict("请前往个人设置修改当前账号密码");
        if (newPassword == null || newPassword.length() < 8 || newPassword.length() > 32) {
            throw new BizException(HttpStatus.BAD_REQUEST, 400, "新密码长度须为 8–32 位");
        }
        Long exists = db.queryForObject("SELECT COUNT(*) FROM sys_user WHERE id=? AND deleted=0", Long.class, userId);
        if (exists == null || exists == 0) throw BizException.notFound("用户不存在");
        String hash = passwordEncoder.encode(newPassword);
        int updated = db.update(
                "UPDATE auth_password_credential SET password_hash=?, updated_at=UTC_TIMESTAMP(3) WHERE user_id=? AND deleted=0",
                hash, userId);
        if (updated == 0) {
            db.update(
                    "INSERT INTO auth_password_credential(id, user_id, password_hash, created_at, updated_at, deleted, version) "
                            + "VALUES (?, ?, ?, UTC_TIMESTAMP(3), UTC_TIMESTAMP(3), 0, 0)",
                    IdWorker.getId(), userId, hash);
        }
        db.update("UPDATE auth_user_security SET failed_login_count=0, locked_until=NULL WHERE user_id=? AND deleted=0", userId);
        forceLogout(adminId, userId);
    }
}
