package com.wanyue.cloud.modules.drive;

import com.wanyue.cloud.common.exception.BizException;
import com.wanyue.cloud.common.security.SensitiveRateLimiter;
import com.wanyue.cloud.modules.ops.SystemPolicyService;
import org.springframework.http.HttpStatus;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.security.crypto.password.PasswordEncoder;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

import java.util.Locale;
import java.util.Map;

@Service
public class AccountService {
    private final JdbcTemplate db;
    private final PasswordEncoder passwordEncoder;
    private final DriveService driveService;
    private final SystemPolicyService policyService;
    private final SensitiveRateLimiter rateLimiter;

    public AccountService(
            JdbcTemplate db,
            PasswordEncoder passwordEncoder,
            DriveService driveService,
            SystemPolicyService policyService,
            SensitiveRateLimiter rateLimiter) {
        this.db = db;
        this.passwordEncoder = passwordEncoder;
        this.driveService = driveService;
        this.policyService = policyService;
        this.rateLimiter = rateLimiter;
    }

    public Map<String, Object> getProfile(long uid, boolean isAdmin) {
        var data = db.queryForMap(
                "SELECT CAST(id AS CHAR) id, display_name displayName, avatar_url avatarUrl FROM sys_user WHERE id=? AND deleted=0",
                uid);
        data.put("admin", isAdmin);
        data.put("usedBytes", driveService.usedBytes(uid));
        data.put("quotaBytes", driveService.effectiveQuotaBytes(uid));
        return data;
    }

    @Transactional
    public void updateProfile(long uid, String displayName, String avatarUrl) {
        String normalizedAvatar = normalizeAvatarUrl(avatarUrl);
        if (avatarUrl == null) {
            db.update("UPDATE sys_user SET display_name=?, updated_at=UTC_TIMESTAMP(3), version=version+1 WHERE id=? AND deleted=0",
                    displayName.strip(), uid);
        } else {
            db.update("UPDATE sys_user SET display_name=?, avatar_url=?, updated_at=UTC_TIMESTAMP(3), version=version+1 WHERE id=? AND deleted=0",
                    displayName.strip(), normalizedAvatar, uid);
        }
    }

    public boolean verifyPassword(long uid, String password) {
        var rows = db.queryForList(
                "SELECT password_hash FROM auth_password_credential WHERE user_id=? AND deleted=0 LIMIT 1", uid);
        if (rows.isEmpty()) {
            throw new BizException(HttpStatus.BAD_REQUEST, 400, "当前账号未设置登录密码");
        }
        String hash = String.valueOf(rows.get(0).get("password_hash"));
        rateLimiter.checkBlocked("verify_pwd", String.valueOf(uid), 10, "密码错误次数过多，请 10 分钟后再试");
        if (!passwordEncoder.matches(password, hash)) {
            rateLimiter.checkAndRecord("verify_pwd", String.valueOf(uid), 10, 600, "密码错误次数过多，请 10 分钟后再试");
            throw new BizException(HttpStatus.FORBIDDEN, 403, "密码错误，请重新输入");
        }
        rateLimiter.reset("verify_pwd", String.valueOf(uid));
        return true;
    }

    @Transactional
    public void changePassword(long uid, String currentPassword, String newPassword) {
        var rows = db.queryForList(
                "SELECT id, password_hash FROM auth_password_credential WHERE user_id=? AND deleted=0 LIMIT 1", uid);
        if (rows.isEmpty()) {
            throw new BizException(HttpStatus.BAD_REQUEST, 400, "当前账号未设置登录密码");
        }
        String hash = String.valueOf(rows.get(0).get("password_hash"));
        rateLimiter.checkBlocked("change_pwd", String.valueOf(uid), 10, "原密码错误次数过多，请 10 分钟后再试");
        if (!passwordEncoder.matches(currentPassword, hash)) {
            rateLimiter.checkAndRecord("change_pwd", String.valueOf(uid), 10, 600, "原密码错误次数过多，请 10 分钟后再试");
            throw new BizException(HttpStatus.FORBIDDEN, 403, "原密码错误");
        }
        rateLimiter.reset("change_pwd", String.valueOf(uid));
        long credId = ((Number) rows.get(0).get("id")).longValue();
        db.update("UPDATE auth_password_credential SET password_hash=?, updated_at=UTC_TIMESTAMP(3) WHERE id=?",
                passwordEncoder.encode(newPassword), credId);
        db.update("UPDATE auth_user_security SET session_version=session_version+1 WHERE user_id=? AND deleted=0", uid);
        db.update("UPDATE private_space_session SET revoked_at=UTC_TIMESTAMP(3) WHERE user_id=? AND revoked_at IS NULL", uid);
        if (messageEventHub != null) messageEventHub.closeUser(uid);
        if (shareEventHub != null) shareEventHub.closeUser(uid);
    }

    @org.springframework.beans.factory.annotation.Autowired(required = false)
    private com.wanyue.cloud.modules.message.MessageEventHub messageEventHub;
    @org.springframework.beans.factory.annotation.Autowired(required = false)
    private com.wanyue.cloud.modules.drive.share.ShareEventHub shareEventHub;

    private static String normalizeAvatarUrl(String raw) {
        if (raw == null) return null;
        String trimmed = raw.strip();
        if (trimmed.isEmpty()) return null;
        String lower = trimmed.toLowerCase(Locale.ROOT);
        if (lower.startsWith("https://") || lower.startsWith("http://") || trimmed.startsWith("/")) {
            return trimmed;
        }
        throw new BizException(HttpStatus.BAD_REQUEST, 400, "头像地址格式无效，请重新上传头像");
    }
}
