package com.wanyue.cloud.modules.drive;

import com.baomidou.mybatisplus.core.toolkit.IdWorker;
import com.wanyue.cloud.common.exception.BizException;
import com.wanyue.cloud.common.result.R;
import com.wanyue.cloud.modules.drive.storage.DatabaseStorageProvider;
import com.wanyue.cloud.modules.drive.storage.S3StorageProvider;
import com.wanyue.cloud.modules.drive.storage.SecretCipher;
import jakarta.validation.Valid;
import jakarta.validation.constraints.*;
import org.springframework.http.HttpStatus;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.security.access.prepost.PreAuthorize;
import org.springframework.security.core.Authentication;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.web.bind.annotation.*;

import java.io.ByteArrayInputStream;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.*;

@RestController
@RequestMapping("/api/v1/admin")
@PreAuthorize("hasRole('SUPER_ADMIN')")
public class AdminController {
    private final JdbcTemplate db;
    private final UploadService uploadService;
    private final SecretCipher cipher;
    private final S3StorageProvider s3Provider;
    private final DatabaseStorageProvider dbProvider;
    private final com.wanyue.cloud.modules.ops.SystemPolicyService policyService;
    @org.springframework.beans.factory.annotation.Autowired(required = false)
    private com.wanyue.cloud.modules.drive.storage.StorageRouterService storageRouter;
    @org.springframework.beans.factory.annotation.Autowired(required = false)
    private AdminUserService adminUserService;
    @org.springframework.beans.factory.annotation.Autowired(required = false)
    private com.wanyue.cloud.modules.ops.AdminAuditService auditService;
    @org.springframework.beans.factory.annotation.Autowired(required = false)
    private com.wanyue.cloud.common.mail.MailService mailService;
    @org.springframework.beans.factory.annotation.Autowired(required = false)
    private DriveService driveService;
    @org.springframework.beans.factory.annotation.Autowired(required = false)
    private com.wanyue.cloud.modules.message.MessageEventHub messageEventHub;
    @org.springframework.beans.factory.annotation.Autowired(required = false)
    private com.wanyue.cloud.modules.drive.share.ShareEventHub shareEventHub;

    private void audit(Authentication auth, String action, String targetType, String targetId, String detail) {
        if (auditService == null) return;
        Authentication effective = auth != null ? auth
                : org.springframework.security.core.context.SecurityContextHolder.getContext().getAuthentication();
        if (effective != null && effective.getPrincipal() instanceof com.wanyue.cloud.common.security.UserIdPrincipal principal) {
            auditService.record(principal.userId(), action, targetType, targetId, detail);
        }
    }

    private void evictStorageProfileCache() {
        if (storageRouter != null) storageRouter.evictCache();
    }

    public AdminController(
            JdbcTemplate db,
            UploadService uploadService,
            SecretCipher cipher,
            S3StorageProvider s3Provider,
            DatabaseStorageProvider dbProvider,
            com.wanyue.cloud.modules.ops.SystemPolicyService policyService) {
        this.db = db;
        this.uploadService = uploadService;
        this.cipher = cipher;
        this.s3Provider = s3Provider;
        this.dbProvider = dbProvider;
        this.policyService = policyService;
    }

    @GetMapping("/stats")
    public R<Map<String, Object>> stats() {
        Map<String, Object> out = new LinkedHashMap<>();
        out.put("users", db.queryForObject("SELECT COUNT(*) FROM sys_user WHERE deleted=0", Long.class));
        out.put("spaces", db.queryForObject("SELECT COUNT(*) FROM space WHERE deleted=0", Long.class));
        out.put("files", db.queryForObject("SELECT COUNT(*) FROM file_node WHERE node_type='FILE' AND deleted_at IS NULL", Long.class));
        out.put("bytes", db.queryForObject("SELECT COALESCE(SUM(size_bytes),0) FROM blob_object", Long.class));
        out.put("unresolvedErrors", safeCount("SELECT COUNT(*) FROM sys_error_report WHERE resolved=0"));
        out.put("activeUploads", safeCount("SELECT COUNT(*) FROM upload_session WHERE status IN ('UPLOADING','QUEUED','PROCESSING')"));
        out.put("deadLetterJobs", safeCount("SELECT COUNT(*) FROM async_job WHERE status='DEAD_LETTER'"));
        return R.ok(out);
    }

    private long safeCount(String sql) {
        try {
            Long n = db.queryForObject(sql, Long.class);
            return n == null ? 0L : n;
        } catch (Exception ignored) {
            return 0L;
        }
    }

    @GetMapping("/users")
    public R<List<Map<String, Object>>> users(
            @RequestParam(defaultValue = "1") int page,
            @RequestParam(defaultValue = "50") int pageSize,
            @RequestParam(required = false) String query,
            @RequestParam(required = false) Integer status) {
        int safe = Math.max(1, page);
        int limit = Math.max(1, Math.min(100, pageSize));
        StringBuilder sql = new StringBuilder(
                "SELECT CAST(u.id AS CHAR) id, u.display_name displayName, u.status, u.registered_at registeredAt, "
                        + "u.quota_bytes customQuotaBytes, "
                        + "COALESCE((SELECT ai.identifier FROM auth_identity ai WHERE ai.user_id=u.id AND ai.identity_type='EMAIL' AND ai.deleted=0 ORDER BY ai.is_primary DESC, ai.id ASC LIMIT 1), '') email, "
                        + "EXISTS(SELECT 1 FROM auth_user_role ur JOIN auth_role r ON r.id=ur.role_id WHERE ur.user_id=u.id AND ur.deleted=0 AND r.role_code='SUPER_ADMIN') isAdmin "
                        + "FROM sys_user u WHERE u.deleted=0 ");
        List<Object> args = new ArrayList<>();
        if (status != null) {
            sql.append("AND u.status=? ");
            args.add(status);
        }
        String q = query == null ? "" : query.strip();
        if (!q.isEmpty()) {
            sql.append("AND (LOWER(u.display_name) LIKE ? OR CAST(u.id AS CHAR)=? OR EXISTS(SELECT 1 FROM auth_identity ai WHERE ai.user_id=u.id AND ai.deleted=0 AND LOWER(ai.identifier) LIKE ?)) ");
            String like = "%" + q.toLowerCase(Locale.ROOT) + "%";
            args.add(like);
            args.add(q);
            args.add(like);
        }
        sql.append("ORDER BY u.registered_at DESC, u.id DESC LIMIT ? OFFSET ?");
        args.add(limit);
        args.add((long) (safe - 1) * limit);
        var rows = db.queryForList(sql.toString(), args.toArray());
        long defaultQuota = policyService.userDefaultQuotaBytes();
        for (var row : rows) {
            row.put("isAdmin", toBool(row.get("isAdmin")));
            long uid = Long.parseLong(String.valueOf(row.get("id")));
            row.put("usedBytes", driveService != null ? driveService.usedBytes(uid) : 0L);
            Object custom = row.get("customQuotaBytes");
            row.put("quotaBytes", custom != null ? ((Number) custom).longValue() : defaultQuota);
        }
        return R.ok(rows);
    }

    @GetMapping("/users/count")
    public R<Long> usersCount(
            @RequestParam(required = false) String query,
            @RequestParam(required = false) Integer status) {
        StringBuilder sql = new StringBuilder("SELECT COUNT(*) FROM sys_user u WHERE u.deleted=0 ");
        List<Object> args = new ArrayList<>();
        if (status != null) {
            sql.append("AND u.status=? ");
            args.add(status);
        }
        String q = query == null ? "" : query.strip();
        if (!q.isEmpty()) {
            sql.append("AND (LOWER(u.display_name) LIKE ? OR CAST(u.id AS CHAR)=? OR EXISTS(SELECT 1 FROM auth_identity ai WHERE ai.user_id=u.id AND ai.deleted=0 AND LOWER(ai.identifier) LIKE ?)) ");
            String like = "%" + q.toLowerCase(Locale.ROOT) + "%";
            args.add(like);
            args.add(q);
            args.add(like);
        }
        Long count = db.queryForObject(sql.toString(), Long.class, args.toArray());
        return R.ok(count == null ? 0L : count);
    }

    public record Status(@Min(0) @Max(2) int status) {}

    @PutMapping("/users/{id}/status")
    @Transactional
    public R<Void> status(Authentication auth, @PathVariable long id, @Valid @RequestBody Status input) {
        if (id == DriveController.user(auth)) throw BizException.conflict("不能禁用当前账号");
        if (db.queryForObject("SELECT COUNT(*) FROM auth_user_role ur JOIN auth_role r ON r.id=ur.role_id WHERE ur.user_id=? AND ur.deleted=0 AND r.role_code='SUPER_ADMIN'", Long.class, id) > 0)
            throw BizException.conflict("超级管理员状态不能在此修改");
        if (db.update("UPDATE sys_user SET status=? WHERE id=? AND deleted=0", input.status(), id) != 1)
            throw BizException.notFound("用户不存在");
        db.update("UPDATE auth_user_security SET session_version=session_version+1 WHERE user_id=? AND deleted=0", id);
        if (input.status() != 1) {
            // 禁用/冻结账号时，全面撤销刷新令牌、私密会话、外链与在途上传，彻底封堵逃逸通道
            db.update("UPDATE auth_session SET revoked_at=UTC_TIMESTAMP(3), revoke_reason='ADMIN_DISABLED' WHERE user_id=? AND revoked_at IS NULL AND deleted=0", id);
            db.update("UPDATE private_space_session SET revoked_at=UTC_TIMESTAMP(3) WHERE user_id=? AND revoked_at IS NULL", id);
            db.update("UPDATE share_link SET disabled_at=UTC_TIMESTAMP(3) WHERE creator_user_id=? AND disabled_at IS NULL", id);
            db.update("UPDATE upload_session SET status='CANCELLED', completion_error='账号已被禁用', completion_private_token=NULL, last_activity_at=UTC_TIMESTAMP(3) WHERE user_id=? AND status IN ('UPLOADING','QUEUED','FAILED')", id);
            if (messageEventHub != null) messageEventHub.closeUser(id);
            if (shareEventHub != null) shareEventHub.closeUser(id);
        }
        audit(auth, "UPDATE_USER_STATUS", "USER", String.valueOf(id), "修改用户 #" + id + " 状态为 " + input.status());
        return R.ok();
    }

    public record CreateUserInput(
            @NotBlank @Email @Size(max = 120) String email,
            @Size(max = 60) String displayName,
            @NotBlank @Size(min = 8, max = 32) String password,
            @Min(0) @Max(102400) Long quotaGb) {}

    public record UpdateQuotaInput(@Min(0) @Max(102400) Long quotaGb) {}

    public record ResetPasswordInput(@NotBlank @Size(min = 8, max = 32) String newPassword) {}

    @PostMapping("/users")
    public R<Map<String, Object>> createUser(Authentication auth, @Valid @RequestBody CreateUserInput input) {
        if (adminUserService == null) throw new BizException(HttpStatus.SERVICE_UNAVAILABLE, 503, "用户管理服务不可用");
        String userId = adminUserService.createUser(input.email(), input.displayName(), input.password(), input.quotaGb());
        audit(auth, "CREATE_USER", "USER", userId, "管理员创建用户 " + input.email().strip());
        return R.ok(Map.of("id", userId));
    }

    @PutMapping("/users/{id}/quota")
    public R<Void> updateUserQuota(Authentication auth, @PathVariable long id, @Valid @RequestBody UpdateQuotaInput input) {
        if (adminUserService == null) throw new BizException(HttpStatus.SERVICE_UNAVAILABLE, 503, "用户管理服务不可用");
        adminUserService.updateQuota(id, input.quotaGb());
        audit(auth, "UPDATE_USER_QUOTA", "USER", String.valueOf(id),
                "调整用户 #" + id + " 配额为 " + (input.quotaGb() == null ? "系统默认" : input.quotaGb() + " GB"));
        return R.ok();
    }

    @PostMapping("/users/{id}/force-logout")
    public R<Void> forceLogoutUser(Authentication auth, @PathVariable long id) {
        if (adminUserService == null) throw new BizException(HttpStatus.SERVICE_UNAVAILABLE, 503, "用户管理服务不可用");
        adminUserService.forceLogout(DriveController.user(auth), id);
        audit(auth, "FORCE_LOGOUT_USER", "USER", String.valueOf(id), "强制下线用户 #" + id + " 所有设备");
        return R.ok();
    }

    @PostMapping("/users/{id}/reset-password")
    public R<Void> resetUserPassword(Authentication auth, @PathVariable long id, @Valid @RequestBody ResetPasswordInput input) {
        if (adminUserService == null) throw new BizException(HttpStatus.SERVICE_UNAVAILABLE, 503, "用户管理服务不可用");
        adminUserService.resetPassword(DriveController.user(auth), id, input.newPassword());
        audit(auth, "RESET_USER_PASSWORD", "USER", String.valueOf(id), "管理员重置用户 #" + id + " 登录密码");
        return R.ok();
    }

    public record StorageProfileInput(
            @NotBlank @Size(max = 100) String name,
            @Pattern(regexp = "LOCAL|S3|DB") String provider,
            @Size(max = 1024) String rootPath,
            @Size(max = 512) String endpoint,
            @Size(max = 128) String bucket,
            @Size(max = 64) String region,
            @Size(max = 255) String accessKey,
            @Size(max = 255) String secretKey,
            Long maxFileBytes,
            @Pattern(regexp="PROXY|DIRECT|AUTO") String uploadMode,
            @Min(0) Long directThresholdBytes,
            @Min(5242880) @Max(67108864) Integer directChunkSize,
            @Min(1) @Max(6) Integer directConcurrency,
            @Min(60) @Max(3600) Integer directUrlTtl,
            Boolean directFallback,
            @Pattern(regexp="AUTO|DIRECT|PROXY") String playbackMode,
            @Size(max=512) String playbackEndpoint) {
        public StorageProfileInput(String name, String provider, String rootPath, String endpoint, String bucket,
                                   String region, String accessKey, String secretKey, Long maxFileBytes, String uploadMode,
                                   Long directThresholdBytes, Integer directChunkSize, Integer directConcurrency, Integer directUrlTtl, Boolean directFallback) {
            this(name, provider, rootPath, endpoint, bucket, region, accessKey, secretKey, maxFileBytes, uploadMode,
                    directThresholdBytes, directChunkSize, directConcurrency, directUrlTtl, directFallback, null, null);
        }
    }

    private void savePlaybackSettings(long id, StorageProfileInput input) {
        if (input.playbackMode() == null && input.playbackEndpoint() == null) return;
        String mode = input.playbackMode() == null ? "AUTO" : input.playbackMode();
        if (!"S3".equals(input.provider())) {
            if ("DIRECT".equals(mode)) throw BizException.conflict("仅对象存储支持签名直连播放");
            mode = "PROXY";
        }
        String endpoint = input.playbackEndpoint() == null ? "" : input.playbackEndpoint().strip();
        if (!endpoint.isBlank()) {
            try {
                var uri = java.net.URI.create(endpoint);
                if (!("http".equals(uri.getScheme()) || "https".equals(uri.getScheme())) || uri.getHost() == null
                        || uri.getUserInfo() != null || uri.getQuery() != null || uri.getFragment() != null) throw new IllegalArgumentException();
            } catch (IllegalArgumentException e) { throw new BizException(HttpStatus.BAD_REQUEST, 400, "播放端点必须是有效的 HTTP/HTTPS 对象存储地址"); }
        }
        db.update("UPDATE storage_profile SET playback_mode=?,playback_endpoint=? WHERE id=?", mode, endpoint.isEmpty() ? null : endpoint, id);
    }

    private void saveUploadSettings(long id, StorageProfileInput input) {
        String mode = input.uploadMode() == null ? "PROXY" : input.uploadMode();
        if (!"S3".equals(input.provider()) && !"PROXY".equals(mode)) throw BizException.conflict("仅 S3 对象存储支持直传");
        db.update("UPDATE storage_profile SET upload_mode=?,direct_threshold_bytes=?,direct_chunk_size=?,direct_concurrency=?,direct_url_ttl=?,direct_fallback=? WHERE id=?",
                mode, input.directThresholdBytes() == null ? 104857600L : input.directThresholdBytes(),
                input.directChunkSize() == null ? 16777216 : input.directChunkSize(),
                input.directConcurrency() == null ? 3 : input.directConcurrency(),
                input.directUrlTtl() == null ? 900 : input.directUrlTtl(), Boolean.TRUE.equals(input.directFallback()), id);
    }

    @GetMapping("/storage-profiles")
    public R<List<Map<String, Object>>> storageProfiles() {
        var rows = db.queryForList(
                "SELECT CAST(p.id AS CHAR) id, p.name, p.provider, p.root_path rootPath, p.endpoint, p.bucket, p.region, "
                        + "p.access_key accessKey, (p.secret_cipher IS NOT NULL AND p.secret_cipher <> '') hasSecret, "
                        + "p.max_file_bytes maxFileBytes, p.is_default isDefault, p.upload_mode uploadMode, p.direct_threshold_bytes directThresholdBytes, "
                        + "p.direct_chunk_size directChunkSize, p.direct_concurrency directConcurrency, p.direct_url_ttl directUrlTtl, p.direct_fallback directFallback, p.playback_mode playbackMode, p.playback_endpoint playbackEndpoint, "
                        + "COUNT(b.id) objectCount, COALESCE(SUM(b.size_bytes), 0) totalBytes "
                        + "FROM storage_profile p LEFT JOIN blob_object b ON b.storage_profile_id = p.id "
                        + "GROUP BY p.id, p.name, p.provider, p.root_path, p.endpoint, p.bucket, p.region, p.access_key, p.secret_cipher, p.max_file_bytes, p.is_default "
                        + "ORDER BY p.is_default DESC, p.id ASC");
        for (var row : rows) {
            row.put("hasSecret", toBool(row.get("hasSecret")));
            row.put("isDefault", toBool(row.get("isDefault")));
        }
        return R.ok(rows);
    }

    private static boolean toBool(Object value) {
        if (value instanceof Boolean b) return b;
        if (value instanceof Number n) return n.intValue() != 0;
        return "true".equalsIgnoreCase(String.valueOf(value)) || "1".equals(String.valueOf(value));
    }

    @PostMapping("/storage-profiles")
    @Transactional
    public R<String> createStorageProfile(@Valid @RequestBody StorageProfileInput input) {
        String provider = input.provider();
        String root = input.rootPath() == null ? "" : input.rootPath().strip();
        if ("LOCAL".equals(provider)) {
            if (root.isEmpty() || root.contains("..")) {
                throw new BizException(HttpStatus.BAD_REQUEST, 400, "本地存储路径不能为空且不允许包含相对上级引用");
            }
        } else if ("S3".equals(provider)) {
            if (input.endpoint() == null || input.endpoint().isBlank() || input.bucket() == null || input.bucket().isBlank()) {
                throw new BizException(HttpStatus.BAD_REQUEST, 400, "S3 存储必须提供 Endpoint 和 Bucket");
            }
            if (root.isEmpty()) root = "s3://" + input.bucket().strip();
        } else {
            if (root.isEmpty()) root = "db://blob_db_content";
        }
        String encryptedSecret = (input.secretKey() == null || input.secretKey().isBlank()) ? null : cipher.encrypt(input.secretKey().strip());
        long id = IdWorker.getId();
        db.update(
                "INSERT INTO storage_profile(id, name, provider, root_path, endpoint, bucket, region, access_key, secret_cipher, max_file_bytes, is_default) "
                        + "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, FALSE)",
                id, input.name().strip(), provider, root,
                input.endpoint() == null ? null : input.endpoint().strip(),
                input.bucket() == null ? null : input.bucket().strip(),
                input.region() == null ? null : input.region().strip(),
                input.accessKey() == null ? null : input.accessKey().strip(),
                encryptedSecret,
                input.maxFileBytes());
        saveUploadSettings(id, input);
        savePlaybackSettings(id, input);
        evictStorageProfileCache();
        audit(null, "CREATE_STORAGE_PROFILE", "STORAGE_PROFILE", String.valueOf(id), "新建存储实例 " + input.name().strip() + " (" + provider + ")");
        return R.ok(String.valueOf(id));
    }

    @PutMapping("/storage-profiles/{id}")
    @Transactional
    public R<Void> updateStorageProfile(@PathVariable long id, @Valid @RequestBody StorageProfileInput input) {
        var existing = db.queryForList("SELECT id, provider, root_path, endpoint, bucket FROM storage_profile WHERE id=?", id);
        if (existing.isEmpty()) throw BizException.notFound("存储实例不存在");
        var oldProfile = existing.get(0);
        String provider = input.provider();
        String root = input.rootPath() == null ? "" : input.rootPath().strip();
        if ("LOCAL".equals(provider)) {
            if (root.isEmpty() || root.contains("..")) {
                throw new BizException(HttpStatus.BAD_REQUEST, 400, "本地存储路径不能为空且不允许包含相对上级引用");
            }
        } else if ("S3".equals(provider)) {
            if (input.endpoint() == null || input.endpoint().isBlank() || input.bucket() == null || input.bucket().isBlank()) {
                throw new BizException(HttpStatus.BAD_REQUEST, 400, "S3 存储必须提供 Endpoint 和 Bucket");
            }
            if (root.isEmpty()) root = "s3://" + input.bucket().strip();
        } else {
            if (root.isEmpty()) root = "db://blob_db_content";
        }
        // 已投产并关联对象或活跃上传的存储实例，禁止变更底层定位字段（provider / rootPath / endpoint / bucket），防止历史文件全量 404
        String newBucket = input.bucket() == null ? null : input.bucket().strip();
        String newEndpoint = input.endpoint() == null ? null : input.endpoint().strip();
        boolean locatorChanged = !Objects.equals(String.valueOf(oldProfile.get("provider")), provider)
                || !Objects.equals(String.valueOf(oldProfile.get("root_path")), root)
                || ("S3".equals(provider) && (!Objects.equals(oldProfile.get("bucket"), newBucket) || !Objects.equals(oldProfile.get("endpoint"), newEndpoint)));
        if (locatorChanged) {
            Long blobCount = db.queryForObject("SELECT COUNT(*) FROM blob_object WHERE storage_profile_id=?", Long.class, id);
            Long assetCount = db.queryForObject("SELECT COUNT(*) FROM sys_asset WHERE storage_profile_id=?", Long.class, id);
            Long previewCount = db.queryForObject("SELECT COUNT(*) FROM preview_asset WHERE storage_profile_id=?", Long.class, id);
            Long activeUploads = db.queryForObject("SELECT COUNT(*) FROM upload_session WHERE storage_profile_id=? AND status IN ('UPLOADING','QUEUED','PROCESSING')", Long.class, id);
            if ((blobCount != null && blobCount > 0) || (assetCount != null && assetCount > 0)
                    || (previewCount != null && previewCount > 0) || (activeUploads != null && activeUploads > 0)) {
                throw BizException.conflict("该存储实例已关联文件对象或活跃上传任务，禁止修改驱动类型、存储路径、Endpoint 或 Bucket；如需切换请新建存储实例");
            }
        }
        db.update(
                "UPDATE storage_profile SET name=?, provider=?, root_path=?, endpoint=?, bucket=?, region=?, access_key=?, max_file_bytes=? WHERE id=?",
                input.name().strip(), provider, root,
                input.endpoint() == null ? null : input.endpoint().strip(),
                input.bucket() == null ? null : input.bucket().strip(),
                input.region() == null ? null : input.region().strip(),
                input.accessKey() == null ? null : input.accessKey().strip(),
                input.maxFileBytes(), id);
        if (input.secretKey() != null && !input.secretKey().isBlank()) {
            db.update("UPDATE storage_profile SET secret_cipher=? WHERE id=?",
                    cipher.encrypt(input.secretKey().strip()), id);
        }
        saveUploadSettings(id, input);
        savePlaybackSettings(id, input);
        evictStorageProfileCache();
        audit(null, "UPDATE_STORAGE_PROFILE", "STORAGE_PROFILE", String.valueOf(id), "更新存储实例 #" + id + " (" + input.name().strip() + ")");
        return R.ok();
    }

    public record StorageProfileTestInput(
            Long id,
            @Pattern(regexp = "LOCAL|S3|DB") String provider,
            @Size(max = 1024) String rootPath,
            @Size(max = 512) String endpoint,
            @Size(max = 128) String bucket,
            @Size(max = 64) String region,
            @Size(max = 255) String accessKey,
            @Size(max = 255) String secretKey) {}

    /** 表单即时测试：无需先入库即可探测 LOCAL / S3 / DB 连通性；编辑场景若未填 secretKey 自动复用库内密文 */
    @PostMapping("/storage-profiles/test-config")
    public R<Map<String, Object>> testStorageProfileConfig(@Valid @RequestBody StorageProfileTestInput input) {
        String provider = input.provider();
        if ("S3".equalsIgnoreCase(provider)) {
            String secret = input.secretKey() == null ? "" : input.secretKey().strip();
            if (secret.isEmpty() && input.id() != null) {
                var rows = db.queryForList("SELECT secret_cipher FROM storage_profile WHERE id=?", input.id());
                if (!rows.isEmpty() && rows.get(0).get("secret_cipher") != null) {
                    secret = cipher.decrypt(String.valueOf(rows.get(0).get("secret_cipher")));
                }
            }
            return R.ok(s3Provider.testConnection(
                    input.endpoint() == null ? "" : input.endpoint().strip(),
                    input.bucket() == null ? "" : input.bucket().strip(),
                    input.region() == null || input.region().isBlank() ? "us-east-1" : input.region().strip(),
                    input.accessKey() == null ? "" : input.accessKey().strip(),
                    secret));
        }
        if ("DB".equalsIgnoreCase(provider)) {
            long start = System.currentTimeMillis();
            try {
                var stored = dbProvider.put("probe/" + IdWorker.getId(), new ByteArrayInputStream("probe".getBytes(StandardCharsets.UTF_8)), 1024);
                boolean ok = dbProvider.exists(stored.key());
                dbProvider.delete(stored.key());
                return R.ok(Map.of("ok", ok, "provider", "DB", "elapsedMs", System.currentTimeMillis() - start));
            } catch (IOException e) {
                throw new BizException(HttpStatus.SERVICE_UNAVAILABLE, 16003, "数据库存储探针失败: " + e.getMessage());
            }
        }
        String root = input.rootPath() == null ? "" : input.rootPath().strip();
        if (root.isEmpty() || root.contains("..")) {
            throw new BizException(HttpStatus.BAD_REQUEST, 400, "本地存储路径不能为空且不允许包含相对上级引用");
        }
        long start = System.currentTimeMillis();
        Path dir = Path.of(root).toAbsolutePath().normalize();
        try {
            Files.createDirectories(dir);
            Path probe = Files.createTempFile(dir, ".storage-probe-", ".tmp");
            Files.writeString(probe, "ok");
            Files.deleteIfExists(probe);
            return R.ok(Map.of("ok", true, "path", dir.toString(), "elapsedMs", System.currentTimeMillis() - start));
        } catch (IOException e) {
            throw new BizException(HttpStatus.SERVICE_UNAVAILABLE, 16003, "本地存储目录不可写: " + e.getMessage());
        }
    }

    @PutMapping("/storage-profiles/{id}/default")
    @Transactional
    public R<Void> setDefaultStorageProfile(@PathVariable long id) {
        Integer exists = db.queryForObject("SELECT COUNT(*) FROM storage_profile WHERE id=?", Integer.class, id);
        if (exists == null || exists == 0) throw BizException.notFound("存储实例不存在");
        db.update("UPDATE storage_profile SET is_default=FALSE WHERE is_default=TRUE");
        db.update("UPDATE storage_profile SET is_default=TRUE WHERE id=?", id);
        evictStorageProfileCache();
        audit(null, "SET_DEFAULT_STORAGE", "STORAGE_PROFILE", String.valueOf(id), "切换默认存储实例为 #" + id);
        return R.ok();
    }

    @DeleteMapping("/storage-profiles/{id}")
    @Transactional
    public R<Void> deleteStorageProfile(@PathVariable long id) {
        var rows = db.queryForList("SELECT is_default FROM storage_profile WHERE id=?", id);
        if (rows.isEmpty()) throw BizException.notFound("存储实例不存在");
        if (toBool(rows.get(0).get("is_default"))) {
            throw BizException.conflict("默认存储实例不能删除，请先切换其他实例为默认");
        }
        Long blobCount = db.queryForObject("SELECT COUNT(*) FROM blob_object WHERE storage_profile_id=?", Long.class, id);
        Long assetCount = db.queryForObject("SELECT COUNT(*) FROM sys_asset WHERE storage_profile_id=?", Long.class, id);
        if ((blobCount != null && blobCount > 0) || (assetCount != null && assetCount > 0)) {
            throw BizException.conflict("该存储实例仍关联有文件对象，无法直接删除");
        }
        Long uploadCount = db.queryForObject("SELECT COUNT(*) FROM upload_session WHERE storage_profile_id=? AND (status IN ('QUEUED','PROCESSING') OR status IN ('UPLOADING','FAILED') AND expires_at>UTC_TIMESTAMP(3))", Long.class, id);
        if (uploadCount != null && uploadCount > 0) throw BizException.conflict("该存储实例仍有未完成上传，请先完成或取消任务");
        Long routedCount = db.queryForObject(
                "SELECT COUNT(*) FROM sys_policy WHERE policy_key IN ('storage.route.user_files','storage.route.site_assets','storage.route.user_avatars') AND policy_value=?",
                Long.class, String.valueOf(id));
        if (routedCount != null && routedCount > 0) {
            throw BizException.conflict("该存储实例已被业务存储路由绑定，请先在业务存储策略中解绑");
        }
        db.update("DELETE FROM storage_profile WHERE id=?", id);
        evictStorageProfileCache();
        audit(null, "DELETE_STORAGE_PROFILE", "STORAGE_PROFILE", String.valueOf(id), "删除存储实例 #" + id);
        return R.ok();
    }

    public record StorageRoutingInput(
            @Size(max = 32) String userFilesProfileId,
            @Size(max = 32) String siteAssetsProfileId,
            @Size(max = 32) String userAvatarsProfileId) {}

    @GetMapping("/storage-routing")
    public R<Map<String, String>> getStorageRouting() {
        Map<String, String> out = new LinkedHashMap<>();
        out.put("userFilesProfileId", readPolicy("storage.route.user_files", "").strip());
        out.put("siteAssetsProfileId", readPolicy("storage.route.site_assets", "").strip());
        out.put("userAvatarsProfileId", readPolicy("storage.route.user_avatars", "").strip());
        return R.ok(out);
    }

    @PutMapping("/storage-routing")
    @Transactional
    public R<Map<String, String>> updateStorageRouting(@Valid @RequestBody StorageRoutingInput input) {
        saveStorageRoute("storage.route.user_files", input.userFilesProfileId());
        saveStorageRoute("storage.route.site_assets", input.siteAssetsProfileId());
        saveStorageRoute("storage.route.user_avatars", input.userAvatarsProfileId());
        policyService.invalidateCache();
        audit(null, "UPDATE_STORAGE_ROUTING", "STORAGE_ROUTING", "ALL", "更新业务存储路由配置");
        return getStorageRouting();
    }

    private void saveStorageRoute(String key, String rawProfileId) {
        String val = rawProfileId == null ? "" : rawProfileId.strip();
        if (!val.isEmpty()) {
            long pid;
            try {
                pid = Long.parseLong(val);
            } catch (NumberFormatException e) {
                throw new BizException(HttpStatus.BAD_REQUEST, 400, "无效的存储实例 ID");
            }
            Integer exists = db.queryForObject("SELECT COUNT(*) FROM storage_profile WHERE id=?", Integer.class, pid);
            if (exists == null || exists == 0) {
                throw BizException.notFound("指定的存储实例不存在");
            }
        }
        upsertPolicy(key, val);
    }

    @PostMapping("/storage-profiles/{id}/test")
    public R<Map<String, Object>> testStorageProfile(@PathVariable long id) {
        var rows = db.queryForList("SELECT provider, root_path, endpoint, bucket, region, access_key, secret_cipher FROM storage_profile WHERE id=?", id);
        if (rows.isEmpty()) throw BizException.notFound("存储实例不存在");
        var row = rows.get(0);
        String provider = String.valueOf(row.get("provider"));
        if ("S3".equalsIgnoreCase(provider)) {
            String secret = cipher.decrypt(row.get("secret_cipher") == null ? "" : String.valueOf(row.get("secret_cipher")));
            return R.ok(s3Provider.testConnection(
                    row.get("endpoint") == null ? "" : String.valueOf(row.get("endpoint")),
                    row.get("bucket") == null ? "" : String.valueOf(row.get("bucket")),
                    row.get("region") == null ? "us-east-1" : String.valueOf(row.get("region")),
                    row.get("access_key") == null ? "" : String.valueOf(row.get("access_key")),
                    secret));
        }
        if ("DB".equalsIgnoreCase(provider)) {
            long start = System.currentTimeMillis();
            try {
                var stored = dbProvider.put("probe/" + IdWorker.getId(), new ByteArrayInputStream("probe".getBytes(StandardCharsets.UTF_8)), 1024);
                boolean ok = dbProvider.exists(stored.key());
                dbProvider.delete(stored.key());
                return R.ok(Map.of("ok", ok, "provider", "DB", "elapsedMs", System.currentTimeMillis() - start));
            } catch (IOException e) {
                throw new BizException(HttpStatus.SERVICE_UNAVAILABLE, 16003, "数据库存储探针失败: " + e.getMessage());
            }
        }
        String rootPath = String.valueOf(row.get("root_path"));
        long start = System.currentTimeMillis();
        Path dir = Path.of(rootPath).toAbsolutePath().normalize();
        try {
            Files.createDirectories(dir);
            Path probe = Files.createTempFile(dir, ".storage-probe-", ".tmp");
            Files.writeString(probe, "ok");
            Files.deleteIfExists(probe);
            long elapsed = System.currentTimeMillis() - start;
            return R.ok(Map.of("ok", true, "path", dir.toString(), "elapsedMs", elapsed));
        } catch (IOException e) {
            throw new BizException(HttpStatus.SERVICE_UNAVAILABLE, 16003, "本地存储目录不可写: " + e.getMessage());
        }
    }

    @GetMapping("/tasks")
    public R<Map<String, Object>> tasks(
            @RequestParam(required = false) String status,
            @RequestParam(required = false) String keyword,
            @RequestParam(defaultValue = "true") boolean aggregate,
            @RequestParam(defaultValue = "1") int page,
            @RequestParam(defaultValue = "20") int pageSize) {
        int safePage = Math.max(1, page);
        int safeSize = Math.max(1, Math.min(100, pageSize));
        var summaryRows = db.queryForList("SELECT status, COUNT(*) cnt FROM upload_session GROUP BY status");
        Long staleCountObj = db.queryForObject(
                "SELECT COUNT(*) FROM upload_session WHERE status='UPLOADING' AND COALESCE(last_activity_at, created_at) < DATE_SUB(UTC_TIMESTAMP(3), INTERVAL ? MINUTE)",
                Long.class, UploadService.STALE_UPLOAD_MINUTES);
        Map<String, Long> counts = new LinkedHashMap<>();
        counts.put("UPLOADING", 0L);
        counts.put("STALE", staleCountObj == null ? 0L : staleCountObj);
        counts.put("QUEUED", 0L);
        counts.put("PROCESSING", 0L);
        counts.put("FAILED", 0L);
        counts.put("COMPLETED", 0L);
        counts.put("CANCELLED", 0L);
        counts.put("EXPIRED", 0L);
        for (var row : summaryRows) {
            counts.put(String.valueOf(row.get("status")), ((Number) row.get("cnt")).longValue());
        }
        String sql = "SELECT CAST(u.id AS CHAR) id, CAST(u.user_id AS CHAR) userId, CAST(u.space_id AS CHAR) spaceId, "
                + "CAST(u.parent_id AS CHAR) parentId, u.name, u.size_bytes sizeBytes, u.chunk_count chunkCount, "
                + "u.status, u.upload_mode uploadMode, u.completion_error completionError, "
                + "u.trace_id traceId, u.client_type clientType, "
                + "u.created_at createdAt, u.last_activity_at lastActivityAt, u.expires_at expiresAt, "
                + "COALESCE(usr.display_name, '') ownerName, COALESCE(sp.name, '') spaceName, COALESCE(sp.kind, '') spaceKind, "
                + "(sp.kind='PRIVATE' OR u.completion_private_token IS NOT NULL "
                + "  OR EXISTS(SELECT 1 FROM file_node pn WHERE pn.id=u.parent_id AND pn.hidden=TRUE) "
                + "  OR (u.file_id IS NOT NULL AND EXISTS(SELECT 1 FROM file_node fn WHERE fn.id=u.file_id AND fn.hidden=TRUE))) isPrivate "
                + "FROM upload_session u "
                + "LEFT JOIN sys_user usr ON usr.id = u.user_id "
                + "LEFT JOIN space sp ON sp.id = u.space_id "
                + "ORDER BY u.created_at DESC, u.id DESC LIMIT 1000";
        var rawRows = db.queryForList(sql);
        java.time.Instant now = java.time.Instant.now();

        String statusFilter = status == null ? "" : status.trim().toUpperCase(Locale.ROOT);
        String kw = keyword == null ? "" : keyword.trim().toLowerCase(Locale.ROOT);

        List<Map<String, Object>> normalized;
        if (aggregate) {
            Map<String, List<Map<String, Object>>> groups = new LinkedHashMap<>();
            for (var row : rawRows) {
                boolean isPrivate = toBool(row.get("isPrivate"));
                String rawName = row.get("name") == null ? "" : String.valueOf(row.get("name"));
                String groupKey = row.get("userId") + "|" + row.get("spaceId") + "|" + row.get("parentId")
                        + "|" + rawName + "|" + row.get("sizeBytes") + "|" + (isPrivate ? "P" : "N");
                groups.computeIfAbsent(groupKey, k -> new ArrayList<>()).add(row);
            }
            normalized = new ArrayList<>(groups.size());
            for (var group : groups.values()) {
                var latest = group.get(0);
                boolean isPrivate = toBool(latest.get("isPrivate"));
                String aggregatedStatus = resolveAggregatedUploadStatus(group, now);
                int completedCnt = 0, activeCnt = 0, failedCnt = 0, staleCnt = 0;
                List<Map<String, Object>> childSessions = new ArrayList<>();
                for (var g : group) {
                    String st = String.valueOf(g.get("status"));
                    boolean childStale = UploadService.isStaleUploading(st, g.get("lastActivityAt"), g.get("createdAt"), now);
                    if ("COMPLETED".equals(st)) completedCnt++;
                    else if ("QUEUED".equals(st) || "PROCESSING".equals(st) || ("UPLOADING".equals(st) && !childStale)) activeCnt++;
                    else if (childStale) staleCnt++;
                    else if ("FAILED".equals(st)) failedCnt++;
                    Map<String, Object> child = new LinkedHashMap<>();
                    child.put("id", g.get("id"));
                    child.put("status", st);
                    child.put("isStale", childStale);
                    child.put("chunkCount", g.get("chunkCount"));
                    child.put("uploadMode", g.get("uploadMode"));
                    child.put("clientType", g.get("clientType"));
                    child.put("traceId", g.get("traceId"));
                    child.put("completionError", isPrivate ? (g.get("completionError") == null ? null : "私密任务处理异常") : g.get("completionError"));
                    child.put("createdAt", UploadService.toIsoUtc(g.get("createdAt")));
                    child.put("lastActivityAt", UploadService.toIsoUtc(g.get("lastActivityAt") != null ? g.get("lastActivityAt") : g.get("createdAt")));
                    child.put("expiresAt", UploadService.toIsoUtc(g.get("expiresAt")));
                    childSessions.add(child);
                }
                boolean itemStale = "UPLOADING".equals(aggregatedStatus) && activeCnt == 0 && staleCnt > 0;
                Map<String, Object> item = new LinkedHashMap<>();
                item.put("id", latest.get("id"));
                item.put("name", isPrivate ? "私密文件" : latest.get("name"));
                item.put("isPrivate", isPrivate);
                item.put("sizeBytes", latest.get("sizeBytes"));
                item.put("chunkCount", latest.get("chunkCount"));
                item.put("status", aggregatedStatus);
                item.put("isStale", itemStale);
                item.put("uploadMode", latest.get("uploadMode"));
                item.put("clientType", latest.get("clientType"));
                item.put("traceId", latest.get("traceId"));
                item.put("completionError", isPrivate ? (latest.get("completionError") == null ? null : "私密任务处理异常") : latest.get("completionError"));
                item.put("createdAt", UploadService.toIsoUtc(latest.get("createdAt")));
                item.put("lastActivityAt", UploadService.toIsoUtc(latest.get("lastActivityAt") != null ? latest.get("lastActivityAt") : latest.get("createdAt")));
                item.put("expiresAt", UploadService.toIsoUtc(latest.get("expiresAt")));
                item.put("ownerName", latest.get("ownerName"));
                item.put("spaceName", isPrivate ? "私密空间" : latest.get("spaceName"));
                item.put("sessionCount", group.size());
                item.put("completedCount", completedCnt);
                item.put("activeCount", activeCnt);
                item.put("staleCount", staleCnt);
                item.put("failedCount", failedCnt);
                item.put("sessions", childSessions);
                normalized.add(item);
            }
        } else {
            normalized = new ArrayList<>(rawRows.size());
            for (var row : rawRows) {
                boolean isPrivate = toBool(row.get("isPrivate"));
                boolean rowStale = UploadService.isStaleUploading(row.get("status"), row.get("lastActivityAt"), row.get("createdAt"), now);
                Map<String, Object> item = new LinkedHashMap<>();
                item.put("id", row.get("id"));
                item.put("name", isPrivate ? "私密文件" : row.get("name"));
                item.put("isPrivate", isPrivate);
                item.put("sizeBytes", row.get("sizeBytes"));
                item.put("chunkCount", row.get("chunkCount"));
                item.put("status", row.get("status"));
                item.put("isStale", rowStale);
                item.put("uploadMode", row.get("uploadMode"));
                item.put("clientType", row.get("clientType"));
                item.put("traceId", row.get("traceId"));
                item.put("completionError", isPrivate ? (row.get("completionError") == null ? null : "私密任务处理异常") : row.get("completionError"));
                item.put("createdAt", UploadService.toIsoUtc(row.get("createdAt")));
                item.put("lastActivityAt", UploadService.toIsoUtc(row.get("lastActivityAt") != null ? row.get("lastActivityAt") : row.get("createdAt")));
                item.put("expiresAt", UploadService.toIsoUtc(row.get("expiresAt")));
                item.put("ownerName", row.get("ownerName"));
                item.put("spaceName", isPrivate ? "私密空间" : row.get("spaceName"));
                item.put("sessionCount", 1);
                item.put("sessions", List.of());
                normalized.add(item);
            }
        }

        List<Map<String, Object>> filtered = new ArrayList<>();
        for (var item : normalized) {
            if (!statusFilter.isEmpty() && !"ALL".equals(statusFilter)) {
                if ("STALE".equals(statusFilter)) {
                    if (!Boolean.TRUE.equals(item.get("isStale"))) continue;
                } else if (!statusFilter.equals(String.valueOf(item.get("status")))) {
                    continue;
                }
            }
            if (!kw.isEmpty()) {
                String name = String.valueOf(item.getOrDefault("name", "")).toLowerCase(Locale.ROOT);
                String owner = String.valueOf(item.getOrDefault("ownerName", "")).toLowerCase(Locale.ROOT);
                String space = String.valueOf(item.getOrDefault("spaceName", "")).toLowerCase(Locale.ROOT);
                String trace = String.valueOf(item.getOrDefault("traceId", "")).toLowerCase(Locale.ROOT);
                if (!name.contains(kw) && !owner.contains(kw) && !space.contains(kw) && !trace.contains(kw)) continue;
            }
            filtered.add(item);
        }

        int from = Math.min(filtered.size(), (safePage - 1) * safeSize);
        int to = Math.min(filtered.size(), from + safeSize);

        Map<String, Object> out = new LinkedHashMap<>();
        out.put("summary", counts);
        out.put("total", filtered.size());
        out.put("page", safePage);
        out.put("pageSize", safeSize);
        out.put("items", filtered.subList(from, to));
        return R.ok(out);
    }

    private static String resolveAggregatedUploadStatus(List<Map<String, Object>> group, java.time.Instant now) {
        boolean hasActiveUploading = false;
        boolean hasProcessing = false;
        boolean hasQueued = false;
        boolean hasCompleted = false;
        for (var row : group) {
            String st = String.valueOf(row.get("status"));
            if ("PROCESSING".equals(st)) hasProcessing = true;
            else if ("QUEUED".equals(st)) hasQueued = true;
            else if ("UPLOADING".equals(st) && !UploadService.isStaleUploading(st, row.get("lastActivityAt"), row.get("createdAt"), now)) hasActiveUploading = true;
            else if ("COMPLETED".equals(st)) hasCompleted = true;
        }
        if (hasProcessing) return "PROCESSING";
        if (hasQueued) return "QUEUED";
        if (hasActiveUploading) return "UPLOADING";
        if (hasCompleted) return "COMPLETED";
        return String.valueOf(group.get(0).get("status"));
    }

    @PostMapping("/tasks/cleanup-expired")
    public R<Map<String, Object>> cleanupExpiredTasks(Authentication auth) {
        int cleaned = uploadService.cleanExpiredAndCount();
        audit(auth, "CLEANUP_EXPIRED_UPLOADS", "UPLOAD_TASK", "EXPIRED", "清理过期上传任务 " + cleaned + " 条");
        return R.ok(Map.of("cleaned", cleaned));
    }

    @PostMapping("/tasks/cleanup-stale")
    public R<Map<String, Object>> cleanupStaleTasks(Authentication auth, @RequestParam(defaultValue = "15") int staleMinutes) {
        int cleaned = uploadService.cleanStaleUploading(staleMinutes);
        audit(auth, "CLEANUP_STALE_UPLOADS", "UPLOAD_TASK", "STALE", "清理停滞上传任务（>" + staleMinutes + " 分钟）" + cleaned + " 条");
        return R.ok(Map.of("cleaned", cleaned));
    }

    @PostMapping("/tasks/{id}/cancel")
    public R<Void> forceCancelTask(Authentication auth, @PathVariable long id) {
        uploadService.adminForceCancel(id);
        audit(auth, "FORCE_CANCEL_UPLOAD", "UPLOAD_TASK", String.valueOf(id), "管理员强制终止上传任务 #" + id);
        return R.ok();
    }

    public record FilePolicyInput(
            @Min(1) @Max(200) int maxFileVersions,
            @Min(1) @Max(64) Integer uploadChunkSizeMb,
            @Min(1) @Max(102400) Long uploadMaxFileMb,
            @Min(1) @Max(100) Integer uploadMaxConcurrentSessions,
            @Min(1) @Max(6) Integer clientUploadConcurrency,
            @Min(1) @Max(6) Integer clientDownloadConcurrency,
            @Min(1) @Max(168) Integer uploadSessionTtlHours,
            @Min(0) @Max(102400) Long userDefaultQuotaGb,
            @Min(16) @Max(512) Integer maxDirectoryDepth,
            @Min(1) @Max(365) Integer trashRetentionDays,
            @Size(max = 500) String blockedExtensions) {}

    @GetMapping("/settings/files")
    public R<Map<String, Object>> filePolicy() {
        Map<String, Object> data = new LinkedHashMap<>();
        data.put("maxFileVersions", policyService.maxFileVersions());
        data.put("uploadChunkSizeMb", policyService.uploadChunkSizeMb());
        data.put("uploadMaxFileMb", policyService.uploadMaxFileMb());
        data.put("uploadMaxConcurrentSessions", policyService.uploadMaxConcurrentSessions());
        data.put("clientUploadConcurrency", policyService.clientUploadConcurrency());
        data.put("clientDownloadConcurrency", policyService.clientDownloadConcurrency());
        data.put("uploadSessionTtlHours", policyService.uploadSessionTtlHours());
        data.put("userDefaultQuotaGb", policyService.userDefaultQuotaGb());
        data.put("maxDirectoryDepth", policyService.maxDirectoryDepth());
        data.put("trashRetentionDays", policyService.trashRetentionDays());
        data.put("blockedExtensions", policyService.getString("blocked_extensions", ""));
        return R.ok(data);
    }

    @PutMapping("/settings/files")
    @Transactional
    public R<Map<String, Object>> updateFilePolicy(@Valid @RequestBody FilePolicyInput input) {
        policyService.put("max_file_versions", String.valueOf(input.maxFileVersions()));
        if (input.uploadChunkSizeMb() != null) policyService.put("upload_chunk_size_mb", String.valueOf(input.uploadChunkSizeMb()));
        if (input.uploadMaxFileMb() != null) policyService.put("upload_max_file_mb", String.valueOf(input.uploadMaxFileMb()));
        if (input.uploadMaxConcurrentSessions() != null) policyService.put("upload_max_concurrent_sessions", String.valueOf(input.uploadMaxConcurrentSessions()));
        if (input.clientUploadConcurrency() != null) policyService.put("client_upload_concurrency", String.valueOf(input.clientUploadConcurrency()));
        if (input.clientDownloadConcurrency() != null) policyService.put("client_download_concurrency", String.valueOf(input.clientDownloadConcurrency()));
        if (input.uploadSessionTtlHours() != null) policyService.put("upload_session_ttl_hours", String.valueOf(input.uploadSessionTtlHours()));
        if (input.userDefaultQuotaGb() != null) policyService.put("user_default_quota_gb", String.valueOf(input.userDefaultQuotaGb()));
        if (input.maxDirectoryDepth() != null) policyService.put("max_directory_depth", String.valueOf(input.maxDirectoryDepth()));
        if (input.trashRetentionDays() != null) policyService.put("trash_retention_days", String.valueOf(input.trashRetentionDays()));
        if (input.blockedExtensions() != null) policyService.put("blocked_extensions", input.blockedExtensions().strip());
        db.update("UPDATE user_version_policy SET max_versions=? WHERE max_versions > ?",
                input.maxFileVersions(), input.maxFileVersions());
        policyService.invalidateCache();
        audit(null, "UPDATE_FILE_POLICY", "SYSTEM_POLICY", "FILES", "更新文件、上传与并发传输策略");
        return filePolicy();
    }

    private String readPolicy(String key, String def) {
        var rows = db.queryForList("SELECT policy_value FROM sys_policy WHERE policy_key=?", key);
        return rows.isEmpty() || rows.get(0).get("policy_value") == null ? def : String.valueOf(rows.get(0).get("policy_value"));
    }

    private void upsertPolicy(String key, String value) {
        policyService.put(key, value);
    }

    public record SiteSettingsInput(
            @NotBlank @Size(max = 80) String siteName,
            @Size(max = 200) String siteDescription,
            @Size(max = 512) String siteLogoUrl,
            @Size(max = 1000) String siteAnnouncement) {}

    @GetMapping("/settings/site")
    public R<Map<String, Object>> siteSettings() {
        return R.ok(Map.of(
                "siteName", readPolicy("site_name", "挽月云盘"),
                "siteDescription", readPolicy("site_description", "个人云端工作台"),
                "siteLogoUrl", readPolicy("site_logo_url", ""),
                "siteAnnouncement", readPolicy("site_announcement", "")));
    }

    @PutMapping("/settings/site")
    @Transactional
    public R<Map<String, Object>> updateSiteSettings(@Valid @RequestBody SiteSettingsInput input) {
        upsertPolicy("site_name", input.siteName().strip());
        if (input.siteDescription() != null) {
            upsertPolicy("site_description", input.siteDescription().strip());
        }
        upsertPolicy("site_logo_url", input.siteLogoUrl() == null ? "" : input.siteLogoUrl().strip());
        upsertPolicy("site_announcement", input.siteAnnouncement() == null ? "" : input.siteAnnouncement().strip());
        audit(null, "UPDATE_SITE_SETTINGS", "SYSTEM_POLICY", "SITE", "更新站点品牌与公告配置");
        return siteSettings();
    }

    public record AuthAndSmtpInput(
            boolean allowRegister,
            boolean requireEmailVerify,
            boolean allowPasswordLogin,
            @Min(3) @Max(20) Integer maxLoginFailures,
            @Min(1) @Max(1440) Integer loginLockMinutes,
            @Size(max = 255) String smtpHost,
            @Min(1) @Max(65535) int smtpPort,
            @Size(max = 255) String smtpUsername,
            @Size(max = 255) String smtpFrom,
            @Size(max = 255) String smtpPassword) {}

    @GetMapping("/settings/auth")
    public R<Map<String, Object>> authSettings() {
        var oauth = db.queryForList(
                "SELECT provider_code providerCode, display_name displayName, enabled, client_id clientId, "
                        + "(client_secret_cipher IS NOT NULL AND client_secret_cipher <> '') hasSecret, "
                        + "authorize_url authorizeUrl, token_url tokenUrl FROM sys_oauth_provider ORDER BY provider_code");
        for (var row : oauth) {
            row.put("enabled", toBool(row.get("enabled")));
            row.put("hasSecret", toBool(row.get("hasSecret")));
        }
        Map<String, Object> data = new LinkedHashMap<>();
        data.put("allowRegister", Boolean.parseBoolean(readPolicy("auth_allow_register", "true")));
        data.put("requireEmailVerify", Boolean.parseBoolean(readPolicy("auth_require_email_verify", "true")));
        data.put("allowPasswordLogin", Boolean.parseBoolean(readPolicy("auth_allow_password_login", "true")));
        data.put("maxLoginFailures", policyService.maxLoginFailures());
        data.put("loginLockMinutes", policyService.loginLockMinutes());
        data.put("smtpHost", readPolicy("smtp_host", ""));
        data.put("smtpPort", Integer.parseInt(readPolicy("smtp_port", "587")));
        data.put("smtpUsername", readPolicy("smtp_username", ""));
        data.put("smtpFrom", readPolicy("smtp_from", ""));
        data.put("hasSmtpPassword", !readPolicy("smtp_password_cipher", "").isEmpty());
        data.put("oauthProviders", oauth);
        return R.ok(data);
    }

    @PutMapping("/settings/auth")
    @Transactional
    public R<Map<String, Object>> updateAuthSettings(@Valid @RequestBody AuthAndSmtpInput input) {
        upsertPolicy("auth_allow_register", String.valueOf(input.allowRegister()));
        upsertPolicy("auth_require_email_verify", String.valueOf(input.requireEmailVerify()));
        upsertPolicy("auth_allow_password_login", String.valueOf(input.allowPasswordLogin()));
        if (input.maxLoginFailures() != null) {
            upsertPolicy("auth_max_login_failures", String.valueOf(input.maxLoginFailures()));
        }
        if (input.loginLockMinutes() != null) {
            upsertPolicy("auth_lock_minutes", String.valueOf(input.loginLockMinutes()));
        }
        upsertPolicy("smtp_host", input.smtpHost() == null ? "" : input.smtpHost().strip());
        upsertPolicy("smtp_port", String.valueOf(input.smtpPort()));
        upsertPolicy("smtp_username", input.smtpUsername() == null ? "" : input.smtpUsername().strip());
        upsertPolicy("smtp_from", input.smtpFrom() == null ? "" : input.smtpFrom().strip());
        if (input.smtpPassword() != null && !input.smtpPassword().isBlank()) {
            upsertPolicy("smtp_password_cipher", cipher.encrypt(input.smtpPassword().strip()));
        }
        policyService.invalidateCache();
        audit(null, "UPDATE_AUTH_SETTINGS", "SYSTEM_POLICY", "AUTH", "更新认证与 SMTP 邮件配置");
        return authSettings();
    }

    public record TestSmtpInput(@NotBlank @Email @Size(max = 120) String to) {}

    @PostMapping("/settings/auth/test-smtp")
    public R<Map<String, Object>> testSmtp(Authentication auth, @Valid @RequestBody TestSmtpInput input) {
        if (mailService == null) {
            throw new BizException(HttpStatus.SERVICE_UNAVAILABLE, 503, "邮件服务未启用");
        }
        long start = System.currentTimeMillis();
        try {
            String from = readPolicy("smtp_from", "");
            if (from.isBlank()) from = readPolicy("smtp_username", "noreply@localhost");
            mailService.sendText(
                    from,
                    input.to().strip(),
                    "【挽月云盘】SMTP 邮件连通性测试",
                    "这是一封来自挽月云盘管理后台的 SMTP 测试邮件。收到此邮件说明您的发信配置已生效。");
            audit(auth, "TEST_SMTP", "SYSTEM_POLICY", "SMTP", "发送 SMTP 测试邮件至 " + input.to().strip());
            return R.ok(Map.of("ok", true, "elapsedMs", System.currentTimeMillis() - start));
        } catch (Exception e) {
            throw new BizException(HttpStatus.SERVICE_UNAVAILABLE, 16004, "SMTP 发信失败：" + e.getMessage());
        }
    }

    public record OAuthProviderInput(
            boolean enabled,
            @Size(max = 255) String clientId,
            @Size(max = 255) String clientSecret,
            @Size(max = 512) String authorizeUrl,
            @Size(max = 512) String tokenUrl) {}

    @PutMapping("/oauth-providers/{code}")
    @Transactional
    public R<Void> updateOAuthProvider(@PathVariable String code, @Valid @RequestBody OAuthProviderInput input) {
        int updated = db.update(
                "UPDATE sys_oauth_provider SET enabled=?, client_id=?, authorize_url=?, token_url=?, updated_at=UTC_TIMESTAMP(3) WHERE provider_code=?",
                input.enabled() ? 1 : 0,
                input.clientId() == null ? "" : input.clientId().strip(),
                input.authorizeUrl() == null ? "" : input.authorizeUrl().strip(),
                input.tokenUrl() == null ? "" : input.tokenUrl().strip(),
                code.strip().toLowerCase(Locale.ROOT));
        if (updated != 1) throw BizException.notFound("身份提供商不存在");
        if (input.clientSecret() != null && !input.clientSecret().isBlank()) {
            db.update("UPDATE sys_oauth_provider SET client_secret_cipher=? WHERE provider_code=?",
                    cipher.encrypt(input.clientSecret().strip()), code.strip().toLowerCase(Locale.ROOT));
        }
        return R.ok();
    }
}
