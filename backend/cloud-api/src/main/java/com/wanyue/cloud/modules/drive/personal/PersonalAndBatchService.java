package com.wanyue.cloud.modules.drive.personal;

import com.baomidou.mybatisplus.core.toolkit.IdWorker;
import com.wanyue.cloud.common.exception.BizException;
import com.wanyue.cloud.modules.drive.DriveModels;
import com.wanyue.cloud.modules.drive.DriveService;
import com.wanyue.cloud.modules.drive.LocalStorage;
import com.wanyue.cloud.modules.drive.sharelink.ShareLinkService;
import jakarta.validation.constraints.*;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.http.HttpStatus;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.security.crypto.password.PasswordEncoder;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

import java.io.IOException;
import java.io.InputStream;
import java.nio.file.*;
import java.security.SecureRandom;
import java.time.Instant;
import java.time.LocalDateTime;
import java.time.ZoneOffset;
import java.util.*;
import java.util.zip.ZipEntry;
import java.util.zip.ZipOutputStream;

@Service
public class PersonalAndBatchService {
    private static final SecureRandom RANDOM = new SecureRandom();
    private static final tools.jackson.databind.json.JsonMapper JSON = new tools.jackson.databind.json.JsonMapper();
    private static final long MAX_ZIP_BYTES = 500L * 1024 * 1024;
    private static final int MAX_VAULT_FAILED_ATTEMPTS = 5;
    private static final int VAULT_LOCKOUT_MINUTES = 15;

    private final JdbcTemplate db;
    private final DriveService drive;
    private final LocalStorage storage;
    private final PasswordEncoder passwordEncoder;
    private final Path workerTmpDir;
    @org.springframework.beans.factory.annotation.Autowired(required = false)
    private com.wanyue.cloud.common.security.SensitiveRateLimiter rateLimiter;

    public PersonalAndBatchService(
            JdbcTemplate db,
            DriveService drive,
            LocalStorage storage,
            PasswordEncoder passwordEncoder,
            @Value("${cloud.storage.worker-tmp:data/worker-tmp}") String workerTmp) throws IOException {
        this.db = db;
        this.drive = drive;
        this.storage = storage;
        this.passwordEncoder = passwordEncoder;
        this.workerTmpDir = Path.of(workerTmp).toAbsolutePath().normalize();
        Files.createDirectories(this.workerTmpDir);
    }

    public record UnlockPrivateInput(@NotBlank @Size(max = 128) String password, @Min(1) @Max(120) Integer idleMinutes) {}
    public record UnlockPrivateResult(String privateToken, String expiresAt, int idleMinutes) {}
    public record EnrollVaultInput(@NotBlank @Size(max = 128) String password, @Pattern(regexp = "[0-9a-fA-F-]{36}") @NotBlank String deviceId, @Min(1) @Max(120) Integer idleMinutes) {}
    public record VaultBiometricInput(@NotBlank @Pattern(regexp = "[A-Za-z0-9_-]{43}") String credential, @NotBlank @Pattern(regexp = "[0-9a-fA-F-]{36}") String deviceId, @Min(1) @Max(120) Integer idleMinutes) {}
    public record VaultEnrollment(UnlockPrivateResult session, String credential) {}
    public record RevokeVaultInput(@NotBlank @Pattern(regexp = "[0-9a-fA-F-]{36}") String deviceId) {}
    public record VaultPasswordStatus(boolean configured, int failedAttempts, int maxAttempts, boolean locked, String lockedUntil) {}
    public record SetupVaultPasswordInput(@NotBlank @Size(min = 4, max = 32) String password) {}
    public record ChangeVaultPasswordInput(@NotBlank @Size(max = 128) String currentPassword, @NotBlank @Size(min = 4, max = 32) String newPassword) {}
    public record ResetVaultPasswordInput(@NotBlank @Size(max = 128) String loginPassword, @NotBlank @Size(min = 4, max = 32) String newPassword) {}

    public VaultPasswordStatus vaultPasswordStatus(long user) {
        var rows = db.queryForList("SELECT failed_attempts, locked_until FROM vault_password_credential WHERE user_id=? LIMIT 1", user);
        if (rows.isEmpty()) {
            return new VaultPasswordStatus(false, 0, MAX_VAULT_FAILED_ATTEMPTS, false, null);
        }
        int failed = ((Number) rows.get(0).get("failed_attempts")).intValue();
        LocalDateTime lockedUntil = toLocalDateTime(rows.get(0).get("locked_until"));
        Instant now = Instant.now();
        if (lockedUntil != null && lockedUntil.toInstant(ZoneOffset.UTC).isAfter(now)) {
            return new VaultPasswordStatus(true, failed, MAX_VAULT_FAILED_ATTEMPTS, true, lockedUntil.toInstant(ZoneOffset.UTC).toString());
        }
        int effectiveFailed = lockedUntil != null ? 0 : failed;
        return new VaultPasswordStatus(true, effectiveFailed, MAX_VAULT_FAILED_ATTEMPTS, false, null);
    }

    @Transactional
    public VaultPasswordStatus setupVaultPassword(long user, SetupVaultPasswordInput input) {
        var existing = db.queryForList("SELECT user_id FROM vault_password_credential WHERE user_id=? FOR UPDATE", user);
        if (!existing.isEmpty()) {
            throw new BizException(HttpStatus.CONFLICT, 409, "私密空间密码已设置，请前往设置中修改");
        }
        db.update(
                "INSERT INTO vault_password_credential(user_id, password_hash, failed_attempts, locked_until) VALUES (?, ?, 0, NULL)",
                user, passwordEncoder.encode(input.password()));
        return new VaultPasswordStatus(true, 0, MAX_VAULT_FAILED_ATTEMPTS, false, null);
    }

    @Transactional(noRollbackFor = BizException.class)
    public VaultPasswordStatus changeVaultPassword(long user, ChangeVaultPasswordInput input) {
        verifyVaultPassword(user, input.currentPassword());
        db.update(
                "UPDATE vault_password_credential SET password_hash=?, failed_attempts=0, locked_until=NULL WHERE user_id=?",
                passwordEncoder.encode(input.newPassword()), user);
        revokeVaultSessionsAndBiometrics(user);
        return new VaultPasswordStatus(true, 0, MAX_VAULT_FAILED_ATTEMPTS, false, null);
    }

    @Transactional(noRollbackFor = BizException.class)
    public VaultPasswordStatus resetVaultPassword(long user, ResetVaultPasswordInput input) {
        String subject = String.valueOf(user);
        if (rateLimiter != null) {
            rateLimiter.checkBlocked("reset_vault_pwd", subject, MAX_VAULT_FAILED_ATTEMPTS,
                    "登录密码错误次数过多，请 15 分钟后再试");
        }
        String loginHash = currentLoginPasswordHash(user);
        if (!passwordEncoder.matches(input.loginPassword(), loginHash)) {
            if (rateLimiter != null) {
                rateLimiter.checkAndRecord("reset_vault_pwd", subject, MAX_VAULT_FAILED_ATTEMPTS,
                        VAULT_LOCKOUT_MINUTES * 60, "登录密码错误次数过多，请 15 分钟后再试");
            }
            throw new BizException(HttpStatus.FORBIDDEN, 403, "登录密码错误，无法重置私密空间密码");
        }
        if (rateLimiter != null) {
            rateLimiter.reset("reset_vault_pwd", subject);
        }
        db.update(
                "INSERT INTO vault_password_credential(user_id, password_hash, failed_attempts, locked_until) VALUES (?, ?, 0, NULL) "
                        + "ON DUPLICATE KEY UPDATE password_hash=VALUES(password_hash), failed_attempts=0, locked_until=NULL",
                user, passwordEncoder.encode(input.newPassword()));
        revokeVaultSessionsAndBiometrics(user);
        return new VaultPasswordStatus(true, 0, MAX_VAULT_FAILED_ATTEMPTS, false, null);
    }

    private void revokeVaultSessionsAndBiometrics(long user) {
        db.update("UPDATE private_space_session SET revoked_at=UTC_TIMESTAMP(3) WHERE user_id=? AND revoked_at IS NULL", user);
        db.update("DELETE FROM vault_biometric_credential WHERE user_id=?", user);
    }

    private static LocalDateTime toLocalDateTime(Object raw) {
        if (raw == null) return null;
        if (raw instanceof LocalDateTime ldt) return ldt;
        if (raw instanceof java.sql.Timestamp ts) return ts.toLocalDateTime();
        return null;
    }

    // A dedicated high-entropy credential, never a password or a general login token.
    // Bind to the vault's current password hash and session generation.
    @Transactional(noRollbackFor = BizException.class)
    public VaultEnrollment enrollVault(long user, EnrollVaultInput input) {
        String passwordHash = verifyVaultPassword(user, input.password());
        Integer version = db.queryForObject("SELECT session_version FROM auth_user_security WHERE user_id=? AND deleted=0", Integer.class, user);
        byte[] raw = new byte[32];
        RANDOM.nextBytes(raw);
        String credential = Base64.getUrlEncoder().withoutPadding().encodeToString(raw);
        db.update("INSERT INTO vault_biometric_credential(user_id,device_id,credential_hash,password_fingerprint,session_version,expires_at) VALUES (?,?,?,?,?,DATE_ADD(UTC_TIMESTAMP(3),INTERVAL 30 DAY)) "
                + "ON DUPLICATE KEY UPDATE credential_hash=VALUES(credential_hash),password_fingerprint=VALUES(password_fingerprint),session_version=VALUES(session_version),expires_at=VALUES(expires_at)",
                user, input.deviceId(), ShareLinkService.sha256Hex(credential), ShareLinkService.sha256Hex(passwordHash), version);
        return new VaultEnrollment(issueVerifiedPrivateSession(user, 0L, input.idleMinutes()), credential);
    }

    @Transactional
    public UnlockPrivateResult unlockVaultBiometric(long user, VaultBiometricInput input) {
        var rows = db.queryForList("SELECT c.password_fingerprint FROM vault_biometric_credential c JOIN auth_user_security s ON s.user_id=c.user_id AND s.deleted=0 AND s.session_version=c.session_version "
                + "WHERE c.user_id=? AND c.device_id=? AND c.credential_hash=? AND c.expires_at>UTC_TIMESTAMP(3) FOR UPDATE",
                user, input.deviceId(), ShareLinkService.sha256Hex(input.credential()));
        String vaultHash = currentVaultPasswordHash(user);
        if (rows.isEmpty() || vaultHash == null || !ShareLinkService.sha256Hex(vaultHash).equals(rows.get(0).get("password_fingerprint")))
            throw new BizException(HttpStatus.FORBIDDEN, 403, "快速解锁凭证已失效，请重新输入私密密码");
        return issueVerifiedPrivateSession(user, 0L, input.idleMinutes());
    }

    @Transactional
    public void revokeVaultBiometric(long user, String deviceId) {
        db.update("DELETE FROM vault_biometric_credential WHERE user_id=? AND device_id=?", user, deviceId);
    }

    private String currentLoginPasswordHash(long user) {
        var rows = db.queryForList("SELECT password_hash FROM auth_password_credential WHERE user_id=? AND deleted=0 LIMIT 1", user);
        if (rows.isEmpty()) throw new BizException(HttpStatus.BAD_REQUEST, 400, "当前账号未设置登录密码");
        return String.valueOf(rows.get(0).get("password_hash"));
    }

    private String currentVaultPasswordHash(long user) {
        var rows = db.queryForList("SELECT password_hash FROM vault_password_credential WHERE user_id=? LIMIT 1", user);
        return rows.isEmpty() ? null : String.valueOf(rows.get(0).get("password_hash"));
    }

    private String verifyVaultPassword(long user, String rawPassword) {
        var rows = db.queryForList(
                "SELECT password_hash, failed_attempts, locked_until FROM vault_password_credential WHERE user_id=? FOR UPDATE",
                user);
        if (rows.isEmpty()) {
            throw new BizException(HttpStatus.PRECONDITION_REQUIRED, 428, "尚未设置私密空间密码，请先设置");
        }
        String hash = String.valueOf(rows.get(0).get("password_hash"));
        int failedAttempts = ((Number) rows.get(0).get("failed_attempts")).intValue();
        LocalDateTime lockedUntil = toLocalDateTime(rows.get(0).get("locked_until"));
        Instant now = Instant.now();

        if (lockedUntil != null && lockedUntil.toInstant(ZoneOffset.UTC).isAfter(now)) {
            long remSec = Math.max(1, lockedUntil.toInstant(ZoneOffset.UTC).getEpochSecond() - now.getEpochSecond());
            long remMin = (remSec + 59) / 60;
            throw new BizException(HttpStatus.TOO_MANY_REQUESTS, 429,
                    "私密密码错误次数过多，请 " + remMin + " 分钟后再试，或使用登录密码重置");
        }
        if (lockedUntil != null) {
            failedAttempts = 0;
        }
        if (!passwordEncoder.matches(rawPassword, hash)) {
            int nextFailed = failedAttempts + 1;
            if (nextFailed >= MAX_VAULT_FAILED_ATTEMPTS) {
                LocalDateTime until = LocalDateTime.ofInstant(now.plusSeconds(VAULT_LOCKOUT_MINUTES * 60L), ZoneOffset.UTC);
                db.update("UPDATE vault_password_credential SET failed_attempts=?, locked_until=? WHERE user_id=?",
                        nextFailed, until, user);
                throw new BizException(HttpStatus.TOO_MANY_REQUESTS, 429,
                        "私密密码连续错误 " + MAX_VAULT_FAILED_ATTEMPTS + " 次，已限制尝试 " + VAULT_LOCKOUT_MINUTES + " 分钟，可使用登录密码重置");
            }
            db.update("UPDATE vault_password_credential SET failed_attempts=?, locked_until=NULL WHERE user_id=?",
                    nextFailed, user);
            throw new BizException(HttpStatus.FORBIDDEN, 403,
                    "私密密码错误，还可尝试 " + (MAX_VAULT_FAILED_ATTEMPTS - nextFailed) + " 次");
        }
        if (failedAttempts > 0 || lockedUntil != null) {
            db.update("UPDATE vault_password_credential SET failed_attempts=0, locked_until=NULL WHERE user_id=?", user);
        }
        return hash;
    }

    public record BatchExecuteInput(
            @Pattern(regexp = "MOVE|COPY|DELETE") String action,
            @NotEmpty @Size(max = 200) List<String> nodeIds,
            Long targetSpaceId,
            Long targetParentId) {}

    public record BatchItemOutcome(String nodeId, boolean ok, String message) {}
    public record BatchJobView(
            String id,
            String jobType,
            String status,
            int totalCount,
            int successCount,
            int failedCount,
            List<BatchItemOutcome> outcomes,
            String errorMessage) {}

    public record ZipBatchInput(@NotEmpty @Size(max = 200) List<String> nodeIds) {}

    public record UserPreferences(
            String theme,
            String density,
            String fileView,
            String fileSort,
            String defaultSpaceId) {}

    public record RecentAccessItem(
            String id,
            String spaceId,
            String spaceName,
            String parentId,
            String name,
            String nodeType,
            long size,
            String mimeType,
            String accessedAt) {}

    public record FileProgressInput(
            @NotBlank @Pattern(regexp = "VIDEO|PDF|AUDIO") String progressType,
            @DecimalMin("0.0") double positionValue) {}

    public record FileProgressView(
            String nodeId,
            String progressType,
            double positionValue,
            String updatedAt) {}

    @Transactional(noRollbackFor = BizException.class)
    public UnlockPrivateResult unlockPrivateSpace(long user, long spaceId, UnlockPrivateInput input) {
        var spaceRows = db.queryForList(
                "SELECT id FROM space WHERE id=? AND owner_user_id=? AND kind='PRIVATE' AND deleted=0 AND status='ACTIVE'",
                spaceId, user);
        if (spaceRows.isEmpty()) throw BizException.notFound("私密空间不存在");
        return issuePrivateSession(user, spaceId, input);
    }

    /** 个人中心「私密设置」全局解锁：验证私密空间独立密码后签发 space_id=0 的短期会话，可访问全部私密空间与私密条目。 */
    @Transactional(noRollbackFor = BizException.class)
    public UnlockPrivateResult unlockVault(long user, UnlockPrivateInput input) {
        return issuePrivateSession(user, 0L, input);
    }

    /** 一键锁定：撤销当前用户全部私密会话。 */
    @Transactional
    public void lockCurrentPrivateSession(long user) {
        String token = PrivateTokenFilter.currentToken();
        if (token != null && !token.isBlank()) {
            db.update("UPDATE private_space_session SET revoked_at=UTC_TIMESTAMP(3) WHERE user_id=? AND token_hash=? AND revoked_at IS NULL", user,
                    com.wanyue.cloud.modules.drive.sharelink.ShareLinkService.sha256Hex(token));
        }
    }

    @Transactional
    public void lockVault(long user) {
        db.update("UPDATE private_space_session SET revoked_at=UTC_TIMESTAMP(3) WHERE user_id=? AND revoked_at IS NULL", user);
    }

    public record PrivateSpaceItem(String id, String name, String kind, String color, boolean privateEnabled) {}
    public record PrivateNodeItem(
            String id, String spaceId, String spaceName, String parentId, String name, String nodeType,
            String currentVersionId, long revision, long size, String mimeType, String updatedAt, boolean livePhoto) {}
    public record PrivateOverview(List<PrivateSpaceItem> spaces, List<PrivateNodeItem> items) {}

    public PrivateOverview privateOverview(long user) {
        drive.requireVaultSession(user);
        List<PrivateSpaceItem> spaces = db.query(
                "SELECT id, name, kind, color FROM space WHERE owner_user_id=? AND deleted=0 AND status='ACTIVE' "
                        + "AND kind IN ('PERSONAL','PRIVATE') ORDER BY sort_order, id",
                (r, i) -> new PrivateSpaceItem(r.getString("id"), r.getString("name"), r.getString("kind"),
                        r.getString("color"), "PRIVATE".equals(r.getString("kind"))),
                user);
        List<PrivateNodeItem> items = db.query(
                "SELECT n.id, n.space_id, s.name space_name, n.parent_id, n.name, n.node_type, n.current_version_id, n.revision, "
                        + "COALESCE(b.size_bytes, 0) size_bytes, COALESCE(v.mime_type, '') mime_type, n.updated_at, "
                        + "CASE WHEN n.node_type='FILE' AND n.current_version_id IS NOT NULL THEN (EXISTS(SELECT 1 FROM live_photo_pair lp WHERE lp.photo_version_id=n.current_version_id) OR EXISTS(SELECT 1 FROM media_asset_source ms WHERE ms.version_id=n.current_version_id AND ms.media_subtype='LIVE') OR EXISTS(SELECT 1 FROM preview_asset pa WHERE pa.version_id=n.current_version_id AND pa.asset_type='LIVE_PHOTO_MP4' AND pa.status='READY')) ELSE FALSE END is_live_photo "
                        + "FROM file_node n JOIN space s ON s.id=n.space_id AND s.deleted=0 AND s.status='ACTIVE' "
                        + "LEFT JOIN file_version v ON v.id=n.current_version_id "
                        + "LEFT JOIN blob_object b ON b.id=v.blob_id "
                        + "WHERE n.live_photo_owner_id IS NULL AND n.hidden=TRUE AND n.deleted_at IS NULL "
                        + "  AND s.owner_user_id=? "
                        + "ORDER BY n.updated_at DESC, n.id DESC LIMIT 500",
                (r, i) -> new PrivateNodeItem(
                        r.getString("id"), r.getString("space_id"), r.getString("space_name"), r.getString("parent_id"),
                        r.getString("name"), r.getString("node_type"), r.getString("current_version_id"), r.getLong("revision"),
                        r.getLong("size_bytes"), r.getString("mime_type"),
                        r.getObject("updated_at", LocalDateTime.class).toInstant(ZoneOffset.UTC).toString(),
                        r.getBoolean("is_live_photo")),
                user);
        return new PrivateOverview(spaces, items);
    }

    /** 单独开启/关闭某个个人空间的私密保护（PERSONAL ⇄ PRIVATE），需已解锁私密设置。 */
    @Transactional
    public void setSpacePrivate(long user, long spaceId, boolean enabled) {
        drive.requireVaultSession(user);
        var rows = db.queryForList(
                "SELECT kind FROM space WHERE id=? AND owner_user_id=? AND deleted=0 AND status='ACTIVE' FOR UPDATE", spaceId, user);
        if (rows.isEmpty()) throw BizException.notFound("空间不存在或仅所有者可操作");
        String kind = String.valueOf(rows.get(0).get("kind"));
        if ("SHARED".equals(kind)) throw new BizException(HttpStatus.BAD_REQUEST, 400, "共享空间不支持设为私密");
        String next = enabled ? "PRIVATE" : "PERSONAL";
        if (next.equals(kind)) return;
        db.update("UPDATE space SET kind=?, version=version+1, access_version=access_version+1 WHERE id=?", next, spaceId);
        for (Long nodeId : db.queryForList("SELECT id FROM file_node WHERE space_id=? AND deleted_at IS NULL", Long.class, spaceId)) {
            if (enabled) db.update("DELETE FROM search_text_chunk WHERE node_id=?", nodeId);
            drive.enqueueSearchEvent(enabled ? "DELETE" : "UPSERT", spaceId, nodeId, null);
        }
        if (enabled) {
            // 私密空间隔离分享、收藏、快捷访问与最近使用
            db.update("UPDATE share_link SET disabled_at=UTC_TIMESTAMP(3) WHERE space_id=? AND disabled_at IS NULL", spaceId);
            db.update("UPDATE resource_share SET revoked_at=UTC_TIMESTAMP(3) WHERE space_id=? AND revoked_at IS NULL", spaceId);
            db.update("DELETE f FROM file_favorite f JOIN file_node n ON n.id=f.file_id WHERE n.space_id=?", spaceId);
            db.update("DELETE FROM user_quick_access WHERE space_id=?", spaceId);
            db.update("DELETE FROM user_recent_access WHERE space_id=?", spaceId);
        } else {
            db.update("UPDATE private_space_session SET revoked_at=UTC_TIMESTAMP(3) WHERE space_id=? AND revoked_at IS NULL", spaceId);
        }
    }

    private UnlockPrivateResult issuePrivateSession(long user, long spaceId, UnlockPrivateInput input) {
        verifyVaultPassword(user, input.password());
        return issueVerifiedPrivateSession(user, spaceId, input.idleMinutes());
    }

    private UnlockPrivateResult issueVerifiedPrivateSession(long user, long spaceId, Integer idleMinutes) {
        int idle = idleMinutes == null ? 15 : Math.max(1, Math.min(120, idleMinutes));
        byte[] raw = new byte[32];
        RANDOM.nextBytes(raw);
        String token = Base64.getUrlEncoder().withoutPadding().encodeToString(raw);
        String hash = ShareLinkService.sha256Hex(token);
        LocalDateTime expires = LocalDateTime.ofInstant(Instant.now().plusSeconds(idle * 60L), ZoneOffset.UTC);

        db.update(
                "INSERT INTO private_space_session(id, space_id, user_id, token_hash, idle_timeout_minutes, expires_at) VALUES (?, ?, ?, ?, ?, ?)",
                IdWorker.getId(), spaceId, user, hash, idle, expires);
        return new UnlockPrivateResult(token, expires.toInstant(ZoneOffset.UTC).toString(), idle);
    }

    @Transactional
    public void lockPrivateSpace(long user, long spaceId) {
        // 同时撤销单空间会话与全局 Vault 会话(space_id=0)，防止出现假锁定
        db.update("UPDATE private_space_session SET revoked_at=UTC_TIMESTAMP(3) WHERE space_id IN (?, 0) AND user_id=? AND revoked_at IS NULL",
                spaceId, user);
    }

    private static final java.util.concurrent.Semaphore ZIP_CONCURRENCY = new java.util.concurrent.Semaphore(3);
    private static final long ZIP_EXPIRE_SECONDS = 3600L;

    public BatchJobView executeBatch(long user, long spaceId, BatchExecuteInput input) {
        drive.access(user, spaceId, false, true);
        long jobId = IdWorker.getId();
        List<BatchItemOutcome> outcomes = new ArrayList<>();
        int ok = 0, fail = 0;

        for (String rawId : input.nodeIds()) {
            try {
                long nid = Long.parseLong(rawId);
                DriveModels.Node n = drive.getNode(spaceId, nid, false);
                switch (input.action()) {
                    case "DELETE" -> drive.trash(user, spaceId, nid, n.revision());
                    case "MOVE" -> {
                        long ts = input.targetSpaceId() == null ? spaceId : input.targetSpaceId();
                        long tp = input.targetParentId() == null ? 0L : input.targetParentId();
                        drive.transfer(user, spaceId, nid, new DriveModels.TransferInput(ts, tp, "MOVE", n.revision()));
                    }
                    case "COPY" -> {
                        long ts = input.targetSpaceId() == null ? spaceId : input.targetSpaceId();
                        long tp = input.targetParentId() == null ? 0L : input.targetParentId();
                        drive.transfer(user, spaceId, nid, new DriveModels.TransferInput(ts, tp, "COPY", n.revision()));
                    }
                    default -> throw new BizException(HttpStatus.BAD_REQUEST, 400, "不支持的批量动作");
                }
                outcomes.add(new BatchItemOutcome(rawId, true, "成功"));
                ok++;
            } catch (Exception e) {
                outcomes.add(new BatchItemOutcome(rawId, false, e.getMessage() == null ? "操作失败" : e.getMessage()));
                fail++;
            }
        }
        String status = fail == 0 ? "COMPLETED" : (ok == 0 ? "FAILED" : "PARTIAL");
        db.update(
                "INSERT INTO batch_job(id, user_id, space_id, job_type, status, total_count, success_count, failed_count, result_json) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)",
                jobId, user, spaceId, input.action(), status, input.nodeIds().size(), ok, fail, JSON.writeValueAsString(outcomes));
        return new BatchJobView(String.valueOf(jobId), input.action(), status, input.nodeIds().size(), ok, fail, outcomes, null);
    }

    public BatchJobView createZipDownloadJob(long user, long spaceId, ZipBatchInput input) throws IOException {
        if (!ZIP_CONCURRENCY.tryAcquire()) {
            throw new BizException(HttpStatus.TOO_MANY_REQUESTS, 429, "当前打包下载任务繁忙，请稍后再试");
        }
        long jobId = IdWorker.getId();
        Path batchZipsDir = workerTmpDir.resolve("batch-zips");
        Path tmpZipPath = batchZipsDir.resolve("batch-" + jobId + ".zip.tmp");
        Path zipPath = batchZipsDir.resolve("batch-" + jobId + ".zip");
        List<BatchItemOutcome> outcomes = new ArrayList<>();
        int ok = 0, fail = 0;
        long totalWritten = 0;
        boolean containsProtected = false;
        boolean committed = false;
        Set<String> usedNames = new HashSet<>();

        try {
            Files.createDirectories(batchZipsDir);
            var spRows = db.queryForList("SELECT kind FROM space WHERE id=? AND deleted=0 AND status='ACTIVE'", spaceId);
            if (spRows.isEmpty()) throw BizException.notFound("空间不存在或已停用");
            String spaceKind = String.valueOf(spRows.get(0).get("kind"));
            if ("PRIVATE".equals(spaceKind)) {
                containsProtected = true;
                String role = drive.resolveSpaceRole(user, spaceId, false);
                if (!"OWNER".equals(role)) throw BizException.notFound("空间不存在或无权访问");
            }
            try (ZipOutputStream zos = new ZipOutputStream(Files.newOutputStream(tmpZipPath))) {
                for (String rawId : input.nodeIds()) {
                    try {
                        long nid = Long.parseLong(rawId);
                        DriveService.NodeAccess access = drive.resolveNodeAccess(user, spaceId, nid, false, false);
                        DriveModels.Node n = drive.getNode(spaceId, nid, false);
                        if (drive.isProtectedMedia(spaceId, nid)) containsProtected = true;
                        if ("FILE".equals(n.nodeType())) {
                            totalWritten = appendFileToZip(user, spaceId, nid, n.name(), zos, usedNames, totalWritten);
                            outcomes.add(new BatchItemOutcome(rawId, true, n.name()));
                            ok++;
                        } else {
                            // 递归打包文件夹，跳过隐藏子项（除非已解锁的所有者）
                            boolean allowHidden = "OWNER".equals(access.role()) && drive.hasValidVaultSession(user);
                            var descendants = db.queryForList(
                                    "SELECT n.id, n.parent_id, n.name, n.node_type, n.hidden, c.depth "
                                            + "FROM file_node_closure c JOIN file_node n ON n.id=c.descendant_id "
                                            + "WHERE c.space_id=? AND c.ancestor_id=? AND n.deleted_at IS NULL AND n.live_photo_owner_id IS NULL "
                                            + "ORDER BY c.depth ASC, n.id ASC",
                                    spaceId, nid);
                            Map<Long, String> folderPaths = new HashMap<>();
                            Set<Long> skippedFolders = new HashSet<>();
                            folderPaths.put(nid, n.name());
                            int folderFiles = 0;
                            for (var row : descendants) {
                                long cid = ((Number) row.get("id")).longValue();
                                if (cid == nid) continue;
                                long pid = ((Number) row.get("parent_id")).longValue();
                                boolean hidden = Boolean.TRUE.equals(row.get("hidden")) || (row.get("hidden") instanceof Number num && num.intValue() != 0);
                                if (skippedFolders.contains(pid) || (hidden && !allowHidden)) {
                                    if ("FOLDER".equals(row.get("node_type"))) skippedFolders.add(cid);
                                    continue;
                                }
                                if (hidden) containsProtected = true;
                                String cname = String.valueOf(row.get("name"));
                                String prefix = folderPaths.getOrDefault(pid, n.name());
                                String relPath = prefix + "/" + cname;
                                if ("FOLDER".equals(row.get("node_type"))) {
                                    folderPaths.put(cid, relPath);
                                } else {
                                    totalWritten = appendFileToZip(user, spaceId, cid, relPath, zos, usedNames, totalWritten);
                                    folderFiles++;
                                }
                            }
                            if (folderFiles == 0) {
                                outcomes.add(new BatchItemOutcome(rawId, false, "文件夹为空或无权打包内容"));
                                fail++;
                            } else {
                                outcomes.add(new BatchItemOutcome(rawId, true, n.name() + " (" + folderFiles + " 项)"));
                                ok++;
                            }
                        }
                    } catch (Exception e) {
                        outcomes.add(new BatchItemOutcome(rawId, false, e.getMessage() == null ? "打包失败" : e.getMessage()));
                        fail++;
                    }
                }
            }
            String status = ok > 0 ? (fail == 0 ? "COMPLETED" : "PARTIAL") : "FAILED";
            if (ok > 0) {
                Files.move(tmpZipPath, zipPath, java.nio.file.StandardCopyOption.REPLACE_EXISTING);
            } else {
                Files.deleteIfExists(tmpZipPath);
            }
            String jobType = containsProtected ? "ZIP_DOWNLOAD_PRIVATE" : "ZIP_DOWNLOAD";
            db.update(
                    "INSERT INTO batch_job(id, user_id, space_id, job_type, status, total_count, success_count, failed_count, result_json, artifact_path) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                    jobId, user, spaceId, jobType, status, input.nodeIds().size(), ok, fail, JSON.writeValueAsString(outcomes), ok > 0 ? zipPath.toString() : null);
            committed = true;
            return new BatchJobView(String.valueOf(jobId), "ZIP_DOWNLOAD", status, input.nodeIds().size(), ok, fail, outcomes, ok == 0 ? "无可打包文件" : null);
        } finally {
            if (!committed) {
                Files.deleteIfExists(tmpZipPath);
                Files.deleteIfExists(zipPath);
            }
            ZIP_CONCURRENCY.release();
        }
    }

    private long appendFileToZip(long user, long spaceId, long nid, String desiredPath, ZipOutputStream zos, Set<String> usedNames, long totalWritten) throws IOException {
        var source = drive.mediaSource(user, spaceId, nid, null);
        DriveModels.Content c = drive.completeContentByVerifiedTicket(spaceId, nid, source.versionId());
        if (totalWritten + c.size() > MAX_ZIP_BYTES) {
            throw new BizException(HttpStatus.PAYLOAD_TOO_LARGE, 413, "打包总大小超出 500 MB 上限");
        }
        String entryName = uniqueZipName(desiredPath, usedNames);
        zos.putNextEntry(new ZipEntry(entryName));
        try (InputStream in = Files.newInputStream(c.path())) {
            in.transferTo(zos);
        }
        zos.closeEntry();
        return totalWritten + c.size();
    }

    public Path resolveZipArtifact(long user, long jobId) {
        var rows = db.queryForList(
                "SELECT space_id, job_type, status, artifact_path, created_at FROM batch_job "
                        + "WHERE id=? AND user_id=? AND job_type IN ('ZIP_DOWNLOAD','ZIP_DOWNLOAD_PRIVATE')",
                jobId, user);
        if (rows.isEmpty() || rows.get(0).get("artifact_path") == null) {
            throw BizException.notFound("打包文件不存在或已过期");
        }
        var row = rows.get(0);
        if ("ZIP_DOWNLOAD_PRIVATE".equals(row.get("job_type"))) {
            long sid = ((Number) row.get("space_id")).longValue();
            drive.requirePrivateOrVaultSession(user, sid);
        }
        Object createdObj = row.get("created_at");
        if (createdObj instanceof LocalDateTime ldt && ldt.toInstant(ZoneOffset.UTC).plusSeconds(ZIP_EXPIRE_SECONDS).isBefore(Instant.now())) {
            throw BizException.notFound("打包文件已过期，请重新打包");
        }
        Path p = Path.of(String.valueOf(row.get("artifact_path"))).normalize();
        if (!p.startsWith(workerTmpDir) || !Files.isRegularFile(p)) {
            throw BizException.notFound("打包文件不存在");
        }
        return p;
    }

    public UserPreferences getPreferences(long user) {
        var rows = db.queryForList(
                "SELECT theme, density, file_view, file_sort, default_space_id FROM sys_user_setting WHERE user_id=? AND deleted=0 LIMIT 1",
                user);
        if (rows.isEmpty()) {
            return new UserPreferences("system", "comfortable", "list", "name", "");
        }
        var r = rows.get(0);
        return new UserPreferences(
                String.valueOf(r.get("theme")),
                String.valueOf(r.get("density")),
                String.valueOf(r.get("file_view")),
                String.valueOf(r.get("file_sort")),
                r.get("default_space_id") == null ? "" : String.valueOf(r.get("default_space_id")));
    }

    @Transactional
    public UserPreferences updatePreferences(long user, UserPreferences input) {
        Long defSpace = (input.defaultSpaceId() == null || input.defaultSpaceId().isBlank()) ? null : Long.parseLong(input.defaultSpaceId());
        Integer exists = db.queryForObject("SELECT COUNT(*) FROM sys_user_setting WHERE user_id=? AND deleted=0", Integer.class, user);
        if (exists == null || exists == 0) {
            db.update(
                    "INSERT INTO sys_user_setting(id, user_id, theme, density, file_view, file_sort, default_space_id, created_by, updated_by) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)",
                    IdWorker.getId(), user, safeVal(input.theme(), "system"), safeVal(input.density(), "comfortable"),
                    safeVal(input.fileView(), "list"), safeVal(input.fileSort(), "name"), defSpace, user, user);
        } else {
            db.update(
                    "UPDATE sys_user_setting SET theme=?, density=?, file_view=?, file_sort=?, default_space_id=?, updated_by=?, version=version+1 WHERE user_id=? AND deleted=0",
                    safeVal(input.theme(), "system"), safeVal(input.density(), "comfortable"),
                    safeVal(input.fileView(), "list"), safeVal(input.fileSort(), "name"), defSpace, user, user);
        }
        return getPreferences(user);
    }

    @Transactional
    public void recordAccess(long user, long spaceId, long nodeId) {
        String kind = db.queryForObject("SELECT kind FROM space WHERE id=? AND deleted=0", String.class, spaceId);
        if ("PRIVATE".equals(kind) || drive.isProtectedMedia(spaceId, nodeId)) return; // 私密内容不进入最近使用记录
        drive.resolveNodeAccess(user, spaceId, nodeId, false, false);
        db.update(
                "INSERT INTO user_recent_access(id, user_id, space_id, node_id, accessed_at) VALUES (?, ?, ?, ?, UTC_TIMESTAMP(3)) "
                        + "ON DUPLICATE KEY UPDATE accessed_at=UTC_TIMESTAMP(3)",
                IdWorker.getId(), user, spaceId, nodeId);
    }

    public List<RecentAccessItem> listRecent(long user) {
        var rows = db.queryForList(
                "SELECT r.id, r.space_id, s.name space_name, n.parent_id, n.id node_id, n.name, n.node_type, "
                        + "COALESCE(b.size_bytes, 0) size_bytes, COALESCE(v.mime_type, '') mime_type, r.accessed_at "
                        + "FROM user_recent_access r "
                        + "JOIN space s ON s.id=r.space_id AND s.deleted=0 AND s.status='ACTIVE' AND s.kind IN ('PERSONAL','SHARED') "
                        + "JOIN file_node n ON n.id=r.node_id AND n.space_id=r.space_id AND n.live_photo_owner_id IS NULL AND n.deleted_at IS NULL AND n.hidden=FALSE "
                        + "LEFT JOIN file_version v ON v.id=n.current_version_id "
                        + "LEFT JOIN blob_object b ON b.id=v.blob_id "
                        + "WHERE r.user_id=? ORDER BY r.accessed_at DESC LIMIT 50",
                user);
        List<RecentAccessItem> out = new ArrayList<>();
        for (var r : rows) {
            long sid = ((Number) r.get("space_id")).longValue();
            long nid = ((Number) r.get("node_id")).longValue();
            if (drive.isProtectedMedia(sid, nid)) continue;
            try {
                drive.resolveNodeAccess(user, sid, nid, false, false);
            } catch (BizException ex) {
                continue;
            }
            String ts = r.get("accessed_at") instanceof LocalDateTime ldt ? ldt.toInstant(ZoneOffset.UTC).toString() : "";
            out.add(new RecentAccessItem(
                    String.valueOf(nid), String.valueOf(sid), String.valueOf(r.get("space_name")),
                    String.valueOf(r.get("parent_id")), String.valueOf(r.get("name")),
                    String.valueOf(r.get("node_type")), ((Number) r.get("size_bytes")).longValue(),
                    String.valueOf(r.get("mime_type")), ts));
        }
        return out;
    }

    public FileProgressView getFileProgress(long user, long spaceId, long nodeId) {
        drive.resolveNodeAccess(user, spaceId, nodeId, false, false);
        var rows = db.queryForList(
                "SELECT progress_type, position_value, updated_at FROM user_file_progress WHERE user_id=? AND node_id=?",
                user, nodeId);
        if (rows.isEmpty()) return null;
        var row = rows.get(0);
        String ts = row.get("updated_at") instanceof LocalDateTime ldt ? ldt.toInstant(ZoneOffset.UTC).toString() : "";
        return new FileProgressView(
                String.valueOf(nodeId),
                String.valueOf(row.get("progress_type")),
                ((Number) row.get("position_value")).doubleValue(),
                ts);
    }

    @Transactional
    public FileProgressView saveFileProgress(long user, long spaceId, long nodeId, FileProgressInput input) {
        drive.resolveNodeAccess(user, spaceId, nodeId, false, false);
        double pos = Double.isFinite(input.positionValue()) && input.positionValue() >= 0 ? input.positionValue() : 0.0;
        db.update(
                "INSERT INTO user_file_progress(id, user_id, node_id, progress_type, position_value, updated_at) "
                        + "VALUES (?, ?, ?, ?, ?, UTC_TIMESTAMP(3)) "
                        + "ON DUPLICATE KEY UPDATE progress_type=VALUES(progress_type), position_value=VALUES(position_value), updated_at=UTC_TIMESTAMP(3)",
                IdWorker.getId(), user, nodeId, input.progressType(), pos);
        return getFileProgress(user, spaceId, nodeId);
    }

    private static String uniqueZipName(String name, Set<String> used) {
        if (used.add(name)) return name;
        for (int i = 1; i < 1000; i++) {
            String candidate = "(" + i + ")_" + name;
            if (used.add(candidate)) return candidate;
        }
        return UUID.randomUUID() + "_" + name;
    }

    private static String safeVal(String v, String def) {
        return (v == null || v.isBlank()) ? def : v.strip();
    }
}
