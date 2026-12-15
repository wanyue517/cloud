package com.wanyue.cloud.modules.drive;

import com.baomidou.mybatisplus.core.toolkit.IdWorker;
import com.wanyue.cloud.common.exception.BizException;
import com.wanyue.cloud.modules.drive.storage.StorageRouterService;
import com.wanyue.cloud.modules.ops.SystemPolicyService;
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
import java.util.*;
import static com.wanyue.cloud.modules.drive.DriveModels.*;

@Service
public class UploadService {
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
        validateBackupConflict(backupConflict);
        if (protocol != 1 && (protocol != 2 || backupConflict == null || requestId == null
                || input.expectedSha256() == null || !input.expectedSha256().matches("[0-9a-fA-F]{64}")))
            throw BizException.conflict("备份协议参数无效");
        drive.access(user, input.spaceId(), false, true);
        DriveService.validName(input.name());
        drive.ancestors(input.spaceId(), input.parentId());
        drive.resolveNodeAccess(user, input.spaceId(), input.parentId(), true, false);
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
        long active = db.queryForList(
                "SELECT id FROM upload_session WHERE user_id=? AND status IN ('UPLOADING','QUEUED','PROCESSING') AND (expires_at>UTC_TIMESTAMP(3) OR status IN ('QUEUED','PROCESSING')) FOR UPDATE",
                user).size();
        drive.resolveNodeAccess(user, input.spaceId(), input.parentId(), true, true);
        // A confirmed duplicate or explicit skip does not consume a transfer slot.
        DriveService.BackupChoice choice = backupConflict == null ? null :
                drive.backupChoice(user, input.spaceId(), input.parentId(), input.name(), input.size(), input.expectedSha256(), backupConflict, protocol==2);
        if (choice != null && (choice.skip() || choice.existingId() != null)) {
            long id = IdWorker.getId();
            int chunkSize = policy.uploadChunkSizeBytes();
            int count = (int) Math.max(1, (input.size() + chunkSize - 1) / chunkSize);
            long profileId = storageRouter.resolveProfileIdForUsage(StorageRouterService.USAGE_USER_FILES);
            db.update("INSERT INTO upload_session(id,user_id,space_id,storage_profile_id,parent_id,name,size_bytes,chunk_size,chunk_count,mime_type,status,file_id,expires_at,request_id,backup_conflict,backup_skipped,completion_sha256,last_activity_at) "
                    + "VALUES (?,?,?,?,?,?,?,?,?,?,'COMPLETED',?,DATE_ADD(UTC_TIMESTAMP(3),INTERVAL ? HOUR),?,?,?, ?,UTC_TIMESTAMP(3))",
                    id,user,input.spaceId(),profileId,input.parentId(),input.name(),input.size(),chunkSize,count,DriveService.safeMime(input.name()),
                    choice.existingId(),policy.uploadSessionTtlHours(),requestId,backupConflict,choice.skip(),input.expectedSha256());
            if (protocol==2) db.update("UPDATE upload_session SET backup_protocol=2,backup_outcome=? WHERE id=?",choice.skip()?"SKIPPED":"REUSED",id);
            return status(user, id, false);
        }
        drive.checkQuota(user, input.size());
        if (active >= maxConcurrent) {
            throw new BizException(HttpStatus.TOO_MANY_REQUESTS, 429, "同时上传任务不能超过 " + maxConcurrent + " 个");
        }
        int chunkSize = policy.uploadChunkSizeBytes();
        int ttlHours = policy.uploadSessionTtlHours();
        long profileId = storageRouter.resolveProfileIdForUsage(StorageRouterService.USAGE_USER_FILES);
        var uploadConfig = db.queryForMap("SELECT * FROM storage_profile WHERE id=?", profileId);
        String configuredMode = String.valueOf(uploadConfig.get("upload_mode"));
        boolean isDirect = "S3".equals(uploadConfig.get("provider")) && input.size() > 0 &&
                ("DIRECT".equals(configuredMode) || "AUTO".equals(configuredMode) && input.size() >= number(uploadConfig, "direct_threshold_bytes"));
        if (isDirect) chunkSize = (int) number(uploadConfig, "direct_chunk_size");
        long id = IdWorker.getId();
        int count = (int) Math.max(1, (input.size() + chunkSize - 1) / chunkSize);

        // M039: 用户作用域 SHA-256 秒传去重（仅复用当前用户自身可读物理对象）
        if (input.expectedSha256() != null && !input.expectedSha256().isBlank() && (choice == null || choice.replaceId() == null)) {
            var existingBlob = drive.findUserReadableBlobBySha256(user, input.expectedSha256(), input.size());
            if (existingBlob.isPresent()) {
                Node instantNode = drive.instantCreateFromBlob(
                        user, input.spaceId(), input.parentId(), choice == null ? input.name() : choice.name(), existingBlob.get(), input.size());
                db.update(
                        "INSERT INTO upload_session(id,user_id,space_id,storage_profile_id,parent_id,name,size_bytes,chunk_size,chunk_count,mime_type,status,file_id,expires_at) "
                                + "VALUES (?,?,?,?,?,?,?,?,?,?,'COMPLETED',?,DATE_ADD(UTC_TIMESTAMP(3),INTERVAL ? HOUR))",
                        id, user, input.spaceId(), profileId, input.parentId(), input.name(), input.size(), chunkSize, count,
                        DriveService.safeMime(input.name()), Long.parseLong(instantNode.id()), ttlHours);
                if (requestId != null || backupConflict != null) db.update("UPDATE upload_session SET request_id=?,backup_conflict=?,completion_sha256=?,last_activity_at=UTC_TIMESTAMP(3) WHERE id=?", requestId, backupConflict, input.expectedSha256(), id);
                if (protocol==2) db.update("UPDATE upload_session SET backup_protocol=2,backup_outcome='CREATED' WHERE id=?",id);
                List<Integer> allParts = new ArrayList<>(count);
                for (int i = 0; i < count; i++) allParts.add(i);
                return new Upload(String.valueOf(id), chunkSize, count, allParts, List.of(), "COMPLETED", instantNode.id(), true,null,"PROXY",protocol==2 ? "CREATED" : null);
            }
        }

        db.update(
                "INSERT INTO upload_session(id,user_id,space_id,storage_profile_id,parent_id,name,size_bytes,chunk_size,chunk_count,mime_type,expires_at) "
                        + "VALUES (?,?,?,?,?,?,?,?,?,?,DATE_ADD(UTC_TIMESTAMP(3),INTERVAL ? HOUR))",
                id, user, input.spaceId(), profileId, input.parentId(), input.name(), input.size(), chunkSize, count,
                DriveService.safeMime(input.name()), ttlHours);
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
        var rows = db.queryForList(
                "SELECT * FROM upload_session WHERE id=? AND user_id=? AND (expires_at>UTC_TIMESTAMP(3) OR status IN ('QUEUED','PROCESSING'))" + (lock ? " FOR UPDATE" : ""),
                id, user);
        if (rows.isEmpty()) throw BizException.notFound("上传任务不存在或已过期");
        var s = rows.get(0);
        drive.access(user, number(s, "space_id"), false);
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
        drive.checkQuota(user, number(s, "size_bytes"));
        String token = com.wanyue.cloud.modules.drive.personal.PrivateTokenFilter.currentToken();
        db.update("UPDATE upload_session SET status='QUEUED',completion_requested_at=UTC_TIMESTAMP(3),completion_sha256=COALESCE(?,completion_sha256),backup_conflict=COALESCE(?,backup_conflict),completion_error=NULL,completion_private_token=? WHERE id=?",
                expectedSha256, backupConflict, cipher.encrypt(token), id);
        return status(user, id, false);
    }

    @Transactional
    public Map<String, Object> beginCompletion(long user, long id) {
        var s = session(user, id, true);
        if (!Set.of("QUEUED", "PROCESSING").contains(s.get("status"))) return null;
        drive.resolveNodeAccess(user, number(s, "space_id"), number(s, "parent_id"), true, false);
        db.update("UPDATE upload_session SET status='PROCESSING' WHERE id=?", id);
        return s;
    }

    public DriveService.PreparedUpload prepareCompletion(long id, Map<String, Object> s) throws IOException {
        if ("DIRECT".equals(s.get("upload_mode"))) return direct.prepare(s);
        int count = (int) number(s, "chunk_count");
        drive.checkUploadPolicy((String) s.get("name"), number(s, "size_bytes"));
        drive.checkQuota(number(s, "user_id"), number(s, "size_bytes"));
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
                    (String) s.get("mime_type"), choice == null ? null : choice.replaceId(), choice == null ? null : choice.revision(), prepared);
            fileId = Long.parseLong(node.id());
        }
        String outcome = number(s,"backup_protocol")!=2 ? null : skipped ? "SKIPPED" :
                choice.existingId()!=null ? "REUSED" : choice.replaceId()!=null ? "REPLACED" : "CREATED";
        db.update("UPDATE upload_session SET status='COMPLETED',file_id=?,backup_skipped=?,backup_outcome=?,completion_private_token=NULL,expires_at=DATE_ADD(UTC_TIMESTAMP(3), INTERVAL ? HOUR) WHERE id=?",
                fileId, skipped, outcome, policy.uploadSessionTtlHours(), id);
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

    @Transactional(rollbackFor = Exception.class)
    public void chunk(long user, long id, int index, InputStream stream, long size) throws IOException {
        chunk(user, id, index, stream, size, null);
    }

    @Transactional(rollbackFor = Exception.class)
    public void chunk(long user, long id, int index, InputStream stream, long size, String expectedSha256) throws IOException {
        var s = session(user, id, true);
        int count = (int) number(s, "chunk_count");
        if ("DIRECT".equals(s.get("upload_mode"))) throw BizException.conflict("直传任务请上传到对象存储");
        long sessionChunkSize = number(s, "chunk_size");
        if (!Set.of("UPLOADING", "FAILED").contains(s.get("status"))) throw BizException.conflict("上传已结束");
        if (index < 0 || index >= count) throw new BizException(HttpStatus.BAD_REQUEST, 400, "分片编号无效");
        long expected = index == count - 1 ? number(s, "size_bytes") - (long) index * sessionChunkSize : sessionChunkSize;
        if (size != expected) throw new BizException(HttpStatus.BAD_REQUEST, 400, "分片大小不正确");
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
            Files.move(staging, part(id, index), StandardCopyOption.REPLACE_EXISTING);
            db.update("UPDATE upload_session SET last_activity_at=UTC_TIMESTAMP(3) WHERE id=?", id);
            if ("FAILED".equals(s.get("status"))) {
                db.update("UPDATE upload_session SET status='UPLOADING',completion_error=NULL WHERE id=?", id);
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
        var s = session(user, id, true);
        if ("DIRECT".equals(s.get("upload_mode"))) throw BizException.conflict("直传任务请使用异步完成接口");
        if (s.get("status").equals("COMPLETED")) return s.get("file_id").toString();
        if (!s.get("status").equals("UPLOADING")) throw BizException.conflict("上传已取消");
        int count = (int) number(s, "chunk_count");
        for (int i = 0; i < count; i++) if (!Files.isRegularFile(part(id, i))) throw BizException.conflict("仍有分片未上传");
        long lockedProfileId = s.get("storage_profile_id") == null ? 1L : number(s, "storage_profile_id");
        Node node;
        try (var combined = combinedStream(id, count)) {
            node = drive.upload(user, number(s, "space_id"), number(s, "parent_id"), (String) s.get("name"),
                    (String) s.get("mime_type"), combined, number(s, "size_bytes"), null, null, expectedSha256, lockedProfileId);
        }
        db.update("UPDATE upload_session SET status='COMPLETED',file_id=? WHERE id=?", Long.parseLong(node.id()), id);
        TransactionSynchronizationManager.registerSynchronization(new TransactionSynchronization() {
            @Override public void afterCommit() { cleanup(id, count); }
        });
        return node.id();
    }

    @Transactional
    public void cancel(long user, long id) {
        var s = session(user, id, true);
        if (s.get("status").equals("COMPLETED")) throw BizException.conflict("上传已完成");
        // A running worker owns remote completion; cancellation must not race it.
        if ("DIRECT".equals(s.get("upload_mode")) && s.get("status").equals("PROCESSING")) throw BizException.conflict("文件正在完成处理，请稍后重试取消");
        if ("DIRECT".equals(s.get("upload_mode"))) {
            try { direct.abort(s); } catch (IOException e) { throw new java.io.UncheckedIOException("直传清理失败，请重试", e); }
        }
        db.update("UPDATE upload_session SET status='CANCELLED',completion_private_token=NULL WHERE id=?", id);
        cleanup(id, (int) number(s, "chunk_count"));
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
                        + "chunk_size chunkSize, chunk_count chunkCount, status, CAST(file_id AS CHAR) fileId, "
                        + "created_at createdAt, expires_at expiresAt "
                        + "FROM upload_session WHERE user_id=? ORDER BY created_at DESC LIMIT 100",
                user);
        List<Map<String, Object>> result = new ArrayList<>(rows.size());
        for (var row : rows) {
            Map<String, Object> item = new LinkedHashMap<>(row);
            long sid = Long.parseLong(String.valueOf(row.get("id")));
            int count = ((Number) row.get("chunkCount")).intValue();
            int receivedCount = 0;
            if ("COMPLETED".equals(row.get("status"))) {
                receivedCount = count;
            } else {
                for (int i = 0; i < count; i++) {
                    if (Files.isRegularFile(part(sid, i))) receivedCount++;
                }
            }
            item.put("receivedCount", receivedCount);
            result.add(item);
        }
        return result;
    }

    @org.springframework.scheduling.annotation.Scheduled(fixedDelay = 3600000, initialDelay = 3600000)
    @Transactional
    public void cleanExpired() {
        cleanExpiredAndCount();
    }

    @Transactional
    public int cleanExpiredAndCount() {
        var expired = db.queryForList("SELECT * FROM upload_session WHERE expires_at<UTC_TIMESTAMP(3) AND status NOT IN ('EXPIRED','QUEUED','PROCESSING') LIMIT 100 FOR UPDATE SKIP LOCKED");
        int cleaned = 0;
        for (var session : expired) {
            long id = number(session, "id");
            if ("DIRECT".equals(session.get("upload_mode")) && !"COMPLETED".equals(session.get("status"))) {
                try { direct.abort(session); } catch (IOException e) { continue; }
            }
            if (cleanup(id, (int) number(session, "chunk_count"))) {
                db.update("UPDATE upload_session SET status='EXPIRED' WHERE id=?", id);
                cleaned++;
            }
        }
        return cleaned;
    }
}
