package com.wanyue.cloud.modules.drive.sharelink;

import com.baomidou.mybatisplus.core.toolkit.IdWorker;
import com.wanyue.cloud.common.exception.BizException;
import com.wanyue.cloud.common.security.SensitiveRateLimiter;
import com.wanyue.cloud.modules.drive.DriveModels;
import com.wanyue.cloud.modules.drive.DriveService;
import com.wanyue.cloud.modules.drive.sharelink.ShareLinkModels.*;
import com.wanyue.cloud.modules.drive.storage.StorageRouterService;
import com.wanyue.cloud.modules.drive.storage.SecretCipher;
import com.wanyue.cloud.modules.drive.preview.ThumbnailService;
import org.springframework.http.HttpStatus;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.security.crypto.bcrypt.BCryptPasswordEncoder;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.MessageDigest;
import java.security.SecureRandom;
import java.time.Instant;
import java.time.LocalDateTime;
import java.time.ZoneOffset;
import java.util.*;

@Service
public class ShareLinkService {
    private static final SecureRandom RANDOM = new SecureRandom();
    private static final BCryptPasswordEncoder BCRYPT = new BCryptPasswordEncoder(10);

    private final JdbcTemplate db;
    private final DriveService drive;
    private final StorageRouterService storageRouter;
    @org.springframework.beans.factory.annotation.Autowired
    private SecretCipher secretCipher;
    @org.springframework.beans.factory.annotation.Autowired
    private ThumbnailService thumbnails;
    @org.springframework.beans.factory.annotation.Autowired(required = false)
    private SensitiveRateLimiter rateLimiter;

    public ShareLinkService(JdbcTemplate db, DriveService drive, StorageRouterService storageRouter) {
        this.db = db;
        this.drive = drive;
        this.storageRouter = storageRouter;
    }

    public static String sha256Hex(String raw) {
        try {
            MessageDigest md = MessageDigest.getInstance("SHA-256");
            byte[] digest = md.digest(raw.getBytes(StandardCharsets.UTF_8));
            StringBuilder sb = new StringBuilder(64);
            for (byte b : digest) sb.append(String.format("%02x", b));
            return sb.toString();
        } catch (Exception e) {
            throw new IllegalStateException(e);
        }
    }

    private static String generateHighEntropyToken() {
        byte[] bytes = new byte[32];
        RANDOM.nextBytes(bytes);
        return Base64.getUrlEncoder().withoutPadding().encodeToString(bytes);
    }

    private static String toIso(Object ts) {
        if (ts == null) return "";
        if (ts instanceof LocalDateTime ldt) return ldt.toInstant(ZoneOffset.UTC).toString();
        return String.valueOf(ts);
    }

    @Transactional
    public CreatedShareLink create(long user, long spaceId, long nodeId, CreateShareLinkInput input) {
        drive.requireIndependentNode(nodeId);
        drive.resolveNodeAccess(user, spaceId, nodeId, true, false);
        DriveModels.Node node = drive.getNode(spaceId, nodeId, false);
        if (node.hidden() || drive.isProtectedMedia(spaceId, nodeId)) {
            throw BizException.conflict("隐藏文件或文件夹不能创建公开分享链接");
        }
        String token = generateHighEntropyToken();
        String tokenHash = sha256Hex(token);
        String prefix = token.substring(0, Math.min(8, token.length()));
        String rawPwd = input.password() == null ? "" : input.password().strip();
        String pwdHash = rawPwd.isEmpty() ? null : BCRYPT.encode(rawPwd);
        boolean allowDownload = input.allowDownload() == null || input.allowDownload();
        Integer maxDownloads = allowDownload ? input.maxDownloads() : null;
        LocalDateTime expiresAt = (input.expireDays() != null && input.expireDays() > 0)
                ? LocalDateTime.ofInstant(Instant.now().plusSeconds(input.expireDays() * 86400L), ZoneOffset.UTC)
                : null;

        long id = IdWorker.getId();
        db.update(
                "INSERT INTO share_link(id, space_id, node_id, creator_user_id, token_hash, token_prefix, token_encrypted, password_hash, allow_download, max_downloads, expires_at) "
                        + "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                id, spaceId, nodeId, user, tokenHash, prefix, secretCipher.encrypt(token), pwdHash, allowDownload ? 1 : 0, maxDownloads, expiresAt);
        return new CreatedShareLink(
                String.valueOf(id),
                token,
                "/s/" + token,
                pwdHash != null,
                allowDownload,
                maxDownloads,
                expiresAt == null ? "" : expiresAt.toInstant(ZoneOffset.UTC).toString());
    }

    public List<ShareLinkItem> listMyLinks(long user) {
        return db.query(
                "SELECT sl.*, COALESCE(n.name, '(已删除)') node_name, COALESCE(n.node_type, 'FILE') node_type "
                        + "FROM share_link sl LEFT JOIN file_node n ON n.id=sl.node_id "
                        + "LEFT JOIN space s ON s.id=sl.space_id AND s.deleted=0 "
                        + "WHERE sl.creator_user_id=? OR s.owner_user_id=? ORDER BY sl.created_at DESC LIMIT 200",
                (r, i) -> new ShareLinkItem(
                        r.getString("id"),
                        r.getString("space_id"),
                        r.getString("node_id"),
                        r.getString("node_name"),
                        r.getString("node_type"),
                        r.getString("token_prefix"),
                        r.getString("password_hash") != null,
                        r.getBoolean("allow_download"),
                        r.getObject("max_downloads") == null ? null : r.getInt("max_downloads"),
                        r.getInt("download_count"),
                        r.getInt("view_count"),
                        toIso(r.getObject("expires_at")),
                        toIso(r.getObject("disabled_at")),
                        toIso(r.getObject("created_at"))),
                user, user);
    }

    public CreatedShareLink recoverLink(long user, long linkId) {
        var rows = db.queryForList("SELECT * FROM share_link WHERE id=?", linkId);
        if (rows.isEmpty()) throw BizException.notFound("分享链接不存在");
        var row = rows.get(0);
        if (row.get("disabled_at") != null) throw BizException.conflict("该分享链接已停用");
        long creatorId = ((Number) row.get("creator_user_id")).longValue();
        long spaceId = ((Number) row.get("space_id")).longValue();
        if (creatorId != user) {
            String role = drive.resolveSpaceRole(user, spaceId, false);
            if (!"OWNER".equals(role) && !"MANAGER".equals(role)) {
                throw BizException.notFound("分享链接不存在");
            }
        }
        // 找回明文链接前校验当前用户仍对该节点有读权限
        drive.resolveNodeAccess(user, spaceId, ((Number) row.get("node_id")).longValue(), false, false);
        String encrypted = (String) row.get("token_encrypted");
        if (encrypted == null || encrypted.isBlank()) throw BizException.conflict("旧版分享链接无法恢复，请重新创建分享链接");
        String token = secretCipher.decrypt(encrypted);
        if (!sha256Hex(token).equals(row.get("token_hash"))) throw BizException.conflict("分享链接无法恢复，请重新创建");
        return new CreatedShareLink(String.valueOf(linkId), token, "/s/" + token,
                row.get("password_hash") != null, Boolean.TRUE.equals(row.get("allow_download")) || Integer.valueOf(1).equals(row.get("allow_download")),
                row.get("max_downloads") == null ? null : ((Number) row.get("max_downloads")).intValue(), toIso(row.get("expires_at")));
    }

    public Optional<Path> publicThumbnail(String token, String password, Long nodeId, int width) {
        var access = publicLiveAccess(token, password, nodeId);
        return thumbnails.getOrGenerateLazy(access.version(), () -> publicContent(token, password, nodeId, false), width);
    }

    @Transactional
    public void disable(long user, long linkId) {
        var rows = db.queryForList("SELECT id, space_id, creator_user_id FROM share_link WHERE id=? AND disabled_at IS NULL", linkId);
        if (rows.isEmpty()) throw BizException.notFound("分享链接不存在或已停用");
        var row = rows.get(0);
        long creatorId = ((Number) row.get("creator_user_id")).longValue();
        long spaceId = ((Number) row.get("space_id")).longValue();
        if (creatorId != user) {
            String role = drive.resolveSpaceRole(user, spaceId, false);
            if (!"OWNER".equals(role) && !"MANAGER".equals(role)) {
                throw BizException.notFound("分享链接不存在或无权停用");
            }
        }
        int updated = db.update("UPDATE share_link SET disabled_at=UTC_TIMESTAMP(3) WHERE id=? AND disabled_at IS NULL", linkId);
        if (updated != 1) throw BizException.notFound("分享链接不存在或已停用");
    }

    private Map<String, Object> loadActiveLink(String token) {
        if (token == null || token.isBlank() || token.length() > 128) {
            throw BizException.notFound("分享链接无效或已失效");
        }
        String hash = sha256Hex(token.strip());
        var rows = db.queryForList(
                "SELECT sl.*, n.name node_name, n.node_type, n.hidden, n.current_version_id, "
                        + "COALESCE(b.size_bytes, 0) size_bytes, COALESCE(v.mime_type, '') mime_type, "
                        + "CASE WHEN n.node_type='FILE' AND n.current_version_id IS NOT NULL THEN (EXISTS(SELECT 1 FROM live_photo_pair lp WHERE lp.photo_version_id=n.current_version_id) OR EXISTS(SELECT 1 FROM media_asset_source ms WHERE ms.version_id=n.current_version_id AND ms.media_subtype='LIVE') OR EXISTS(SELECT 1 FROM preview_asset pa WHERE pa.version_id=n.current_version_id AND pa.asset_type='LIVE_PHOTO_MP4' AND pa.status='READY')) ELSE FALSE END is_live_photo, "
                        + "COALESCE(u.display_name, '') owner_name, u.status creator_status, u.deleted creator_deleted "
                        + "FROM share_link sl "
                        + "JOIN space s ON s.id=sl.space_id AND s.deleted=0 AND s.status='ACTIVE' "
                        + "JOIN file_node n ON n.id=sl.node_id AND n.deleted_at IS NULL "
                        + "LEFT JOIN file_version v ON v.id=n.current_version_id "
                        + "LEFT JOIN blob_object b ON b.id=v.blob_id "
                        + "LEFT JOIN sys_user u ON u.id=sl.creator_user_id "
                        + "WHERE sl.token_hash=?",
                hash);
        if (rows.isEmpty()) throw BizException.notFound("分享链接无效或已失效");
        var row = rows.get(0);
        // 创建者被禁用或删除时，外链立即失效
        Object creatorStatus = row.get("creator_status");
        Object creatorDeleted = row.get("creator_deleted");
        if ((creatorStatus instanceof Number st && st.intValue() != 1) || (creatorDeleted instanceof Number del && del.intValue() != 0)) {
            throw BizException.notFound("该分享链接已失效");
        }
        if (row.get("disabled_at") != null || Boolean.TRUE.equals(row.get("hidden")) || drive.isProtectedMedia(((Number)row.get("space_id")).longValue(), ((Number)row.get("node_id")).longValue())) {
            throw BizException.notFound("该分享链接已停用");
        }
        Object exp = row.get("expires_at");
        if (exp instanceof LocalDateTime ldt && ldt.isBefore(LocalDateTime.now(ZoneOffset.UTC))) {
            throw BizException.notFound("该分享链接已过期");
        }
        return row;
    }

    private void checkPasswordIfNeeded(Map<String, Object> link, String password) {
        String pwdHash = (String) link.get("password_hash");
        if (pwdHash == null) return;
        String linkId = String.valueOf(link.get("id"));
        if (password == null || !BCRYPT.matches(password.strip(), pwdHash)) {
            if (rateLimiter != null) {
                rateLimiter.checkAndRecord("share_pwd", linkId, 10, 300, "提取码错误次数过多，请 5 分钟后再试");
            }
            throw new BizException(HttpStatus.FORBIDDEN, 403, "提取码错误或未提供提取码");
        }
        if (rateLimiter != null) {
            rateLimiter.reset("share_pwd", linkId);
        }
    }

    public PublicShareMeta publicMeta(String token, String password) {
        var link = loadActiveLink(token);
        String pwdHash = (String) link.get("password_hash");
        boolean requiresPwd = pwdHash != null;
        boolean unlocked = !requiresPwd;
        if (requiresPwd && password != null && !password.isBlank()) {
            String linkId = String.valueOf(link.get("id"));
            if (BCRYPT.matches(password.strip(), pwdHash)) {
                unlocked = true;
                if (rateLimiter != null) rateLimiter.reset("share_pwd", linkId);
            } else if (rateLimiter != null) {
                rateLimiter.checkAndRecord("share_pwd", linkId, 10, 300, "提取码错误次数过多，请 5 分钟后再试");
            }
        }
        db.update("UPDATE share_link SET view_count=view_count+1 WHERE id=?", ((Number) link.get("id")).longValue());
        Object liveObj = link.get("is_live_photo");
        boolean livePhoto = Boolean.TRUE.equals(liveObj) || (liveObj instanceof Number num && num.intValue() != 0);
        return new PublicShareMeta(
                String.valueOf(link.get("node_id")),
                String.valueOf(link.get("node_name")),
                String.valueOf(link.get("node_type")),
                ((Number) link.get("size_bytes")).longValue(),
                String.valueOf(link.get("mime_type")),
                String.valueOf(link.get("owner_name")),
                requiresPwd,
                unlocked,
                Boolean.TRUE.equals(link.get("allow_download")) || Integer.valueOf(1).equals(link.get("allow_download")),
                toIso(link.get("expires_at")),
                livePhoto);
    }

    public boolean verifyPassword(String token, String password) {
        var link = loadActiveLink(token);
        checkPasswordIfNeeded(link, password);
        return true;
    }

    public PublicNodeList publicNodes(String token, String password, Long parentId, int page, int pageSize) {
        var link = loadActiveLink(token);
        checkPasswordIfNeeded(link, password);
        long spaceId = ((Number) link.get("space_id")).longValue();
        long rootNodeId = ((Number) link.get("node_id")).longValue();
        if (!"FOLDER".equals(link.get("node_type"))) {
            throw new BizException(HttpStatus.BAD_REQUEST, 400, "该分享为单个文件");
        }
        long targetParent = parentId == null ? rootNodeId : parentId;
        Integer inside = db.queryForObject(
                "SELECT COUNT(*) FROM file_node_closure c JOIN file_node n ON n.id=c.descendant_id "
                        + "WHERE c.space_id=? AND c.ancestor_id=? AND c.descendant_id=? AND n.deleted_at IS NULL AND n.hidden=FALSE",
                Integer.class, spaceId, rootNodeId, targetParent);
        if (inside == null || inside == 0 || drive.isProtectedMedia(spaceId, targetParent)) {
            throw BizException.notFound("目录不存在或超出分享范围");
        }
        int safePage = Math.max(1, page);
        int safePageSize = Math.min(200, Math.max(1, pageSize));
        int offset = (safePage - 1) * safePageSize;
        Long totalCount = db.queryForObject(
                "SELECT COUNT(*) FROM file_node n "
                        + "WHERE n.space_id=? AND n.parent_id=? AND n.live_photo_owner_id IS NULL AND n.deleted_at IS NULL AND n.hidden=FALSE",
                Long.class, spaceId, targetParent);
        long total = totalCount == null ? 0L : totalCount;
        List<PublicNode> items = db.query(
                "SELECT n.id, n.parent_id, n.name, n.node_type, COALESCE(b.size_bytes,0) size_bytes, COALESCE(v.mime_type,'') mime_type, n.updated_at, "
                        + "CASE WHEN n.node_type='FILE' AND n.current_version_id IS NOT NULL THEN (EXISTS(SELECT 1 FROM live_photo_pair lp WHERE lp.photo_version_id=n.current_version_id) OR EXISTS(SELECT 1 FROM media_asset_source ms WHERE ms.version_id=n.current_version_id AND ms.media_subtype='LIVE') OR EXISTS(SELECT 1 FROM preview_asset pa WHERE pa.version_id=n.current_version_id AND pa.asset_type='LIVE_PHOTO_MP4' AND pa.status='READY')) ELSE FALSE END is_live_photo "
                        + "FROM file_node n LEFT JOIN file_version v ON v.id=n.current_version_id LEFT JOIN blob_object b ON b.id=v.blob_id "
                        + "WHERE n.space_id=? AND n.parent_id=? AND n.live_photo_owner_id IS NULL AND n.deleted_at IS NULL AND n.hidden=FALSE "
                        + "ORDER BY n.node_type DESC, n.name ASC LIMIT ? OFFSET ?",
                (r, i) -> new PublicNode(
                        r.getString("id"),
                        r.getString("parent_id"),
                        r.getString("name"),
                        r.getString("node_type"),
                        r.getLong("size_bytes"),
                        r.getString("mime_type"),
                        toIso(r.getObject("updated_at")),
                        r.getBoolean("is_live_photo")),
                spaceId, targetParent, safePageSize, offset);
        return new PublicNodeList(items, total, safePage, safePageSize);
    }

    private record SharedBlobMeta(long profileId, String storageKey, long sizeBytes, String name, String mimeType, String sha256) {}

    public record PublicLiveAccess(long user, long space, long node, long version) {}

    public PublicLiveAccess publicLiveAccess(String token, String password, Long fileNodeId) {
        var link = loadActiveLink(token);
        checkPasswordIfNeeded(link, password);
        long space = ((Number) link.get("space_id")).longValue();
        long root = ((Number) link.get("node_id")).longValue();
        long node = fileNodeId == null ? root : fileNodeId;
        Integer inside = db.queryForObject("SELECT COUNT(*) FROM file_node_closure c JOIN file_node n ON n.id=c.descendant_id WHERE c.space_id=? AND c.ancestor_id=? AND c.descendant_id=? AND n.deleted_at IS NULL AND n.hidden=FALSE AND n.live_photo_owner_id IS NULL", Integer.class, space, root, node);
        if (inside == null || inside == 0 || drive.isProtectedMedia(space, node)) throw BizException.notFound("文件不存在或超出分享范围");
        var target = drive.getNode(space, node, false);
        if (!"FILE".equals(target.nodeType()) || target.currentVersionId() == null) throw BizException.notFound("文件不存在");
        return new PublicLiveAccess(((Number) link.get("creator_user_id")).longValue(), space, node, Long.parseLong(target.currentVersionId()));
    }

    public DriveModels.Content publicContent(String token, String password, Long fileNodeId, boolean download) {
        var link = loadActiveLink(token);
        checkPasswordIfNeeded(link, password);
        boolean allowDownload = Boolean.TRUE.equals(link.get("allow_download")) || Integer.valueOf(1).equals(link.get("allow_download"));
        if (download && !allowDownload) {
            throw new BizException(HttpStatus.FORBIDDEN, 403, "分享者已禁止下载该资源");
        }
        Object maxDlObj = link.get("max_downloads");
        int dlCount = ((Number) link.get("download_count")).intValue();
        if (download && maxDlObj != null && dlCount >= ((Number) maxDlObj).intValue()) {
            throw new BizException(HttpStatus.FORBIDDEN, 403, "已达到该分享链接的最大下载次数");
        }

        long spaceId = ((Number) link.get("space_id")).longValue();
        long rootNodeId = ((Number) link.get("node_id")).longValue();
        long targetFileId = fileNodeId == null ? rootNodeId : fileNodeId;

        Integer inside = db.queryForObject(
                "SELECT COUNT(*) FROM file_node_closure WHERE space_id=? AND ancestor_id=? AND descendant_id=?",
                Integer.class, spaceId, rootNodeId, targetFileId);
        if (inside == null || inside == 0 || drive.isProtectedMedia(spaceId, targetFileId)) {
            throw BizException.notFound("文件不存在或超出分享范围");
        }
        // 先查询元数据并释放 JDBC 连接，再执行远程存储读取/物化，避免长时间占用数据库事务连接。
        var rows = db.query(
                "SELECT n.name, n.node_type, n.hidden, b.storage_key, b.storage_profile_id, b.size_bytes, v.mime_type, b.sha256 "
                        + "FROM file_node n JOIN file_version v ON v.id=n.current_version_id JOIN blob_object b ON b.id=v.blob_id "
                        + "WHERE n.space_id=? AND n.id=? AND n.live_photo_owner_id IS NULL AND n.deleted_at IS NULL AND n.hidden=FALSE",
                (r, i) -> new SharedBlobMeta(
                        r.getObject("storage_profile_id") == null ? 1L : r.getLong("storage_profile_id"),
                        r.getString("storage_key"),
                        r.getLong("size_bytes"),
                        r.getString("name"),
                        r.getString("mime_type"),
                        r.getString("sha256")),
                spaceId, targetFileId);
        if (rows.isEmpty()) {
            throw BizException.notFound("文件内容不存在");
        }
        SharedBlobMeta meta = rows.get(0);
        long linkId = ((Number) link.get("id")).longValue();
        // 先原子扣减下载次数（含过期时间校验），避免并发撞击 maxDownloads 时反复回源拉取 S3 大文件；若拉取失败则自动补偿回退次数
        boolean claimed = false;
        if (download) {
            int updated = db.update(
                    "UPDATE share_link SET download_count=download_count+1 "
                            + "WHERE id=? AND disabled_at IS NULL "
                            + "AND (expires_at IS NULL OR expires_at > UTC_TIMESTAMP(3)) "
                            + "AND (max_downloads IS NULL OR download_count < max_downloads)",
                    linkId);
            if (updated != 1) {
                throw new BizException(HttpStatus.FORBIDDEN, 403, "已达到该分享链接的最大下载次数或链接已失效");
            }
            claimed = true;
        }
        try {
            if (download) {
                var pairs = db.queryForList("SELECT n.current_version_id FROM file_node n JOIN live_photo_pair p ON p.photo_version_id=n.current_version_id WHERE n.id=? AND n.space_id=?", targetFileId, spaceId);
                if (!pairs.isEmpty()) return drive.completeContentByVerifiedTicket(spaceId, targetFileId, ((Number) pairs.get(0).get("current_version_id")).longValue());
            }
            Path path = storageRouter.resolveReadablePath(meta.profileId(), meta.storageKey());
            if (!Files.isRegularFile(path)) {
                throw BizException.notFound("文件内容不存在");
            }
            return new DriveModels.Content(path, meta.sizeBytes(), meta.name(), meta.mimeType(), meta.sha256());
        } catch (RuntimeException ex) {
            if (claimed) {
                db.update("UPDATE share_link SET download_count=GREATEST(0, download_count-1) WHERE id=?", linkId);
            }
            throw ex;
        }
    }

    /** 轻量认领一次外链下载计数（用于实况照片分轨下载票据，避免白打包无用 ZIP） */
    public void claimDownloadCount(String token, String password, Long fileNodeId) {
        var link = loadActiveLink(token);
        checkPasswordIfNeeded(link, password);
        boolean allowDownload = Boolean.TRUE.equals(link.get("allow_download")) || Integer.valueOf(1).equals(link.get("allow_download"));
        if (!allowDownload) {
            throw new BizException(HttpStatus.FORBIDDEN, 403, "分享者已禁止下载该资源");
        }
        int updated = db.update(
                "UPDATE share_link SET download_count=download_count+1 "
                        + "WHERE id=? AND disabled_at IS NULL "
                        + "AND (expires_at IS NULL OR expires_at > UTC_TIMESTAMP(3)) "
                        + "AND (max_downloads IS NULL OR download_count < max_downloads)",
                ((Number) link.get("id")).longValue());
        if (updated != 1) {
            throw new BizException(HttpStatus.FORBIDDEN, 403, "已达到该分享链接的最大下载次数或链接已失效");
        }
    }

    @Transactional
    public DriveModels.Node saveToMyDrive(long user, String token, String passwordHeader, SavePublicShareInput input) {
        var link = loadActiveLink(token);
        String effectivePassword = (passwordHeader != null && !passwordHeader.isBlank())
                ? passwordHeader
                : input.password();
        checkPasswordIfNeeded(link, effectivePassword);
        boolean allowDownload = Boolean.TRUE.equals(link.get("allow_download")) || Integer.valueOf(1).equals(link.get("allow_download"));
        if (!allowDownload) {
            throw new BizException(HttpStatus.FORBIDDEN, 403, "分享者已禁止下载或转存该资源");
        }
        // 转存同样受 maxDownloads 限制，防止绕过下载次数上限
        int claimed = db.update(
                "UPDATE share_link SET download_count=download_count+1 "
                        + "WHERE id=? AND disabled_at IS NULL "
                        + "AND (expires_at IS NULL OR expires_at > UTC_TIMESTAMP(3)) "
                        + "AND (max_downloads IS NULL OR download_count < max_downloads)",
                ((Number) link.get("id")).longValue());
        if (claimed != 1) {
            throw new BizException(HttpStatus.FORBIDDEN, 403, "已达到该分享链接的最大下载次数或链接已失效");
        }

        long sourceSpaceId = ((Number) link.get("space_id")).longValue();
        long rootNodeId = ((Number) link.get("node_id")).longValue();
        long targetSourceId = input.nodeId() == null ? rootNodeId : input.nodeId();

        Integer inside = db.queryForObject(
                "SELECT COUNT(*) FROM file_node_closure c JOIN file_node n ON n.id=c.descendant_id "
                        + "WHERE c.space_id=? AND c.ancestor_id=? AND c.descendant_id=? "
                        + "AND n.deleted_at IS NULL AND n.hidden=FALSE AND n.live_photo_owner_id IS NULL",
                Integer.class, sourceSpaceId, rootNodeId, targetSourceId);
        if (inside == null || inside == 0 || drive.isProtectedMedia(sourceSpaceId, targetSourceId)) {
            throw BizException.notFound("文件不存在或超出分享范围");
        }
        return drive.copySubtreeFromPublicShare(
                user,
                sourceSpaceId,
                targetSourceId,
                input.targetSpaceId(),
                input.targetParentId());
    }
}
