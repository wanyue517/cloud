package com.wanyue.cloud.modules.drive;

import com.baomidou.mybatisplus.core.toolkit.IdWorker;
import com.wanyue.cloud.common.exception.BizException;
import com.wanyue.cloud.modules.drive.storage.StorageRouterService;
import com.wanyue.cloud.modules.ops.SystemPolicyService;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.slf4j.MDC;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.http.HttpStatus;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.transaction.support.TransactionSynchronization;
import org.springframework.transaction.support.TransactionSynchronizationManager;
import java.nio.file.*;
import java.io.*;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.sql.Timestamp;
import java.time.Instant;
import java.time.LocalDateTime;
import java.time.OffsetDateTime;
import java.time.ZoneOffset;
import java.util.*;
import static com.wanyue.cloud.modules.drive.DriveModels.*;

@Service
public class UploadService {
    private static final Logger log = LoggerFactory.getLogger(UploadService.class);
    public static final int STALE_UPLOAD_MINUTES = 15;
    public static final int IDLE_EXPIRE_HOURS = 2;
    public static final int MOBILE_MIN_SESSION_TTL_HOURS = 72;
    private final JdbcTemplate db;
    private final DriveService drive;
    private final StorageRouterService storageRouter;
    private final SystemPolicyService policy;
    private final com.wanyue.cloud.modules.drive.storage.SecretCipher cipher;
    private final Path temp;
    private final DirectUploadService direct;

    public UploadService(
            JdbcTemplate db,
            DriveService drive,
            StorageRouterService storageRouter,
            SystemPolicyService policy,
            com.wanyue.cloud.modules.drive.storage.SecretCipher cipher,
            DirectUploadService direct,
            @Value("${cloud.storage.upload-temp:data/uploads}") String temp) throws IOException {
        this.db = db;
        this.drive = drive;
        this.storageRouter = storageRouter;
        this.policy = policy;
        this.cipher = cipher;
        this.direct = direct;
        this.temp = Path.of(temp).toAbsolutePath().normalize();
        Files.createDirectories(this.temp);
    }

    @Transactional(rollbackFor = Exception.class)
    public Upload create(long user, UploadInput input) throws IOException {
        return create(user, input, null);
    }

    @Transactional(rollbackFor = Exception.class)
    public Upload create(long user, UploadInput input, String requestId) throws IOException {
        return create(user, input, requestId, null);
    }

    @Transactional(rollbackFor = Exception.class)
    public Upload create(long user, UploadInput input, String requestId, String backupConflict) throws IOException {
        return create(user,input,requestId,backupConflict,1);
    }

    @Transactional(rollbackFor = Exception.class)
    public Upload create(long user, UploadInput input, String requestId, String backupConflict, int protocol) throws IOException {
        return create(user,input,requestId,backupConflict,protocol,null);
    }

    @Transactional(rollbackFor = Exception.class)
    public Upload create(long user, UploadInput input, String requestId, String backupConflict, String clientType) throws IOException {
        return create(user,input,requestId,backupConflict,1,clientType);
    }

    @Transactional(rollbackFor = Exception.class)
    public Upload create(long user, UploadInput input, String requestId, String backupConflict, int protocol, String clientType) throws IOException {
        validateBackupConflict(backupConflict);
        if (protocol != 1 && (protocol != 2 || backupConflict == null || requestId == null
                || input.expectedSha256() == null || !input.expectedSha256().matches("[0-9a-fA-F]{64}")))
            throw BizException.conflict("备份协议参数无效");
        if (protocol==2) drive.access(user, input.spaceId(), false, true);
        String traceId = normalizeTraceId(MDC.get("traceId"));
        String normalizedClient = normalizeClientType(clientType);
        DriveService.validName(input.name());
        drive.ancestors(input.spaceId(), input.parentId());
        drive.resolveNodeAccess(user, input.spaceId(), input.parentId(), true, false);
        drive.parent(input.spaceId(), input.parentId());
        drive.checkUploadPolicy(input.name(), input.size());
        // Serialize creation per owner; a lost response can safely replay the same request ID.
        if (requestId != null && !requestId.matches("[0-9a-fA-F-]{36}"))
            throw new BizException(HttpStatus.BAD_REQUEST, 400, "上传请求标识无效");
        db.queryForList("SELECT id FROM sys_user WHERE id=? FOR UPDATE", user);
        if (requestId != null) {
            var existing = db.queryForList("SELECT * FROM upload_session WHERE user_id=? AND request_id=? FOR UPDATE", user, requestId);
            if (!existing.isEmpty()) {
                var row = existing.get(0);
                if (number(row,"backup_protocol") != protocol || protocol == 2 &&
                        (!backupConflict.equals(row.get("backup_conflict")) || !input.expectedSha256().equalsIgnoreCase((String)row.get("completion_sha256"))))
                    throw BizException.conflict("备份请求内容已变化");
                if (number(row, "space_id") != input.spaceId() || number(row, "parent_id") != input.parentId()
                        || !input.name().equals(row.get("name")) || (number(row, "size_bytes") != input.size()
                        && !("LIVE".equals(backupConflict) && "LIVE".equals(row.get("backup_conflict")) && row.get("file_id") != null)))
                    throw BizException.conflict("上传请求标识与文件不匹配");
                if (DirectUploadService.enabled(row.get("backup_skipped"))) {
                    return new Upload(row.get("id").toString(), (int) number(row, "chunk_size"), (int) number(row, "chunk_count"), List.of(), List.of(), "SKIPPED", null, false,null,"PROXY",protocol==2 ? "SKIPPED" : null);
                }
                // A successful upload may have expired while the phone was offline or
                // before it durably recorded the response. Keep the replay idempotent.
                if (("COMPLETED".equals(row.get("status")) || "EXPIRED".equals(row.get("status"))) && row.get("file_id") != null) {
                    drive.resolveNodeAccess(user, input.spaceId(), ((Number) row.get("file_id")).longValue(), false, false);
                    long fileId = number(row,"file_id");
                    drive.getNode(input.spaceId(), fileId, false);
                    if (protocol == 2) {
                        drive.lockBackupDirectory(user,input.spaceId(),input.parentId());
                        if (db.queryForList("""
                                SELECT n.id FROM file_node n
                                JOIN file_version v ON v.id=n.current_version_id AND v.file_id=n.id
                                JOIN blob_object b ON b.id=v.blob_id
                                WHERE n.id=? AND n.space_id=? AND n.parent_id=? AND n.deleted_at IS NULL
                                  AND n.hidden=FALSE AND n.live_photo_owner_id IS NULL
                                  AND b.sha256=? AND b.size_bytes=? FOR UPDATE
                                """,fileId,input.spaceId(),input.parentId(),input.expectedSha256(),input.size()).isEmpty())
                            throw BizException.notFound("原备份已移出目录或内容发生变化，请重新核验");
                    }
                    int parts = (int) number(row, "chunk_count");
                    return new Upload(row.get("id").toString(), (int) number(row, "chunk_size"), parts,
                            java.util.stream.IntStream.range(0, parts).boxed().toList(), List.of(), "COMPLETED", row.get("file_id").toString(), false,null,"PROXY",protocol==2 ? "REUSED" : null);
                }
                if (Set.of("CANCELLED", "EXPIRED").contains(row.get("status"))) throw BizException.notFound("上传任务已取消或过期");
                return status(user, number(row, "id"), true);
            }
        }
        int maxConcurrent = policy.uploadMaxConcurrentSessions();
        // Locking read observes concurrent creates even under MySQL REPEATABLE READ.
        // Only count UPLOADING sessions that have been active within the last 15 minutes so
        // orphaned/interrupted mobile backup sessions do not lock out uploads for the full 24h TTL.
        long active = db.queryForList(
                "SELECT id FROM upload_session WHERE user_id=? AND ("
                        + "status IN ('QUEUED','PROCESSING') "
                        + "OR (status='UPLOADING' AND expires_at>UTC_TIMESTAMP(3) AND COALESCE(last_activity_at, created_at)>DATE_SUB(UTC_TIMESTAMP(3), INTERVAL 15 MINUTE))"
                        + ") FOR UPDATE",
                user).size();
        drive.resolveNodeAccess(user, input.spaceId(), input.parentId(), true, true);
        // A confirmed duplicate or explicit skip does not consume a transfer slot.
        DriveService.BackupChoice choice = backupConflict == null ? null :
                drive.backupChoice(user, input.spaceId(), input.parentId(), input.name(), input.size(), input.expectedSha256(), backupConflict, protocol==2);
        if (choice == null) {
            // Normal uploads fail fast on duplicate name before transferring any chunks.
            drive.assertNameAvailable(input.spaceId(), input.parentId(), input.name());
        }
        if (choice != null && (choice.skip() || choice.existingId() != null)) {
            long id = IdWorker.getId();
            int chunkSize = policy.uploadChunkSizeBytes();
            int count = (int) Math.max(1, (input.size() + chunkSize - 1) / chunkSize);
            long profileId = storageRouter.resolveProfileIdForUsage(StorageRouterService.USAGE_USER_FILES);
            db.update("INSERT INTO upload_session(id,user_id,space_id,storage_profile_id,parent_id,name,size_bytes,chunk_size,chunk_count,mime_type,status,file_id,expires_at,request_id,backup_conflict,backup_skipped,completion_sha256,last_activity_at,trace_id,client_type) "
                    + "VALUES (?,?,?,?,?,?,?,?,?,?,'COMPLETED',?,DATE_ADD(UTC_TIMESTAMP(3),INTERVAL ? HOUR),?,?,?,?,UTC_TIMESTAMP(3),?,?)",
                    id,user,input.spaceId(),profileId,input.parentId(),input.name(),input.size(),chunkSize,count,DriveService.safeMime(input.name()),
                    choice.existingId(),policy.uploadSessionTtlHours(),requestId,backupConflict,choice.skip(),input.expectedSha256(),traceId,normalizedClient);
            if (protocol==2) db.update("UPDATE upload_session SET backup_protocol=2,backup_outcome=? WHERE id=?",choice.skip()?"SKIPPED":"REUSED",id);
            return status(user, id, false);
        }
        drive.checkQuotaForSpace(input.spaceId(), input.size());
        if (active >= maxConcurrent) {
            throw new BizException(HttpStatus.TOO_MANY_REQUESTS, 429, "同时上传任务不能超过 " + maxConcurrent + " 个");
        }
        int chunkSize = policy.uploadChunkSizeBytes();
        int ttlHours = sessionTtlHoursForClient(normalizedClient);
        long profileId = storageRouter.resolveProfileIdForUsage(StorageRouterService.USAGE_USER_FILES);
        var uploadConfig = db.queryForMap("SELECT * FROM storage_profile WHERE id=?", profileId);
        String configuredMode = String.valueOf(uploadConfig.get("upload_mode"));
        boolean isDirect = "S3".equals(uploadConfig.get("provider")) && input.size() > 0 &&
                ("DIRECT".equals(configuredMode) || "AUTO".equals(configuredMode) && input.size() >= number(uploadConfig, "direct_threshold_bytes"));
        if (isDirect) {
            long configuredDirectChunk = Math.max(5L * 1024 * 1024, number(uploadConfig, "direct_chunk_size"));
            long minForPartLimit = input.size() > 0 ? (input.size() + 9999L) / 10000L : configuredDirectChunk;
            long aligned = ((Math.max(configuredDirectChunk, minForPartLimit) + (1024L * 1024 - 1)) / (1024L * 1024)) * (1024L * 1024);
            chunkSize = (int) Math.min(Integer.MAX_VALUE, aligned);
        }
        long id = IdWorker.getId();
        int count = (int) Math.max(1, (input.size() + chunkSize - 1) / chunkSize);

        // M039: 用户作用域 SHA-256 秒传去重（仅复用当前用户自身可读物理对象）
        if (input.expectedSha256() != null && !input.expectedSha256().isBlank() && (choice == null || choice.replaceId() == null)) {
            var existingBlob = drive.findUserReadableBlobBySha256(user, input.expectedSha256(), input.size());
            if (existingBlob.isPresent()) {
                Node instantNode = drive.instantCreateFromBlob(
                        user, input.spaceId(), input.parentId(), choice == null ? input.name() : choice.name(), existingBlob.get(), input.size());
                db.update(
                        "INSERT INTO upload_session(id,user_id,space_id,storage_profile_id,parent_id,name,size_bytes,chunk_size,chunk_count,mime_type,status,file_id,expires_at,last_activity_at,trace_id,client_type) "
                                + "VALUES (?,?,?,?,?,?,?,?,?,?,'COMPLETED',?,DATE_ADD(UTC_TIMESTAMP(3),INTERVAL ? HOUR),UTC_TIMESTAMP(3),?,?)",
                        id, user, input.spaceId(), profileId, input.parentId(), input.name(), input.size(), chunkSize, count,
                        DriveService.safeMime(input.name()), Long.parseLong(instantNode.id()), ttlHours, traceId, normalizedClient);
                if (requestId != null || backupConflict != null) db.update("UPDATE upload_session SET request_id=?,backup_conflict=?,completion_sha256=?,last_activity_at=UTC_TIMESTAMP(3) WHERE id=?", requestId, backupConflict, input.expectedSha256(), id);
                if (protocol==2) db.update("UPDATE upload_session SET backup_protocol=2,backup_outcome='CREATED' WHERE id=?",id);
                cancelSupersededUploading(user, input.spaceId(), input.parentId(), input.name(), input.size(), id);
                List<Integer> allParts = new ArrayList<>(count);
                for (int i = 0; i < count; i++) allParts.add(i);
                return new Upload(String.valueOf(id), chunkSize, count, allParts, List.of(), "COMPLETED", instantNode.id(), true,null,"PROXY",protocol==2 ? "CREATED" : null);
            }
        }

        db.update(
                "INSERT INTO upload_session(id,user_id,space_id,storage_profile_id,parent_id,name,size_bytes,chunk_size,chunk_count,mime_type,expires_at,last_activity_at,trace_id,client_type) "
                        + "VALUES (?,?,?,?,?,?,?,?,?,?,DATE_ADD(UTC_TIMESTAMP(3),INTERVAL ? HOUR),UTC_TIMESTAMP(3),?,?)",
                id, user, input.spaceId(), profileId, input.parentId(), input.name(), input.size(), chunkSize, count,
                DriveService.safeMime(input.name()), ttlHours, traceId, normalizedClient);
        if (protocol==2) db.update("UPDATE upload_session SET backup_protocol=2 WHERE id=?",id);
        db.update("UPDATE upload_session SET upload_mode=?,direct_concurrency=?,direct_url_ttl=?,direct_fallback=? WHERE id=?",
                isDirect ? "DIRECT" : "PROXY", number(uploadConfig, "direct_concurrency"), number(uploadConfig, "direct_url_ttl"), uploadConfig.get("direct_fallback"), id);
        if (requestId != null || backupConflict != null) db.update("UPDATE upload_session SET request_id=?,backup_conflict=?,completion_sha256=?,last_activity_at=UTC_TIMESTAMP(3) WHERE id=?", requestId, backupConflict, input.expectedSha256(), id);
        return status(user, id, false);
    }

    private static void validateBackupConflict(String value) {
        if (value != null && !Set.of("KEEP_BOTH", "SKIP", "REPLACE", "LIVE").contains(value))
            throw new BizException(HttpStatus.BAD_REQUEST, 400, "备份同名处理方式无效");
    }

    private Map<String, Object> session(long user, long id, boolean lock) {
        return session(user, id, lock, false);
    }

    private Map<String, Object> session(long user, long id, boolean lock, boolean requireWrite) {
        var rows = db.queryForList(
                "SELECT * FROM upload_session WHERE id=? AND user_id=? AND (expires_at>UTC_TIMESTAMP(3) OR status IN ('QUEUED','PROCESSING'))" + (lock ? " FOR UPDATE" : ""),
                id, user);
        if (rows.isEmpty()) throw BizException.notFound("上传任务不存在或已过期");
        var s = rows.get(0);
        drive.requireActiveUser(user);
        drive.resolveNodeAccess(user, number(s, "space_id"), number(s, "parent_id"), requireWrite, false);
        return s;
    }

    private static long number(Map<String, Object> s, String key) {
        return ((Number) s.get(key)).longValue();
    }

    public Upload status(long user, long id, boolean lock) throws IOException {
        var s = session(user, id, lock);
        int count = (int) number(s, "chunk_count");
        int chunkSize = (int) number(s, "chunk_size");
        List<Integer> received = new ArrayList<>();
        List<Integer> missing = new ArrayList<>();
        for (int i = 0; i < count; i++) {
            if (Set.of("COMPLETED", "QUEUED", "PROCESSING").contains(s.get("status")) || !"DIRECT".equals(s.get("upload_mode")) && Files.isRegularFile(part(id, i))) received.add(i);
            else missing.add(i);
        }
        return new Upload(String.valueOf(id), chunkSize, count, received, missing,
                DirectUploadService.enabled(s.get("backup_skipped")) ? "SKIPPED" : (String) s.get("status"), s.get("file_id") == null ? null : s.get("file_id").toString(), false,
                (String) s.get("completion_error"), (String) s.get("upload_mode"), (String)s.get("backup_outcome"));
    }

    private Path part(long id, int index) {
        return temp.resolve(id + "-" + index);
    }

    @Transactional(rollbackFor = Exception.class)
    public Upload requestCompletion(long user, long id, String expectedSha256) throws IOException {
        return requestCompletion(user, id, expectedSha256, null);
    }

    @Transactional(rollbackFor = Exception.class)
    public Upload requestCompletion(long user, long id, String expectedSha256, String backupConflict) throws IOException {
        validateBackupConflict(backupConflict);
        var s = session(user, id, true);
        if (number(s,"backup_protocol")==2 && (backupConflict != null && !backupConflict.equals(s.get("backup_conflict"))
                || expectedSha256 != null && !expectedSha256.equalsIgnoreCase((String)s.get("completion_sha256"))))
            throw BizException.conflict("备份会话内容不一致");
        String state = (String) s.get("status");
        if (Set.of("COMPLETED", "QUEUED", "PROCESSING").contains(state)) return status(user, id, false);
        if (!Set.of("UPLOADING", "FAILED").contains(state)) throw BizException.conflict("上传已取消");
        if (expectedSha256 != null && !expectedSha256.matches("[0-9a-fA-F]{64}")) {
            throw new BizException(HttpStatus.BAD_REQUEST, 400, "文件 SHA-256 格式无效");
        }
        int count = (int) number(s, "chunk_count");
        if (!"DIRECT".equals(s.get("upload_mode"))) {
            for (int i = 0; i < count; i++) if (!Files.isRegularFile(part(id, i))) throw BizException.conflict("仍有分片未上传");
        } else if (s.get("direct_upload_id") == null) throw BizException.conflict("直传任务尚未初始化");
        drive.resolveNodeAccess(user, number(s, "space_id"), number(s, "parent_id"), true, true);
        drive.parent(number(s, "space_id"), number(s, "parent_id"));
        drive.checkQuotaForSpace(number(s, "space_id"), number(s, "size_bytes"), id);
        String token = com.wanyue.cloud.modules.drive.personal.PrivateTokenFilter.currentToken();
        db.update("UPDATE upload_session SET status='QUEUED',completion_requested_at=UTC_TIMESTAMP(3),last_activity_at=UTC_TIMESTAMP(3),expires_at=GREATEST(expires_at, DATE_ADD(UTC_TIMESTAMP(3), INTERVAL ? HOUR)),completion_sha256=COALESCE(?,completion_sha256),backup_conflict=COALESCE(?,backup_conflict),completion_error=NULL,completion_private_token=? WHERE id=?",
                IDLE_EXPIRE_HOURS, expectedSha256, backupConflict, cipher.encrypt(token), id);
        return status(user, id, false);
    }

    @Transactional
    public Map<String, Object> beginCompletion(long user, long id) {
        var s = session(user, id, true);
        if (!Set.of("QUEUED", "PROCESSING").contains(s.get("status"))) return null;
        drive.resolveNodeAccess(user, number(s, "space_id"), number(s, "parent_id"), true, false);
        drive.parent(number(s, "space_id"), number(s, "parent_id"));
        db.update("UPDATE upload_session SET status='PROCESSING' WHERE id=?", id);
        return s;
    }

    public DriveService.PreparedUpload prepareCompletion(long id, Map<String, Object> s) throws IOException {
        if ("DIRECT".equals(s.get("upload_mode"))) return direct.prepare(s);
        int count = (int) number(s, "chunk_count");
        drive.checkUploadPolicy((String) s.get("name"), number(s, "size_bytes"));
        drive.checkQuotaForSpace(number(s, "space_id"), number(s, "size_bytes"), id);
        long profile = s.get("storage_profile_id") == null ? 1L : number(s, "storage_profile_id");
        try (InputStream input = combinedStream(id, count)) {
            return drive.prepareUpload(input, number(s, "size_bytes"), (String) s.get("completion_sha256"), profile);
        }
    }

    @Transactional(rollbackFor = Exception.class)
    public void finishCompletion(long user, long id, DriveService.PreparedUpload prepared) {
        var s = session(user, id, true);
        if (!"PROCESSING".equals(s.get("status"))) throw BizException.conflict("上传处理状态已变更");
        String name = (String) s.get("name");
        long space = number(s, "space_id"), parent = number(s, "parent_id");
        String conflict = (String) s.get("backup_conflict");
        DriveService.BackupChoice choice = conflict == null ? null :
                drive.backupChoice(user, space, parent, name, prepared.blob().size(), prepared.blob().sha256(), conflict, number(s,"backup_protocol")==2);
        Long fileId;
        boolean skipped = choice != null && choice.skip();
        if (choice != null && (skipped || choice.existingId() != null)) {
            fileId = choice.existingId();
            // A second client may have won while we uploaded. Discard only our newly staged object.
            TransactionSynchronizationManager.registerSynchronization(new TransactionSynchronization() {
                @Override public void afterCommit() {
                    try { drive.discardPreparedUpload(prepared); }
                    catch (IOException | RuntimeException e) { org.slf4j.LoggerFactory.getLogger(UploadService.class).warn("Unused backup object cleanup failed: {}", id, e); }
                }
            });
        } else {
            Node node = drive.commitPreparedUpload(user, space, parent, choice == null ? name : choice.name(),
                    (String) s.get("mime_type"), choice == null ? null : choice.replaceId(), choice == null ? null : choice.revision(), prepared, id);
            fileId = Long.parseLong(node.id());
        }
        String outcome = number(s,"backup_protocol")!=2 ? null : skipped ? "SKIPPED" :
                choice.existingId()!=null ? "REUSED" : choice.replaceId()!=null ? "REPLACED" : "CREATED";
        db.update("UPDATE upload_session SET status='COMPLETED',file_id=?,backup_skipped=?,backup_outcome=?,completion_private_token=NULL,last_activity_at=UTC_TIMESTAMP(3),expires_at=DATE_ADD(UTC_TIMESTAMP(3), INTERVAL ? HOUR) WHERE id=?",
                fileId, skipped, outcome, policy.uploadSessionTtlHours(), id);
        cancelSupersededUploading(user, space, parent, name, number(s, "size_bytes"), id);
    }

    public boolean cleanupCompletion(long id, int count) { return cleanup(id, count); }

    private InputStream combinedStream(long id, int count) {
        return new InputStream() {
            private int index;
            private InputStream current;
            @Override public int read() throws IOException {
                byte[] one = new byte[1];
                return read(one, 0, 1) == -1 ? -1 : one[0] & 255;
            }
            @Override public int read(byte[] buffer, int offset, int length) throws IOException {
                if (Thread.currentThread().isInterrupted()) throw new java.io.InterruptedIOException("上传处理已中断");
                if (length == 0) return 0;
                while (index < count) {
                    if (current == null) current = Files.newInputStream(part(id, index));
                    int read = current.read(buffer, offset, length);
                    if (read != -1) return read;
                    current.close(); current = null; index++;
                }
                return -1;
            }
            @Override public void close() throws IOException { if (current != null) current.close(); }
        };
    }

    public void chunk(long user, long id, int index, InputStream stream, long size) throws IOException {
        chunk(user, id, index, stream, size, null);
    }

    /** Chunk streaming & SHA-256 verification deliberately run outside DB transactions/locks so parallel chunks don't block each other or pin HikariCP connections. */
    public void chunk(long user, long id, int index, InputStream stream, long size, String expectedSha256) throws IOException {
        var s = session(user, id, false, true);
        drive.parent(number(s, "space_id"), number(s, "parent_id"));
        int count = (int) number(s, "chunk_count");
        if ("DIRECT".equals(s.get("upload_mode"))) throw BizException.conflict("直传任务请上传到对象存储");
        long sessionChunkSize = number(s, "chunk_size");
        if (!Set.of("UPLOADING", "FAILED").contains(s.get("status"))) throw BizException.conflict("上传已结束");
        if (index < 0 || index >= count) throw new BizException(HttpStatus.BAD_REQUEST, 400, "分片编号无效");
        long expected = index == count - 1 ? number(s, "size_bytes") - (long) index * sessionChunkSize : sessionChunkSize;
        if (size != expected) throw new BizException(HttpStatus.BAD_REQUEST, 400, "分片大小不正确");
        // 开始接收大分片前先刷新一次活跃时间，防止慢速网络下被僵尸清理任务误杀
        db.update("UPDATE upload_session SET last_activity_at=UTC_TIMESTAMP(3) WHERE id=? AND user_id=? AND status IN ('UPLOADING','FAILED')", id, user);
        Path staging = Files.createTempFile(temp, "chunk-", ".tmp");
        try {
            MessageDigest digest = MessageDigest.getInstance("SHA-256");
            try (var out = Files.newOutputStream(staging)) {
                byte[] buffer = new byte[65536];
                long bytes = 0;
                int n;
                while ((n = stream.read(buffer)) != -1) {
                    bytes += n;
                    if (bytes > expected) throw new IOException("分片超长");
                    out.write(buffer, 0, n);
                    digest.update(buffer, 0, n);
                }
                if (bytes != expected) throw new IOException("分片不完整");
            }
            if (expectedSha256 != null && !expectedSha256.isBlank()) {
                String actual = HexFormat.of().formatHex(digest.digest());
                if (!actual.equalsIgnoreCase(expectedSha256.strip())) {
                    throw new BizException(HttpStatus.BAD_REQUEST, 400, "分片内容校验失败");
                }
            }
            Path target = part(id, index);
            Files.move(staging, target, StandardCopyOption.REPLACE_EXISTING);
            int extendHours = sessionTtlHoursForClient(String.valueOf(s.get("client_type")));
            int updated = db.update(
                    "UPDATE upload_session SET last_activity_at=UTC_TIMESTAMP(3), "
                            + "expires_at=GREATEST(expires_at, DATE_ADD(UTC_TIMESTAMP(3), INTERVAL ? HOUR)), "
                            + "status=CASE WHEN status='FAILED' THEN 'UPLOADING' ELSE status END, "
                            + "completion_error=CASE WHEN status='FAILED' THEN NULL ELSE completion_error END "
                            + "WHERE id=? AND user_id=? AND status IN ('UPLOADING','FAILED')",
                    extendHours, id, user);
            if (updated == 0) {
                Files.deleteIfExists(target);
                throw BizException.conflict("上传已结束");
            }
        } catch (NoSuchAlgorithmException e) {
            throw new IllegalStateException(e);
        } finally {
            Files.deleteIfExists(staging);
        }
    }

    @Transactional(rollbackFor = Exception.class)
    public String complete(long user, long id) throws IOException {
        return complete(user, id, null);
    }

    @Transactional(rollbackFor = Exception.class)
    public String complete(long user, long id, String expectedSha256) throws IOException {
        var s = session(user, id, true, true);
        if ("DIRECT".equals(s.get("upload_mode"))) throw BizException.conflict("直传任务请使用异步完成接口");
        if (s.get("status").equals("COMPLETED")) return s.get("file_id").toString();
        if (!s.get("status").equals("UPLOADING")) throw BizException.conflict("上传已取消");
        int count = (int) number(s, "chunk_count");
        for (int i = 0; i < count; i++) if (!Files.isRegularFile(part(id, i))) throw BizException.conflict("仍有分片未上传");
        long lockedProfileId = s.get("storage_profile_id") == null ? 1L : number(s, "storage_profile_id");
        long spaceId = number(s, "space_id");
        long parentId = number(s, "parent_id");
        String name = (String) s.get("name");
        long sizeBytes = number(s, "size_bytes");
        drive.parent(spaceId, parentId);
        drive.checkUploadPolicy(name, sizeBytes);
        drive.checkQuotaForSpace(spaceId, sizeBytes, id);
        DriveService.PreparedUpload prepared;
        try (var combined = combinedStream(id, count)) {
            prepared = drive.prepareUpload(combined, sizeBytes, expectedSha256, lockedProfileId);
        }
        Node node = drive.commitPreparedUpload(user, spaceId, parentId, name,
                (String) s.get("mime_type"), null, null, prepared, id);
        db.update("UPDATE upload_session SET status='COMPLETED',file_id=?,last_activity_at=UTC_TIMESTAMP(3) WHERE id=?", Long.parseLong(node.id()), id);
        cancelSupersededUploading(user, number(s, "space_id"), number(s, "parent_id"), (String) s.get("name"), number(s, "size_bytes"), id);
        TransactionSynchronizationManager.registerSynchronization(new TransactionSynchronization() {
            @Override public void afterCommit() { cleanup(id, count); }
        });
        return node.id();
    }

    @Transactional
    public void cancel(long user, long id) {
        var rows = db.queryForList("SELECT * FROM upload_session WHERE id=? AND user_id=? FOR UPDATE", id, user);
        if (rows.isEmpty()) throw BizException.notFound("上传任务不存在");
        var s = rows.get(0);
        drive.resolveNodeAccess(user, number(s, "space_id"), number(s, "parent_id"), false, false);
        String st = String.valueOf(s.get("status"));
        if ("COMPLETED".equals(st)) throw BizException.conflict("上传已完成");
        if ("CANCELLED".equals(st) || "EXPIRED".equals(st)) return;
        // 无论 DIRECT 还是 PROXY，PROCESSING 阶段均由后台 Worker 正在合并/读取分片，禁止并发删分片
        if ("PROCESSING".equals(st)) throw BizException.conflict("文件正在完成处理，请稍后重试取消");
        if ("DIRECT".equals(s.get("upload_mode"))) {
            try { direct.abort(s); }
            catch (IOException e) { log.warn("Direct upload abort warning on user cancel: uploadId={}", id, e); }
        }
        db.update("UPDATE upload_session SET status='CANCELLED',completion_error='用户手动取消',completion_private_token=NULL,last_activity_at=UTC_TIMESTAMP(3) WHERE id=?", id);
        cleanup(id, (int) number(s, "chunk_count"));
    }

    @Transactional
    public void adminForceCancel(long id) {
        var rows = db.queryForList("SELECT * FROM upload_session WHERE id=? FOR UPDATE", id);
        if (rows.isEmpty()) throw BizException.notFound("上传任务不存在");
        var s = rows.get(0);
        String st = String.valueOf(s.get("status"));
        if ("COMPLETED".equals(st)) throw BizException.conflict("任务已完成，无需终止");
        if ("CANCELLED".equals(st) || "EXPIRED".equals(st)) return;
        if ("PROCESSING".equals(st)) {
            throw BizException.conflict("任务正在合并校验中，请稍后重试");
        }
        if ("DIRECT".equals(s.get("upload_mode"))) {
            try { direct.abort(s); }
            catch (IOException e) { log.warn("Direct upload abort warning on admin cancel: uploadId={}", id, e); }
        }
        db.update("UPDATE upload_session SET status='CANCELLED',completion_error='管理员强制终止',completion_private_token=NULL,last_activity_at=UTC_TIMESTAMP(3) WHERE id=?", id);
        cleanup(id, (int) number(s, "chunk_count"));
    }

    private void cancelSupersededUploading(long user, long spaceId, long parentId, String name, long sizeBytes, long excludeId) {
        var staleRows = db.queryForList(
                "SELECT id, chunk_count, upload_mode, storage_profile_id, direct_key, direct_upload_id "
                        + "FROM upload_session "
                        + "WHERE user_id=? AND space_id=? AND parent_id=? AND name=? AND size_bytes=? "
                        + "AND status='UPLOADING' AND backup_conflict IS NULL AND id<>? "
                        + "AND COALESCE(last_activity_at, created_at) < DATE_SUB(UTC_TIMESTAMP(3), INTERVAL ? MINUTE)",
                user, spaceId, parentId, name, sizeBytes, excludeId, STALE_UPLOAD_MINUTES);
        for (var old : staleRows) {
            long oldId = number(old, "id");
            if ("DIRECT".equals(old.get("upload_mode"))) {
                try { direct.abort(old); }
                catch (IOException e) { log.warn("Failed to abort superseded direct upload: uploadId={}", oldId, e); }
            }
            cleanup(oldId, (int) number(old, "chunk_count"));
            db.update("UPDATE upload_session SET status='CANCELLED',completion_error='已被新上传覆盖',completion_private_token=NULL WHERE id=? AND status='UPLOADING'", oldId);
        }
    }

    public static String toIsoUtc(Object raw) {
        Instant inst = toInstantUtc(raw);
        if (inst != null) return inst.toString();
        return raw == null ? null : String.valueOf(raw);
    }

    public static Instant toInstantUtc(Object raw) {
        if (raw == null) return null;
        if (raw instanceof Instant i) return i;
        if (raw instanceof LocalDateTime ldt) return ldt.toInstant(ZoneOffset.UTC);
        if (raw instanceof Timestamp ts) return ts.toLocalDateTime().toInstant(ZoneOffset.UTC);
        if (raw instanceof OffsetDateTime odt) return odt.toInstant();
        try { return Instant.parse(String.valueOf(raw)); } catch (Exception ignored) { return null; }
    }

    public static boolean isStaleUploading(Object status, Object lastActivityAt, Object createdAt, Instant now) {
        if (!"UPLOADING".equals(String.valueOf(status))) return false;
        Instant ref = toInstantUtc(lastActivityAt != null ? lastActivityAt : createdAt);
        return ref != null && ref.isBefore(now.minusSeconds(STALE_UPLOAD_MINUTES * 60L));
    }

    private static String normalizeTraceId(String raw) {
        if (raw == null || raw.isBlank()) return null;
        String s = raw.trim();
        return s.length() > 64 ? s.substring(0, 64) : s;
    }

    private static String normalizeClientType(String raw) {
        if (raw == null || raw.isBlank()) return "WEB";
        String upper = raw.trim().toUpperCase(Locale.ROOT);
        if (upper.length() > 16) upper = upper.substring(0, 16);
        return upper;
    }

    public Upload fallback(long user, long id) throws IOException {
        direct.fallback(user, id, policy.uploadChunkSizeBytes());
        return status(user, id, false);
    }

    private boolean cleanup(long id, int count) {
        boolean success = true;
        for (int i = 0; i < count; i++) try { Files.deleteIfExists(part(id, i)); } catch (IOException e) { success = false; }
        return success;
    }

    public List<Map<String, Object>> listByUser(long user) {
        var rows = db.queryForList(
                "SELECT CAST(id AS CHAR) id, CAST(space_id AS CHAR) spaceId, name, size_bytes sizeBytes, "
                        + "chunk_size chunkSize, chunk_count chunkCount, status, upload_mode uploadMode, "
                        + "completion_error completionError, trace_id traceId, client_type clientType, "
                        + "CAST(file_id AS CHAR) fileId, created_at createdAt, last_activity_at lastActivityAt, expires_at expiresAt "
                        + "FROM upload_session WHERE user_id=? ORDER BY created_at DESC, id DESC LIMIT 100",
                user);
        return mapUserUploadRows(rows);
    }

    public Map<String, Object> listByUserPaged(long user, String status, int page, int pageSize) {
        int safePage = Math.max(1, page);
        int safeSize = Math.max(1, Math.min(100, pageSize));
        String filter = status == null ? "ALL" : status.trim().toUpperCase(Locale.ROOT);

        var summaryRow = db.queryForMap(
                "SELECT COUNT(*) totalAll, "
                        + "SUM(CASE WHEN status IN ('QUEUED','PROCESSING') OR (status='UPLOADING' AND COALESCE(last_activity_at, created_at)>=DATE_SUB(UTC_TIMESTAMP(3), INTERVAL ? MINUTE)) THEN 1 ELSE 0 END) activeCnt, "
                        + "SUM(CASE WHEN status='UPLOADING' AND COALESCE(last_activity_at, created_at)<DATE_SUB(UTC_TIMESTAMP(3), INTERVAL ? MINUTE) THEN 1 ELSE 0 END) staleCnt, "
                        + "SUM(CASE WHEN status='COMPLETED' THEN 1 ELSE 0 END) completedCnt, "
                        + "SUM(CASE WHEN status IN ('FAILED','CANCELLED','EXPIRED') THEN 1 ELSE 0 END) failedCnt "
                        + "FROM upload_session WHERE user_id=?",
                STALE_UPLOAD_MINUTES, STALE_UPLOAD_MINUTES, user);

        Map<String, Long> summary = new LinkedHashMap<>();
        summary.put("ALL", toLong(summaryRow.get("totalAll")));
        summary.put("ACTIVE", toLong(summaryRow.get("activeCnt")));
        summary.put("STALE", toLong(summaryRow.get("staleCnt")));
        summary.put("COMPLETED", toLong(summaryRow.get("completedCnt")));
        summary.put("FAILED", toLong(summaryRow.get("failedCnt")));

        StringBuilder where = new StringBuilder("WHERE user_id=?");
        List<Object> params = new ArrayList<>();
        params.add(user);
        switch (filter) {
            case "ACTIVE" -> {
                where.append(" AND (status IN ('QUEUED','PROCESSING') OR (status='UPLOADING' AND COALESCE(last_activity_at, created_at)>=DATE_SUB(UTC_TIMESTAMP(3), INTERVAL ? MINUTE)))");
                params.add(STALE_UPLOAD_MINUTES);
            }
            case "STALE" -> {
                where.append(" AND status='UPLOADING' AND COALESCE(last_activity_at, created_at)<DATE_SUB(UTC_TIMESTAMP(3), INTERVAL ? MINUTE)");
                params.add(STALE_UPLOAD_MINUTES);
            }
            case "UPLOADING" -> where.append(" AND status='UPLOADING'");
            case "COMPLETED" -> where.append(" AND status='COMPLETED'");
            case "FAILED" -> where.append(" AND status IN ('FAILED','CANCELLED','EXPIRED')");
            default -> { /* ALL */ }
        }

        Long totalObj = db.queryForObject("SELECT COUNT(*) FROM upload_session " + where, Long.class, params.toArray());
        long total = totalObj == null ? 0L : totalObj;

        List<Object> queryParams = new ArrayList<>(params);
        queryParams.add(safeSize);
        queryParams.add((safePage - 1) * safeSize);
        var rows = db.queryForList(
                "SELECT CAST(id AS CHAR) id, CAST(space_id AS CHAR) spaceId, name, size_bytes sizeBytes, "
                        + "chunk_size chunkSize, chunk_count chunkCount, status, upload_mode uploadMode, "
                        + "completion_error completionError, trace_id traceId, client_type clientType, "
                        + "CAST(file_id AS CHAR) fileId, created_at createdAt, last_activity_at lastActivityAt, expires_at expiresAt "
                        + "FROM upload_session " + where + " ORDER BY created_at DESC, id DESC LIMIT ? OFFSET ?",
                queryParams.toArray());

        Map<String, Object> out = new LinkedHashMap<>();
        out.put("summary", summary);
        out.put("total", total);
        out.put("page", safePage);
        out.put("pageSize", safeSize);
        out.put("items", mapUserUploadRows(rows));
        return out;
    }

    private List<Map<String, Object>> mapUserUploadRows(List<Map<String, Object>> rows) {
        Instant now = Instant.now();
        List<Map<String, Object>> result = new ArrayList<>(rows.size());
        for (var row : rows) {
            Map<String, Object> item = new LinkedHashMap<>(row);
            long sid = Long.parseLong(String.valueOf(row.get("id")));
            int count = ((Number) row.get("chunkCount")).intValue();
            int receivedCount = 0;
            if ("COMPLETED".equals(row.get("status"))) {
                receivedCount = count;
            } else if (!"DIRECT".equals(row.get("uploadMode"))) {
                for (int i = 0; i < count; i++) {
                    if (Files.isRegularFile(part(sid, i))) receivedCount++;
                }
            }
            item.put("receivedCount", receivedCount);
            item.put("isStale", isStaleUploading(row.get("status"), row.get("lastActivityAt"), row.get("createdAt"), now));
            item.put("createdAt", toIsoUtc(row.get("createdAt")));
            item.put("lastActivityAt", toIsoUtc(row.get("lastActivityAt") != null ? row.get("lastActivityAt") : row.get("createdAt")));
            item.put("expiresAt", toIsoUtc(row.get("expiresAt")));
            result.add(item);
        }
        return result;
    }

    private static long toLong(Object value) {
        return value instanceof Number n ? n.longValue() : 0L;
    }

    @org.springframework.scheduling.annotation.Scheduled(fixedDelay = 600000, initialDelay = 60000)
    @Transactional
    public void cleanExpired() {
        cleanExpiredAndCount();
    }

    private int sessionTtlHoursForClient(String clientType) {
        int configured = policy.uploadSessionTtlHours();
        if ("IOS".equalsIgnoreCase(clientType) || "ANDROID".equalsIgnoreCase(clientType)) {
            return Math.max(configured, MOBILE_MIN_SESSION_TTL_HOURS);
        }
        return configured;
    }

    /**
     * Only expires active UPLOADING sessions that have exceeded their expires_at deadline.
     * App sessions (IOS/ANDROID) hold persistent file references and are never killed early by inactivity.
     * Terminal states (COMPLETED / CANCELLED / FAILED / EXPIRED) are NEVER overwritten.
     */
    @Transactional
    public int cleanExpiredAndCount() {
        var expired = db.queryForList(
                "SELECT * FROM upload_session "
                        + "WHERE status='UPLOADING' "
                        + "AND expires_at < UTC_TIMESTAMP(3) "
                        + "LIMIT 100 FOR UPDATE SKIP LOCKED");
        return expireSessions(expired, "上传会话已超过有效期自动过期");
    }

    @Transactional
    public int cleanStaleUploading(int staleMinutes) {
        int safeMinutes = Math.max(STALE_UPLOAD_MINUTES, staleMinutes);
        var stale = db.queryForList(
                "SELECT * FROM upload_session "
                        + "WHERE status='UPLOADING' "
                        + "AND COALESCE(last_activity_at, created_at) < DATE_SUB(UTC_TIMESTAMP(3), INTERVAL ? MINUTE) "
                        + "LIMIT 200 FOR UPDATE SKIP LOCKED",
                safeMinutes);
        return expireSessions(stale, "超过 " + safeMinutes + " 分钟无传输活动，已清理僵尸会话");
    }

    private int expireSessions(List<Map<String, Object>> sessions, String defaultReason) {
        int cleaned = 0;
        for (var session : sessions) {
            long id = number(session, "id");
            if ("DIRECT".equals(session.get("upload_mode"))) {
                try { direct.abort(session); }
                catch (IOException e) {
                    log.warn("Direct upload abort warning during expiry cleanup (proceeding to mark EXPIRED): uploadId={}", id, e);
                }
            }
            cleanup(id, (int) number(session, "chunk_count"));
            db.update(
                    "UPDATE upload_session SET status='EXPIRED', completion_error=COALESCE(completion_error, ?), completion_private_token=NULL WHERE id=? AND status='UPLOADING'",
                    defaultReason, id);
            cleaned++;
        }
        return cleaned;
    }
}
