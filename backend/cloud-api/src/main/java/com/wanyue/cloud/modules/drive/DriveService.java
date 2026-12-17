package com.wanyue.cloud.modules.drive;

import com.baomidou.mybatisplus.core.toolkit.IdWorker;
import com.wanyue.cloud.common.exception.BizException;
import org.springframework.http.HttpStatus;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.core.RowMapper;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.transaction.support.TransactionSynchronization;
import org.springframework.transaction.support.TransactionSynchronizationManager;
import java.io.*;
import java.util.*;
import static com.wanyue.cloud.modules.drive.DriveModels.*;

@Service
public class DriveService {
    private final JdbcTemplate db;
    private final LocalStorage storage;
    private final com.wanyue.cloud.modules.drive.storage.StorageRouterService storageRouter;
    private final com.wanyue.cloud.modules.ops.SystemPolicyService policy;
    @org.springframework.beans.factory.annotation.Value("${cloud.storage.preview-root:data/previews}")
    private String previewRoot = "data/previews";
    @org.springframework.beans.factory.annotation.Autowired(required = false)
    private com.wanyue.cloud.modules.drive.preview.ThumbnailService imageThumbnails;
    @org.springframework.beans.factory.annotation.Autowired(required = false)
    private org.springframework.transaction.support.TransactionTemplate txTemplate;
    public DriveService(
            JdbcTemplate db,
            LocalStorage storage,
            com.wanyue.cloud.modules.drive.storage.StorageRouterService storageRouter,
            com.wanyue.cloud.modules.ops.SystemPolicyService policy) {
        this.db=db; this.storage=storage; this.storageRouter=storageRouter; this.policy=policy;
    }
    public long usedBytes(long user) {
        Long used = db.queryForObject(
                "SELECT COALESCE(SUM(b.size_bytes),0) FROM file_node n "
                        + "JOIN space s ON s.id=n.space_id "
                        + "JOIN file_version v ON v.file_id=n.id "
                        + "JOIN blob_object b ON b.id=v.blob_id "
                        + "WHERE s.owner_user_id=? AND s.deleted=0 AND s.status='ACTIVE'",
                Long.class, user);
        return used == null ? 0L : used;
    }
    public long spaceOwnerId(long space) {
        Long owner = db.queryForObject(
                "SELECT owner_user_id FROM space WHERE id=? AND deleted=0",
                Long.class, space);
        if (owner == null) throw BizException.notFound("空间不存在");
        return owner;
    }

    public long pendingUploadBytes(long user) {
        return pendingUploadBytes(user, null);
    }

    public long pendingUploadBytes(long user, Long excludeSessionId) {
        String sql = "SELECT COALESCE(SUM(u.size_bytes),0) FROM upload_session u "
                + "JOIN space s ON s.id=u.space_id "
                + "WHERE s.owner_user_id=? AND s.deleted=0 AND s.status='ACTIVE' "
                + (excludeSessionId != null ? "AND u.id<>? " : "")
                + "AND (u.status IN ('QUEUED','PROCESSING') "
                + "  OR (u.status='UPLOADING' AND u.expires_at>UTC_TIMESTAMP(3) "
                + "      AND COALESCE(u.last_activity_at, u.created_at)>DATE_SUB(UTC_TIMESTAMP(3), INTERVAL 15 MINUTE)))";
        Long pending = excludeSessionId != null
                ? db.queryForObject(sql, Long.class, user, excludeSessionId)
                : db.queryForObject(sql, Long.class, user);
        return pending == null ? 0L : pending;
    }

    public long effectiveQuotaBytes(long user) {
        var rows = db.queryForList("SELECT quota_bytes FROM sys_user WHERE id=? AND deleted=0", user);
        if (!rows.isEmpty() && rows.get(0).get("quota_bytes") != null) {
            return ((Number) rows.get(0).get("quota_bytes")).longValue();
        }
        return policy.userDefaultQuotaBytes();
    }

    public void checkQuota(long user, long incomingBytes) {
        checkQuota(user, incomingBytes, null);
    }

    public void checkQuota(long user, long incomingBytes, Long excludeSessionId) {
        long quotaBytes = effectiveQuotaBytes(user);
        if (quotaBytes <= 0) return;
        if (org.springframework.transaction.support.TransactionSynchronizationManager.isActualTransactionActive()) {
            db.queryForList("SELECT id FROM sys_user WHERE id=? FOR UPDATE", user);
        }
        if (usedBytes(user) + pendingUploadBytes(user, excludeSessionId) + Math.max(0L, incomingBytes) > quotaBytes) {
            throw new BizException(HttpStatus.PAYLOAD_TOO_LARGE, 20001, "存储空间容量不足");
        }
    }

    public void checkQuotaForSpace(long space, long incomingBytes) {
        checkQuota(spaceOwnerId(space), incomingBytes, null);
    }

    public void checkQuotaForSpace(long space, long incomingBytes, Long excludeSessionId) {
        checkQuota(spaceOwnerId(space), incomingBytes, excludeSessionId);
    }

    /** 事务内复用既有物理对象时加共享锁并校验其仍然存活，防止与孤儿 GC 并发误删 */
    private void lockBlobForReuse(long blobId) {
        var rows = db.queryForList("SELECT id FROM blob_object WHERE id=? FOR SHARE", blobId);
        if (rows.isEmpty()) {
            throw BizException.conflict("源文件物理对象已失效，请重新上传或刷新重试");
        }
    }

    /** 校验账号未被管理员禁用或删除（仅拦截 sys_user 中状态非正常或已软删的账号） */
    public void requireActiveUser(long user) {
        Integer blocked = db.queryForObject("SELECT COUNT(*) FROM sys_user WHERE id=? AND (deleted<>0 OR status<>1)", Integer.class, user);
        if (blocked != null && blocked > 0) {
            throw new BizException(HttpStatus.FORBIDDEN, 403, "账号已被禁用或不存在");
        }
    }

    /** 校验指定私密空间的单空间解锁会话或全局 Vault 会话有效 */
    public void requirePrivateOrVaultSession(long user, long spaceId) {
        String token = com.wanyue.cloud.modules.drive.personal.PrivateTokenFilter.currentToken();
        if (token == null || token.isBlank()) {
            throw new BizException(HttpStatus.LOCKED, 423, "请先解锁私密空间");
        }
        String hash = com.wanyue.cloud.modules.drive.sharelink.ShareLinkService.sha256Hex(token);
        Long cnt = db.queryForObject(
                "SELECT COUNT(*) FROM private_space_session WHERE user_id=? AND space_id IN (?, 0) AND token_hash=? AND revoked_at IS NULL AND expires_at>UTC_TIMESTAMP(3)",
                Long.class, user, spaceId, hash);
        if (cnt == null || cnt == 0) {
            throw new BizException(HttpStatus.LOCKED, 423, "私密空间会话已失效，请重新解锁");
        }
    }

    @org.springframework.beans.factory.annotation.Autowired(required = false)
    private com.wanyue.cloud.modules.drive.preview.VideoStreamingService videoStreamingService;

    private void cancelVideoStreamingAfterCommit(List<Long> versionIds) {
        if (videoStreamingService == null || versionIds == null || versionIds.isEmpty()) return;
        List<Long> copy = List.copyOf(versionIds);
        if (TransactionSynchronizationManager.isSynchronizationActive()) {
            TransactionSynchronizationManager.registerSynchronization(new TransactionSynchronization() {
                @Override public void afterCommit() {
                    for (long vid : copy) videoStreamingService.cancelAndCleanup(vid);
                }
            });
        } else {
            for (long vid : copy) videoStreamingService.cancelAndCleanup(vid);
        }
    }
    public void checkUploadPolicy(String fileName, long sizeBytes) {
        long maxFileBytes = policy.uploadMaxFileBytes();
        if (maxFileBytes > 0 && sizeBytes > maxFileBytes) {
            throw new BizException(HttpStatus.PAYLOAD_TOO_LARGE, 413,
                    "单文件大小超出系统上限（当前上限 " + policy.uploadMaxFileMb() + " MB）");
        }
        Set<String> blocked = policy.getBlockedExtensions();
        if (!blocked.isEmpty() && fileName != null && fileName.contains(".")) {
            String ext = fileName.substring(fileName.lastIndexOf('.') + 1).toLowerCase(Locale.ROOT);
            if (blocked.contains(ext)) {
                throw new BizException(HttpStatus.FORBIDDEN, 403, "系统策略禁止上传 ." + ext + " 类型文件");
            }
        }
    }
    private static final String NODE_SELECT = "SELECT n.*,COALESCE(b.size_bytes,0)+CASE WHEN n.node_type='FILE' THEN COALESCE((SELECT SUM(cb.size_bytes) FROM file_node cn JOIN file_version cv ON cv.id=cn.current_version_id JOIN blob_object cb ON cb.id=cv.blob_id WHERE cn.live_photo_owner_id=n.id),0) ELSE 0 END size_bytes,COALESCE(v.mime_type,'') mime_type,"
            + "CASE WHEN n.node_type='FOLDER' THEN EXISTS(SELECT 1 FROM file_node c WHERE c.space_id=n.space_id AND c.parent_id=n.id AND c.deleted_at IS NULL AND c.node_type='FOLDER') ELSE FALSE END has_children,"
            + "CASE WHEN n.node_type='FOLDER' THEN EXISTS(SELECT 1 FROM file_node c WHERE c.space_id=n.space_id AND c.parent_id=n.id AND c.deleted_at IS NULL AND c.live_photo_owner_id IS NULL) ELSE FALSE END has_content,"
            + "CASE WHEN n.node_type='FILE' AND n.current_version_id IS NOT NULL THEN (EXISTS(SELECT 1 FROM live_photo_pair lp WHERE lp.photo_version_id=n.current_version_id) OR EXISTS(SELECT 1 FROM media_asset_source ms WHERE ms.version_id=n.current_version_id AND ms.media_subtype='LIVE') OR EXISTS(SELECT 1 FROM preview_asset pa WHERE pa.version_id=n.current_version_id AND pa.asset_type='LIVE_PHOTO_MP4' AND pa.status='READY')) ELSE FALSE END is_live_photo "
            + "FROM file_node n LEFT JOIN file_version v ON v.id=n.current_version_id LEFT JOIN blob_object b ON b.id=v.blob_id ";
    private static final RowMapper<Node> NODE_MAPPER = (r,i) -> new Node(r.getString("id"),r.getString("space_id"),
            r.getString("parent_id"),r.getString("name"),r.getString("node_type"),r.getString("current_version_id"),
            r.getLong("revision"),r.getLong("size_bytes"),r.getString("mime_type"),r.getBoolean("hidden"),
            r.getObject("updated_at",java.time.LocalDateTime.class).toInstant(java.time.ZoneOffset.UTC).toString(),
            r.getBoolean("has_children"),r.getBoolean("has_content"),r.getBoolean("is_live_photo"));
    public static String validName(String name) {
        if (name == null || name.isBlank() || name.length()>255 || !name.equals(name.strip())
                || name.equals(".") || name.equals("..") || name.chars().anyMatch(Character::isISOControl)
                || name.matches(".*[\\\\/:*?\"<>|].*"))
            throw new BizException(HttpStatus.BAD_REQUEST,400,"名称为空或含非法字符");
        return name;
    }
    public record NodeAccess(String role, Long sharedRootId) {
        public boolean canWrite() {
            return "OWNER".equals(role) || "MANAGER".equals(role) || "EDITOR".equals(role);
        }
    }

    /** Resolve space-level role (OWNER for owner, or active space_member role for SHARED space; PRIVATE requires unlocked session). */
    public String resolveSpaceRole(long user, long space, boolean lock) {
        var rows = db.queryForList(
                "SELECT s.owner_user_id, s.kind, m.role member_role "
                        + "FROM space s "
                        + "LEFT JOIN space_member m ON m.space_id=s.id AND m.user_id=? AND m.deleted=0 "
                        + "  AND (m.expires_at IS NULL OR m.expires_at > UTC_TIMESTAMP(3)) "
                        + "WHERE s.id=? AND s.deleted=0 AND s.status='ACTIVE' AND s.kind IN ('PERSONAL','SHARED','PRIVATE')"
                        + (lock ? " FOR UPDATE" : ""),
                user, space);
        if (rows.isEmpty()) return null;
        var row = rows.get(0);
        long ownerId = ((Number) row.get("owner_user_id")).longValue();
        String kind = String.valueOf(row.get("kind"));
        if ("PRIVATE".equals(kind)) {
            if (ownerId != user) return null;
            String token = com.wanyue.cloud.modules.drive.personal.PrivateTokenFilter.currentToken();
            if (token == null || token.isBlank()) {
                throw new BizException(HttpStatus.LOCKED, 423, "私密空间已锁定，请先输入密码解锁");
            }
            String hash = com.wanyue.cloud.modules.drive.sharelink.ShareLinkService.sha256Hex(token);
            var sess = db.queryForList(
                    "SELECT id, idle_timeout_minutes, "
                            + "CASE WHEN expires_at < DATE_ADD(UTC_TIMESTAMP(3), INTERVAL (idle_timeout_minutes * 60 - 30) SECOND) THEN 1 ELSE 0 END AS needs_refresh "
                            + "FROM private_space_session "
                            + "WHERE space_id IN (?, 0) AND user_id=? AND token_hash=? AND revoked_at IS NULL AND expires_at > UTC_TIMESTAMP(3) LIMIT 1",
                    space, user, hash);
            if (sess.isEmpty()) {
                throw new BizException(HttpStatus.LOCKED, 423, "私密空间授权已过期或已锁定，请重新解锁");
            }
            if (((Number) sess.get(0).get("needs_refresh")).intValue() == 1) {
                int idleMin = ((Number) sess.get(0).get("idle_timeout_minutes")).intValue();
                db.update("UPDATE private_space_session SET expires_at=DATE_ADD(UTC_TIMESTAMP(3), INTERVAL ? MINUTE) WHERE id=?",
                        idleMin, ((Number) sess.get(0).get("id")).longValue());
            }
            return "OWNER";
        }
        if (ownerId == user) return "OWNER";
        if ("SHARED".equals(kind) && row.get("member_role") != null) {
            return String.valueOf(row.get("member_role"));
        }
        return null;
    }

    public boolean hasValidVaultSession(long user) {
        String token = com.wanyue.cloud.modules.drive.personal.PrivateTokenFilter.currentToken();
        if (token == null || token.isBlank()) return false;
        String hash = com.wanyue.cloud.modules.drive.sharelink.ShareLinkService.sha256Hex(token);
        var sess = db.queryForList(
                "SELECT id FROM private_space_session "
                        + "WHERE space_id=0 AND user_id=? AND token_hash=? AND revoked_at IS NULL AND expires_at>UTC_TIMESTAMP(3)",
                user, hash);
        return !sess.isEmpty();
    }

    /** 校验个人中心「私密设置」全局解锁会话（space_id=0），并按空闲超时续期（30秒节流避免并发缩略图锁竞争）。 */
    public void requireVaultSession(long user) {
        String token = com.wanyue.cloud.modules.drive.personal.PrivateTokenFilter.currentToken();
        if (token == null || token.isBlank()) {
            throw new BizException(HttpStatus.LOCKED, 423, "私密设置已锁定，请先输入密码解锁");
        }
        String hash = com.wanyue.cloud.modules.drive.sharelink.ShareLinkService.sha256Hex(token);
        var sess = db.queryForList(
                "SELECT id, idle_timeout_minutes, "
                        + "CASE WHEN expires_at < DATE_ADD(UTC_TIMESTAMP(3), INTERVAL (idle_timeout_minutes * 60 - 30) SECOND) THEN 1 ELSE 0 END AS needs_refresh "
                        + "FROM private_space_session "
                        + "WHERE space_id=0 AND user_id=? AND token_hash=? AND revoked_at IS NULL AND expires_at > UTC_TIMESTAMP(3) LIMIT 1",
                user, hash);
        if (sess.isEmpty()) {
            throw new BizException(HttpStatus.LOCKED, 423, "私密设置授权已过期或已锁定，请重新验证密码");
        }
        if (((Number) sess.get(0).get("needs_refresh")).intValue() == 1) {
            int idleMin = ((Number) sess.get(0).get("idle_timeout_minutes")).intValue();
            db.update("UPDATE private_space_session SET expires_at=DATE_ADD(UTC_TIMESTAMP(3), INTERVAL ? MINUTE) WHERE id=?",
                    idleMin, ((Number) sess.get(0).get("id")).longValue());
        }
    }

    /** Resolve node-level access: space role first, then nearest ancestor resource_share via closure table. */
    public NodeAccess resolveNodeAccess(long user, long space, long nodeId, boolean requireWrite, boolean lock) {
        String spaceRole = resolveSpaceRole(user, space, lock);
        if (spaceRole != null) {
            if (nodeId > 0 && isProtectedMedia(space, nodeId)) {
                if (!"OWNER".equals(spaceRole)) throw BizException.notFound("无权访问私密文件");
                String kind = db.queryForObject("SELECT kind FROM space WHERE id=?", String.class, space);
                if (!"PRIVATE".equals(kind)) requireVaultSession(user);
            }
            NodeAccess access = new NodeAccess(spaceRole, null);
            if (!requireWrite || access.canWrite()) {
                return access;
            }
            // 空间角色为只读（VIEWER）时，继续检查是否对当前节点/祖先有更高权限的文件夹级 resource_share（如 EDITOR）
            if (nodeId > 0 && !isProtectedMedia(space, nodeId)) {
                var shareUpgrade = db.queryForList(
                        "SELECT rs.node_id, rs.permission "
                                + "FROM file_node_closure c "
                                + "JOIN resource_share rs ON rs.space_id=c.space_id AND rs.node_id=c.ancestor_id "
                                + "WHERE c.space_id=? AND c.descendant_id=? AND rs.target_user_id=? "
                                + "  AND rs.revoked_at IS NULL AND (rs.expires_at IS NULL OR rs.expires_at > UTC_TIMESTAMP(3)) "
                                + "  AND rs.permission IN ('OWNER','MANAGER','EDITOR') "
                                + "ORDER BY c.depth ASC LIMIT 1",
                        space, nodeId, user);
                if (!shareUpgrade.isEmpty()) {
                    long rootId = ((Number) shareUpgrade.get(0).get("node_id")).longValue();
                    String perm = String.valueOf(shareUpgrade.get(0).get("permission"));
                    return new NodeAccess(perm, rootId);
                }
            }
            throw new BizException(HttpStatus.FORBIDDEN, 403, "当前角色仅支持只读访问");
        }
        if (nodeId <= 0) {
            throw BizException.notFound("空间不存在或无权访问");
        }
        var shareRows = db.queryForList(
                "SELECT rs.node_id, rs.permission "
                        + "FROM file_node_closure c "
                        + "JOIN resource_share rs ON rs.space_id=c.space_id AND rs.node_id=c.ancestor_id "
                        + "JOIN space s ON s.id=rs.space_id AND s.deleted=0 AND s.status='ACTIVE' "
                        + "WHERE c.space_id=? AND c.descendant_id=? AND rs.target_user_id=? "
                        + "  AND rs.revoked_at IS NULL AND (rs.expires_at IS NULL OR rs.expires_at > UTC_TIMESTAMP(3)) "
                        + "ORDER BY c.depth ASC LIMIT 1",
                space, nodeId, user);
        if (shareRows.isEmpty() || isProtectedMedia(space, nodeId)) {
            throw BizException.notFound("空间不存在或无权访问");
        }
        long rootId = ((Number) shareRows.get(0).get("node_id")).longValue();
        String perm = String.valueOf(shareRows.get(0).get("permission"));
        NodeAccess access = new NodeAccess(perm, rootId);
        if (requireWrite && !access.canWrite()) {
            throw new BizException(HttpStatus.FORBIDDEN, 403, "当前共享权限仅支持只读访问");
        }
        return access;
    }

    /** Lock the owning space for all tree mutations: prevents races with moves and deletes. */
    public void access(long user, long space, boolean lock) {
        access(user, space, lock, lock);
    }

    public void access(long user, long space, boolean lock, boolean requireWrite) {
        String role = resolveSpaceRole(user, space, lock);
        if (role == null) throw BizException.notFound("空间不存在或无权访问");
        if (requireWrite && !"OWNER".equals(role) && !"MANAGER".equals(role) && !"EDITOR".equals(role)) {
            throw new BizException(HttpStatus.FORBIDDEN, 403, "当前角色无写入权限");
        }
    }

    public void requireSpaceOwner(long user, long space, boolean lock) {
        String role = resolveSpaceRole(user, space, lock);
        if (!"OWNER".equals(role)) throw BizException.notFound("空间不存在或仅所有者可操作");
    }

    private void lockSpacesOrdered(long user, long first, long second) {
        if (first == second) {
            access(user, first, true, true);
            return;
        }
        long lo = Math.min(first, second), hi = Math.max(first, second);
        access(user, lo, true, true);
        access(user, hi, true, true);
    }
    public List<Space> spaces(long user) {
        return db.query(
                "SELECT s.id, s.name, s.kind, s.icon, s.color, s.description, s.sort_order, "
                        + "CASE WHEN s.owner_user_id=? THEN 'OWNER' ELSE m.role END AS effective_role, "
                        + "COALESCE(u.display_name, '') AS owner_name "
                        + "FROM space s "
                        + "LEFT JOIN sys_user u ON u.id=s.owner_user_id "
                        + "LEFT JOIN space_member m ON m.space_id=s.id AND m.user_id=? AND m.deleted=0 "
                        + "  AND (m.expires_at IS NULL OR m.expires_at > UTC_TIMESTAMP(3)) "
                        + "WHERE s.deleted=0 AND s.status='ACTIVE' AND s.kind IN ('PERSONAL','SHARED','PRIVATE') "
                        + "  AND (s.owner_user_id=? OR (s.kind='SHARED' AND m.id IS NOT NULL)) "
                        + "ORDER BY s.sort_order, s.id",
                (r,i)->new Space(
                        r.getString("id"),
                        r.getString("name"),
                        r.getString("kind"),
                        r.getString("icon") == null ? "" : r.getString("icon"),
                        r.getString("color"),
                        r.getString("description") == null ? "" : r.getString("description"),
                        r.getLong("sort_order"),
                        r.getString("effective_role"),
                        r.getString("owner_name")),
                user, user, user);
    }
    @Transactional
    public String createSpace(long user, SpaceInput input) {
        long id=IdWorker.getId();
        String kind = "SHARED".equals(input.kind()) ? "SHARED" : ("PRIVATE".equals(input.kind()) ? "PRIVATE" : "PERSONAL");
        db.update("INSERT INTO space(id,owner_user_id,kind,name,description,icon,color,sort_order,created_by) VALUES (?,?,?,?,?,?,?,?,?)",
                id,user,kind,validName(input.name()),input.description()==null?"":input.description(),
                input.icon()==null?"":input.icon(),
                input.color()==null?"#6366f1":input.color(),input.sortOrder()==null?0:input.sortOrder(),user);
        if ("SHARED".equals(kind)) {
            db.update("INSERT INTO space_member(id,space_id,user_id,role,created_by,updated_by) VALUES (?,?,?,'OWNER',?,?)",
                    IdWorker.getId(), id, user, user, user);
        }
        return String.valueOf(id);
    }
    @Transactional
    public void updateSpace(long user,long space,SpaceInput input) {
        requireSpaceOwner(user,space,true);
        db.update("UPDATE space SET name=?,description=?,icon=?,color=?,sort_order=?,version=version+1 WHERE id=?",
                validName(input.name()),input.description()==null?"":input.description(),
                input.icon()==null?"":input.icon(),
                input.color()==null?"#6366f1":input.color(),input.sortOrder()==null?0:input.sortOrder(),space);
    }
    @Transactional
    public void deleteSpace(long user,long space,String confirmation) {
        requireSpaceOwner(user,space,true);
        String name=db.queryForObject("SELECT name FROM space WHERE id=?",String.class,space);
        if (!Objects.equals(name,confirmation)) throw new BizException(HttpStatus.BAD_REQUEST,400,"请输入空间名称确认删除");
        db.update("UPDATE space SET status='DELETED',deleted=id,delete_requested_at=UTC_TIMESTAMP(3),deleted_at=UTC_TIMESTAMP(3),purge_after=DATE_ADD(UTC_TIMESTAMP(3), INTERVAL ? DAY),access_version=access_version+1 WHERE id=?",
                policy.trashRetentionDays(), space);
        db.update("UPDATE share_link SET disabled_at=UTC_TIMESTAMP(3) WHERE space_id=? AND disabled_at IS NULL", space);
        db.update("UPDATE resource_share SET revoked_at=UTC_TIMESTAMP(3) WHERE space_id=? AND revoked_at IS NULL", space);
        db.update("DELETE FROM search_text_chunk WHERE space_id=?", space);
        db.update("DELETE FROM user_recent_access WHERE space_id=?", space);
        db.update("DELETE FROM user_quick_access WHERE space_id=?", space);
        for (Long nid : db.queryForList("SELECT id FROM file_node WHERE space_id=? AND deleted_at IS NULL LIMIT 5000", Long.class, space)) {
            enqueueSearchEvent("DELETE", space, nid, null);
        }
    }
    void parent(long space,long parent) {
        if (parent==0) return;
        Node n=getNode(space,parent,false);
        if (!n.nodeType().equals("FOLDER")) throw BizException.notFound("目标文件夹不存在");
        ancestors(space,parent);
    }
    public Node getNode(long space,long node,boolean deleted) {
        var rows=db.query(NODE_SELECT+"WHERE n.space_id=? AND n.id=? AND n.deleted_at IS "+(deleted?"NOT NULL":"NULL"),NODE_MAPPER,space,node);
        if(rows.isEmpty()) throw BizException.notFound("文件不存在");
        return rows.get(0);
    }
    public List<Node> ancestors(long space, long node) {
        if (node == 0) return new ArrayList<>();
        int maxDepth = policy.maxDirectoryDepth();
        List<Node> result = db.query(
                NODE_SELECT
                        + "JOIN file_node_closure fc ON fc.space_id=n.space_id AND fc.ancestor_id=n.id "
                        + "WHERE fc.space_id=? AND fc.descendant_id=? AND n.deleted_at IS NULL "
                        + "ORDER BY fc.depth DESC",
                NODE_MAPPER, space, node);
        if (result.isEmpty()) throw BizException.notFound("文件不存在");
        if (result.size() > maxDepth) {
            throw BizException.conflict("目录层级异常或超过系统深度限制(" + maxDepth + ")");
        }
        String expectedParent = "0";
        for (Node n : result) {
            if (!expectedParent.equals(n.parentId())) {
                return ancestorsIterative(space, node, maxDepth);
            }
            expectedParent = n.id();
        }
        if (!String.valueOf(node).equals(expectedParent)) {
            return ancestorsIterative(space, node, maxDepth);
        }
        return result;
    }

    private List<Node> ancestorsIterative(long space, long node, int maxDepth) {
        List<Node> result = new ArrayList<>();
        Set<Long> seen = new HashSet<>();
        while (node != 0) {
            if (!seen.add(node) || seen.size() > maxDepth) throw BizException.conflict("目录层级异常或超过系统深度限制(" + maxDepth + ")");
            Node n = getNode(space, node, false);
            result.add(n);
            node = Long.parseLong(n.parentId());
        }
        Collections.reverse(result);
        return result;
    }
    /** User-scoped ancestors: truncates at shared root so unauthorized parent folders are never exposed (T106). */
    public List<Node> ancestorsForUser(long user, long space, long node) {
        NodeAccess access = resolveNodeAccess(user, space, node, false, false);
        List<Node> full = ancestors(space, node);
        for (Node ancestor : full) requireHiddenRead(user, space, ancestor);
        if (access.sharedRootId() == null) return full;
        String rootStr = String.valueOf(access.sharedRootId());
        for (int i = 0; i < full.size(); i++) {
            if (rootStr.equals(full.get(i).id())) {
                return new ArrayList<>(full.subList(i, full.size()));
            }
        }
        throw BizException.notFound("空间不存在或无权访问");
    }
    public record BackupChoice(String name, Long existingId, Long replaceId, Long revision, boolean skip) {}

    /** Directory-local decisions are serialized with normal writers by the space/parent access lock.
     * Never infer equality from a filename, size, or an unverified client hash alone.
     */
    public void lockBackupDirectory(long user, long space, long parentId) {
        access(user, space, true, true);
        if (parentId < 0 || db.queryForList("SELECT id FROM space WHERE id=? AND kind IN ('PERSONAL','SHARED') AND deleted=0 AND status='ACTIVE' FOR UPDATE", space).isEmpty()
                || parentId > 0 && isProtectedMedia(space, parentId))
            throw BizException.notFound("备份目录不可用");
        parent(space, parentId);
        ancestors(space, parentId);
    }

    public record BackupMatch(long node, long version, String name, String mime) {}

    // 必须在目录锁内读取当前版本。普通文件不能复用实况的静图或其隐藏资源。
    public BackupMatch matchBackup(long space, long parent, String sha, long size, String kind,
                                   String videoSha, Long videoSize) {
        boolean live = "LIVE".equals(kind);
        String filter = live ? """
                JOIN live_photo_pair lp ON lp.photo_version_id=v.id
                JOIN file_node vn ON vn.id=lp.video_node_id AND vn.space_id=n.space_id
                  AND vn.deleted_at IS NULL AND vn.live_photo_owner_id=n.id
                JOIN file_version vv ON vv.id=lp.video_version_id AND vv.file_id=vn.id
                JOIN blob_object vb ON vb.id=vv.blob_id AND vb.sha256=? AND vb.size_bytes=?
                LEFT JOIN file_node pn ON pn.id=lp.poster_node_id AND pn.space_id=n.space_id
                  AND pn.deleted_at IS NULL AND pn.live_photo_owner_id=n.id
                LEFT JOIN file_version pv ON pv.id=lp.poster_version_id AND pv.file_id=pn.id
                LEFT JOIN blob_object pb ON pb.id=pv.blob_id
                WHERE (lp.poster_node_id IS NULL OR pb.id IS NOT NULL)
                """ : """
                LEFT JOIN live_photo_pair lp ON lp.photo_version_id=v.id
                LEFT JOIN media_asset_source ms ON ms.version_id=v.id AND ms.media_subtype='LIVE'
                LEFT JOIN upload_session us ON us.file_id=n.id AND us.backup_conflict='LIVE' AND us.completion_sha256=b.sha256
                WHERE lp.photo_version_id IS NULL AND ms.id IS NULL AND us.id IS NULL
                """;
        var rows = db.query("""
                SELECT n.id,v.id,n.name,v.mime_type FROM blob_object b
                JOIN file_version v ON v.blob_id=b.id
                JOIN file_node n ON n.current_version_id=v.id AND n.id=v.file_id
                """ + filter + """
                  AND n.space_id=? AND n.parent_id=? AND b.sha256=? AND b.size_bytes=?
                  AND n.node_type='FILE' AND n.hidden=FALSE AND n.deleted_at IS NULL AND n.live_photo_owner_id IS NULL
                ORDER BY n.id FOR UPDATE
                """, (rs,i) -> new BackupMatch(rs.getLong(1),rs.getLong(2),rs.getString(3),rs.getString(4)),
                live ? new Object[]{videoSha,videoSize,space,parent,sha,size} : new Object[]{space,parent,sha,size});
        for (var row : rows) {
            String type = com.wanyue.cloud.modules.drive.preview.MediaTimelineService.detectMediaType(row.name(),row.mime());
            if ((live ? "IMAGE" : kind).equals(type) && !isProtectedMedia(space,row.node())) return row;
        }
        return null;
    }

    public BackupChoice backupChoice(long user, long space, long parentId, String originalName, long size, String sha256, String conflict, boolean byContent) {
        if (byContent) {
            lockBackupDirectory(user,space,parentId);
            String kind = com.wanyue.cloud.modules.drive.preview.MediaTimelineService.detectMediaType(originalName,safeMime(originalName));
            if (kind != null && !"LIVE".equals(conflict)) {
                var hit = matchBackup(space,parentId,sha256,size,kind,null,null);
                if (hit != null) return new BackupChoice(hit.name(),hit.node(),null,null,false);
            }
        }
        resolveNodeAccess(user, space, parentId, true, true);
        parent(space, parentId);
        validName(originalName);
        String candidate = originalName;
        int dot = originalName.lastIndexOf('.');
        String stem = dot > 0 ? originalName.substring(0, dot) : originalName;
        String ext = dot > 0 ? originalName.substring(dot) : "";
        for (int i = 0; i < 10000; i++) {
            var rows = db.queryForList("SELECT n.id,n.node_type,n.hidden,n.revision,n.live_photo_owner_id,n.current_version_id,b.sha256,b.size_bytes "
                    + "FROM file_node n LEFT JOIN file_version v ON v.id=n.current_version_id LEFT JOIN blob_object b ON b.id=v.blob_id "
                    + "WHERE n.space_id=? AND n.parent_id=? AND n.active_name=? FOR UPDATE", space, parentId, candidate);
            if (rows.isEmpty()) return new BackupChoice(candidate, null, null, null, false);
            var row = rows.get(0);
            long node = ((Number) row.get("id")).longValue();
            boolean independent = "FILE".equals(row.get("node_type")) && !DirectUploadService.enabled(row.get("hidden"))
                    && row.get("live_photo_owner_id") == null && !isProtectedMedia(space, node)
                    && db.queryForList("SELECT photo_version_id FROM live_photo_pair WHERE photo_version_id=? FOR UPDATE", row.get("current_version_id")).isEmpty()
                    && (!byContent || db.queryForList("SELECT id FROM media_asset_source WHERE version_id=? AND media_subtype='LIVE' FOR UPDATE",row.get("current_version_id")).isEmpty()
                        && db.queryForList("SELECT id FROM upload_session WHERE file_id=? AND backup_conflict='LIVE' AND completion_sha256=? FOR UPDATE",node,row.get("sha256")).isEmpty());
            if (independent && !"LIVE".equals(conflict) && sha256 != null && row.get("sha256") != null
                    && row.get("size_bytes") instanceof Number n && n.longValue() == size
                    && sha256.equalsIgnoreCase(row.get("sha256").toString())) {
                resolveNodeAccess(user, space, node, true, false);
                return new BackupChoice(candidate, node, null, null, false);
            }
            if (i == 0 && "SKIP".equals(conflict)) return new BackupChoice(candidate, null, null, null, true);
            if (i == 0 && "REPLACE".equals(conflict) && independent)
                return new BackupChoice(candidate, null, node, ((Number) row.get("revision")).longValue(), false);
            // A folder, protected item or live pair is never overwritten. Reserve a distinct name.
            String suffix = " (" + (i + 1) + ")";
            int limit = 255 - suffix.length() - ext.length();
            if (limit < 1) { ext = ""; limit = 255 - suffix.length(); stem = originalName; }
            int end = Math.min(stem.length(), limit);
            if (end > 0 && Character.isHighSurrogate(stem.charAt(end - 1))) end--;
            candidate = stem.substring(0, end) + suffix + ext;
        }
        throw BizException.conflict("备份目录同名文件过多");
    }

    public void assertNameAvailable(long space, long parent, String name) {
        unique(space, parent, name, 0);
    }

    private void unique(long space,long parent,String name,long except) {
        if(db.queryForObject("SELECT COUNT(*) FROM file_node WHERE space_id=? AND parent_id=? AND name=? AND deleted_at IS NULL AND id<>?",Long.class,space,parent,name,except)>0)
            throw BizException.conflict("此目录已有同名文件或文件夹");
    }
    private void insertClosure(long space, long nodeId, long parentId) {
        db.update("INSERT IGNORE INTO file_node_closure(space_id,ancestor_id,descendant_id,depth) VALUES (?,?,?,0)", space, nodeId, nodeId);
        if (parentId > 0) {
            db.update("INSERT IGNORE INTO file_node_closure(space_id,ancestor_id,descendant_id,depth) "
                    + "SELECT ?, ancestor_id, ?, depth + 1 FROM file_node_closure WHERE space_id=? AND descendant_id=?",
                    space, nodeId, space, parentId);
        }
    }
    private void moveClosureWithinSpace(long space, long nodeId, long newParentId) {
        // 1. 删除子树节点指向子树外部旧祖先的闭包边，保留子树内部全部边
        db.update("DELETE c FROM file_node_closure c "
                + "JOIN (SELECT descendant_id FROM file_node_closure WHERE space_id=? AND ancestor_id=?) sub ON c.descendant_id=sub.descendant_id "
                + "LEFT JOIN (SELECT descendant_id FROM file_node_closure WHERE space_id=? AND ancestor_id=?) sub_anc ON c.ancestor_id=sub_anc.descendant_id "
                + "WHERE c.space_id=? AND sub_anc.descendant_id IS NULL",
                space, nodeId, space, nodeId, space);
        // 2. 若移入非根目录，挂接新父节点的所有祖先到子树所有节点
        if (newParentId > 0) {
            db.update("INSERT IGNORE INTO file_node_closure(space_id,ancestor_id,descendant_id,depth) "
                    + "SELECT ?, a.ancestor_id, d.descendant_id, a.depth + d.depth + 1 "
                    + "FROM file_node_closure a JOIN file_node_closure d ON a.space_id=? AND d.space_id=? "
                    + "WHERE a.descendant_id=? AND d.ancestor_id=?",
                    space, space, space, newParentId, nodeId);
        }
    }
    public DirectoryStats stats(long user, long space, long parent, boolean hidden) {
        return stats(user, space, parent, hidden, false);
    }
    public DirectoryStats stats(long user, long space, long parent, boolean hidden, boolean includeSubdirs) {
        NodeAccess nodeAccess = resolveNodeAccess(user, space, parent, false, false);
        parent(space, parent);
        if (parent > 0) requireHiddenRead(user, space, getNode(space, parent, false));
        if (hidden && !"PRIVATE".equals(db.queryForObject("SELECT kind FROM space WHERE id=?", String.class, space))) {
            if (!"OWNER".equals(nodeAccess.role()) || nodeAccess.sharedRootId() != null) throw BizException.notFound("无权查看隐藏项");
            requireVaultSession(user);
        }
        List<Map<String, Object>> rows;
        if (includeSubdirs) {
            if (parent == 0) {
                String sql = "SELECT node_type, name FROM file_node WHERE space_id=? AND live_photo_owner_id IS NULL AND deleted_at IS NULL"
                        + (hidden ? "" : " AND hidden=FALSE");
                rows = db.queryForList(sql, space);
            } else {
                String sql = "SELECT n.node_type, n.name FROM file_node_closure c "
                        + "JOIN file_node n ON n.id=c.descendant_id "
                        + "WHERE c.space_id=? AND c.ancestor_id=? AND c.depth > 0 AND n.live_photo_owner_id IS NULL AND n.deleted_at IS NULL"
                        + (hidden ? "" : " AND n.hidden=FALSE");
                rows = db.queryForList(sql, space, parent);
            }
        } else {
            String sql = "SELECT node_type, name FROM file_node WHERE space_id=? AND parent_id=? AND live_photo_owner_id IS NULL AND deleted_at IS NULL"
                    + (hidden ? "" : " AND hidden=FALSE");
            rows = db.queryForList(sql, space, parent);
        }
        long folders = 0, files = 0;
        Map<String, Long> categories = new LinkedHashMap<>();
        for (var row : rows) {
            if ("FOLDER".equals(row.get("node_type"))) {
                folders++;
            } else {
                files++;
                String cat = categorizeFile(String.valueOf(row.get("name")));
                categories.merge(cat, 1L, Long::sum);
            }
        }
        return new DirectoryStats(folders, files, categories);
    }
    public static String categorizeFile(String name) {
        String ext = name == null || !name.contains(".") ? "" : name.substring(name.lastIndexOf('.') + 1).toLowerCase(Locale.ROOT);
        return switch (ext) {
            case "png", "jpg", "jpeg", "gif", "webp", "svg", "bmp", "ico", "avif", "heic", "heif" -> "IMAGE";
            case "pdf" -> "PDF";
            case "mp4", "webm", "mov", "mkv", "avi", "m4v" -> "VIDEO";
            case "mp3", "wav", "ogg", "flac", "aac", "m4a" -> "AUDIO";
            case "doc", "docx" -> "WORD";
            case "xls", "xlsx", "csv" -> "EXCEL";
            case "ppt", "pptx" -> "PPT";
            case "txt", "md", "markdown", "java", "js", "ts", "tsx", "jsx", "vue", "json", "css", "scss", "html", "xml", "py", "go", "rs", "sql", "yaml", "yml", "sh", "log" -> "CODE";
            case "zip", "tar", "gz", "7z", "rar" -> "ARCHIVE";
            default -> "OTHER";
        };
    }
    public Page list(long user,long space,long parent,int page,int size,boolean folders,boolean trash,String query,String sort,boolean hidden,boolean favorites) {
        return list(user, space, parent, page, size, folders, trash, query, sort, hidden, favorites, null);
    }
    public Page list(long user,long space,long parent,int page,int size,boolean folders,boolean trash,String query,String sort,boolean hidden,boolean favorites,String category) {
        return list(user,space,parent,page,size,folders,trash,query,sort,hidden,favorites,category,null);
    }
    private static String nodeOrder(String sort, String direction) {
        String column = switch(sort == null ? "" : sort) {
            case "updated", "updatedAt" -> "n.updated_at";
            case "size" -> "size_bytes";
            default -> "n.name";
        };
        String dir = "asc".equalsIgnoreCase(direction) ? " ASC" : "desc".equalsIgnoreCase(direction) ? " DESC" : "n.name".equals(column) ? " ASC" : " DESC";
        return column + dir;
    }
    public Page list(long user,long space,long parent,int page,int size,boolean folders,boolean trash,String query,String sort,boolean hidden,boolean favorites,String category,String direction) {
        NodeAccess nodeAccess = resolveNodeAccess(user, space, parent, false, false);
        if (parent > 0) requireHiddenRead(user, space, getNode(space, parent, false));
        if (nodeAccess.sharedRootId() != null && (trash || favorites)) {
            throw BizException.notFound("空间不存在或无权访问");
        }
        page=Math.max(1,page); size=Math.max(1,Math.min(200,size));
        String where="WHERE n.live_photo_owner_id IS NULL AND n.space_id=? AND n.deleted_at IS "+(trash?"NOT NULL":"NULL");
        List<Object> args=new ArrayList<>(); args.add(space);
        if (nodeAccess.sharedRootId() != null) {
            where += " AND EXISTS(SELECT 1 FROM file_node_closure c WHERE c.space_id=n.space_id AND c.ancestor_id=? AND c.descendant_id=n.id)";
            args.add(nodeAccess.sharedRootId());
        }
        if(!trash && (query==null || query.isBlank()) && !favorites) { parent(space,parent); where+=" AND n.parent_id=?"; args.add(parent); }
        if(folders) where+=" AND n.node_type='FOLDER'";
        if (hidden && !"PRIVATE".equals(db.queryForObject("SELECT kind FROM space WHERE id=?", String.class, space))) {
            if (!"OWNER".equals(nodeAccess.role()) || nodeAccess.sharedRootId() != null) throw BizException.notFound("无权查看隐藏项");
            requireVaultSession(user);
        }
        if(!hidden) {
            where+=" AND n.hidden=FALSE";
            if ((query != null && !query.isBlank()) || favorites) {
                where+=" AND NOT EXISTS(SELECT 1 FROM file_node_closure c JOIN file_node a ON a.id=c.ancestor_id AND a.space_id=c.space_id WHERE c.space_id=n.space_id AND c.descendant_id=n.id AND a.hidden=TRUE)";
            }
        }
        if(query!=null && !query.isBlank()) { where+=" AND LOCATE(LOWER(?),LOWER(n.name))>0"; args.add(query); }
        if(favorites) {
            where+=" AND EXISTS(SELECT 1 FROM file_favorite f WHERE f.file_id=n.id AND f.user_id=?)";
            args.add(user);
            // Favorites are a cross-directory collection; do not leak a hidden ancestor or a trashed branch.
            where+=" AND NOT EXISTS(SELECT 1 FROM file_node_closure c JOIN file_node a ON a.id=c.ancestor_id AND a.space_id=c.space_id WHERE c.space_id=n.space_id AND c.descendant_id=n.id AND (a.hidden=TRUE OR a.deleted_at IS NOT NULL))";
        }
        String normalizedCategory = category == null || category.isBlank() ? null : category.trim().toUpperCase(Locale.ROOT);
        if (normalizedCategory != null) {
            where += " AND n.node_type='FILE'";
        }
        String order=nodeOrder(sort,direction);
        if (normalizedCategory != null) {
            List<Node> allFiles = db.query(NODE_SELECT + where + " ORDER BY " + order + ",n.id", NODE_MAPPER, args.toArray());
            List<Node> filtered = allFiles.stream().filter(n -> normalizedCategory.equals(categorizeFile(n.name()))).toList();
            long total = filtered.size();
            int from = (int)Math.min((long)(page - 1) * size, filtered.size());
            int to = Math.min(from + size, filtered.size());
            return new Page(filtered.subList(from, to), total, page, size);
        }
        long total=db.queryForObject("SELECT COUNT(*) FROM file_node n "+where,Long.class,args.toArray());
        args.add(size); args.add((long)(page-1)*size);
        String groupOrder = favorites || trash ? "" : "n.node_type DESC,";
        return new Page(db.query(NODE_SELECT+where+" ORDER BY "+groupOrder+order+",n.id LIMIT ? OFFSET ?",NODE_MAPPER,args.toArray()),total,page,size);
    }
    /** Global personal collection, never includes protected or inaccessible spaces/nodes. */
    public Page favorites(long user,int page,int size,String query,String sort,String direction) {
        page=Math.max(1,page);size=Math.max(1,Math.min(200,size));
        String where="WHERE n.live_photo_owner_id IS NULL AND n.deleted_at IS NULL AND n.hidden=FALSE "
                +"AND EXISTS(SELECT 1 FROM file_favorite f WHERE f.file_id=n.id AND f.user_id=?) "
                +"AND EXISTS(SELECT 1 FROM space s WHERE s.id=n.space_id AND s.deleted=0 AND s.status='ACTIVE' AND s.kind IN ('PERSONAL','SHARED') "
                +"AND (s.owner_user_id=? OR (s.kind='SHARED' AND EXISTS(SELECT 1 FROM space_member sm WHERE sm.space_id=s.id AND sm.user_id=? AND sm.deleted=0 AND sm.role IS NOT NULL AND (sm.expires_at IS NULL OR sm.expires_at>UTC_TIMESTAMP(3)))))) "
                +"AND NOT EXISTS(SELECT 1 FROM file_node_closure c JOIN file_node a ON a.id=c.ancestor_id AND a.space_id=c.space_id WHERE c.space_id=n.space_id AND c.descendant_id=n.id AND (a.hidden=TRUE OR a.deleted_at IS NOT NULL))";
        List<Object> args=new ArrayList<>(List.of(user,user,user));
        if(query!=null&&!query.isBlank()){where+=" AND LOCATE(LOWER(?),LOWER(n.name))>0";args.add(query);}
        long total=db.queryForObject("SELECT COUNT(*) FROM file_node n "+where,Long.class,args.toArray());
        args.add(size);args.add((long)(page-1)*size);
        return new Page(db.query(NODE_SELECT+where+" ORDER BY "+nodeOrder(sort,direction)+",n.id LIMIT ? OFFSET ?",NODE_MAPPER,args.toArray()),total,page,size);
    }
    @Transactional
    public Node folder(long user,long space,NodeInput input) {
        resolveNodeAccess(user, space, input.parentId(), true, true); parent(space,input.parentId()); validName(input.name()); unique(space,input.parentId(),input.name(),0);
        if(ancestors(space,input.parentId()).size()>=policy.maxDirectoryDepth()) throw BizException.conflict("目录不能超过系统深度限制");
        boolean inheritHidden = input.parentId() > 0 && isProtectedMedia(space, input.parentId())
                && !"PRIVATE".equals(db.queryForObject("SELECT kind FROM space WHERE id=?", String.class, space));
        long id=IdWorker.getId();
        db.update("INSERT INTO file_node(id,space_id,parent_id,node_type,name,hidden,created_by) VALUES (?,?,?,'FOLDER',?,?,?)",id,space,input.parentId(),input.name(),inheritHidden,user);
        insertClosure(space, id, input.parentId());
        return getNode(space,id,false);
    }
    public void enqueueSearchEvent(String eventType, long spaceId, long nodeId, Long versionId) {
        db.update(
                "INSERT INTO search_outbox(id, event_type, space_id, node_id, version_id, status) VALUES (?, ?, ?, ?, ?, 'PENDING')",
                IdWorker.getId(), eventType, spaceId, nodeId, versionId);
    }

    /** Components are immutable descendants: permissions and lifecycle follow the photo. */
    @Transactional
    public void adoptLivePhotoComponent(long user, long space, long photoId, long componentId) {
        if (photoId == componentId) throw BizException.conflict("实况资源不能引用照片自身");
        resolveNodeAccess(user, space, photoId, true, true);
        resolveNodeAccess(user, space, componentId, true, true);
        var rows = db.queryForList("SELECT live_photo_owner_id FROM file_node WHERE id=? FOR UPDATE", componentId);
        Object owner = rows.get(0).get("live_photo_owner_id");
        if (owner != null && ((Number) owner).longValue() != photoId) throw BizException.conflict("此资源已属于其他实况照片");
        if (owner != null) return;
        var uses = db.queryForList("SELECT p.photo_version_id FROM live_photo_pair p JOIN file_version v ON v.id=p.photo_version_id WHERE (p.video_node_id=? OR p.poster_node_id=?) AND v.file_id<>?", componentId, componentId, photoId);
        if (!uses.isEmpty()) throw BizException.conflict("此资源被其他实况照片使用");
        if (!db.queryForList("SELECT p.photo_version_id FROM live_photo_pair p JOIN file_version v ON v.id=p.photo_version_id WHERE v.file_id=?", componentId).isEmpty())
            throw BizException.conflict("实况照片不能作为另一张照片的配套资源");
        db.update("UPDATE file_node n JOIN file_node p ON p.id=? SET n.parent_id=p.id,n.live_photo_owner_id=p.id,n.hidden=p.hidden,n.name=CONCAT('__live_',n.id,'_',RIGHT(n.name,200)),n.revision=n.revision+1 WHERE n.id=? AND n.space_id=?", photoId, componentId, space);
        moveClosureWithinSpace(space, componentId, photoId);
        db.update("DELETE FROM file_favorite WHERE file_id=?", componentId);
        db.update("DELETE FROM user_quick_access WHERE node_id=?", componentId);
        enqueueSearchEvent("DELETE", space, componentId, null);
    }

    public void requireIndependentNode(long id) {
        var rows = db.queryForList("SELECT live_photo_owner_id FROM file_node WHERE id=?", id);
        if (!rows.isEmpty() && rows.get(0).get("live_photo_owner_id") != null)
            throw BizException.conflict("请对完整实况照片进行操作");
    }

    @Transactional
    public Node change(long user,long space,long id,ChangeInput input) {
        requireIndependentNode(id);
        access(user,space,true); Node n=getNode(space,id,false); requireHiddenRead(user, space, n); parent(space,input.parentId()); validName(input.name());
        if (input.parentId() > 0) {
            requireHiddenRead(user, space, getNode(space, input.parentId(), false));
        }
        List<Node> path=ancestors(space,input.parentId());
        if(path.stream().anyMatch(a->a.id().equals(n.id()))) throw BizException.conflict("不能将目录移动到自身或子目录");
        boolean parentChanged = !n.parentId().equals(String.valueOf(input.parentId()));
        if(parentChanged && path.size()+subtreeDepth(space,id)>policy.maxDirectoryDepth()) throw BizException.conflict("移动后目录超过系统深度限制");
        unique(space,input.parentId(),input.name(),id);
        boolean targetProtected = input.parentId() > 0 && isProtectedMedia(space, input.parentId())
                && !"PRIVATE".equals(db.queryForObject("SELECT kind FROM space WHERE id=?", String.class, space));
        if(db.update("UPDATE file_node SET name=?,parent_id=?,hidden=CASE WHEN ? THEN TRUE ELSE hidden END,revision=revision+1,updated_at=UTC_TIMESTAMP(3) WHERE id=? AND revision=?",input.name(),input.parentId(),targetProtected,id,input.revision())!=1)
            throw BizException.conflict("文件已被修改，请刷新重试");
        if (parentChanged) {
            moveClosureWithinSpace(space, id, input.parentId());
        }
        if (targetProtected) {
            // 移入隐藏目录时，级联隐藏整个子树后代并清理所有后代的分享、收藏与搜索索引
            List<Long> affectedIds = db.queryForList(
                    "SELECT c.descendant_id FROM file_node_closure c JOIN file_node n ON n.id=c.descendant_id "
                            + "WHERE c.space_id=? AND c.ancestor_id=? AND n.deleted_at IS NULL",
                    Long.class, space, id);
            for (long cid : affectedIds) {
                db.update("UPDATE file_node SET hidden=TRUE WHERE id=?", cid);
                db.update("DELETE FROM search_text_chunk WHERE node_id=?", cid);
                db.update("DELETE FROM file_favorite WHERE file_id=?", cid);
                db.update("DELETE FROM user_quick_access WHERE node_id=?", cid);
                db.update("DELETE FROM user_recent_access WHERE node_id=?", cid);
                db.update("UPDATE share_link SET disabled_at=UTC_TIMESTAMP(3) WHERE space_id=? AND node_id=? AND disabled_at IS NULL", space, cid);
                db.update("UPDATE resource_share SET revoked_at=UTC_TIMESTAMP(3) WHERE space_id=? AND node_id=? AND revoked_at IS NULL", space, cid);
                enqueueSearchEvent("DELETE", space, cid, null);
            }
        } else {
            enqueueSearchEvent("UPSERT", space, id, null);
        }
        return getNode(space,id,false);
    }
    @Transactional
    public Node transfer(long user, long sourceSpace, long id, TransferInput input) {
        requireIndependentNode(id);
        long targetSpace = input.targetSpaceId();
        long targetParent = input.targetParentId();
        lockSpacesOrdered(user, sourceSpace, targetSpace);
        Node source = getNode(sourceSpace, id, false);
        parent(targetSpace, targetParent);
        List<Node> targetAncestors = ancestors(targetSpace, targetParent);
        String sourceKind = db.queryForObject("SELECT kind FROM space WHERE id=?", String.class, sourceSpace);
        String targetKind = sourceSpace == targetSpace ? sourceKind : db.queryForObject("SELECT kind FROM space WHERE id=?", String.class, targetSpace);
        boolean exportPrivate = sourceSpace != targetSpace && "PRIVATE".equals(sourceKind) && !"PRIVATE".equals(targetKind);
        String privacy = input.privacyMode() == null ? "PRESERVE" : input.privacyMode();
        if (exportPrivate && "PRESERVE".equals(privacy)) throw BizException.conflict("移出私密空间必须明确选择隐藏或普通");
        if (!exportPrivate && !"PRESERVE".equals(privacy)) throw BizException.conflict("仅移出私密空间时可设置目标可见性");
        boolean hideExport = exportPrivate && "HIDDEN".equals(privacy);
        boolean normalExport = exportPrivate && "NORMAL".equals(privacy);
        if (hideExport && (!"PERSONAL".equals(targetKind) || !"OWNER".equals(resolveSpaceRole(user, targetSpace, false))))
            throw BizException.conflict("隐藏文件只能移入本人普通个人空间");
        if (exportPrivate) requireVaultSession(user);
        requireHiddenRead(user, sourceSpace, source);
        if (targetAncestors.stream().anyMatch(Node::hidden) && !"PRIVATE".equals(targetKind))
            throw BizException.conflict("请先选择非隐藏目标目录");
        if (sourceSpace != targetSpace && "SHARED".equals(targetKind)) {
            Long hiddenCount = db.queryForObject("SELECT COUNT(*) FROM file_node_closure c JOIN file_node n ON n.id=c.descendant_id WHERE c.space_id=? AND c.ancestor_id=? AND n.deleted_at IS NULL AND n.hidden=TRUE", Long.class, sourceSpace, id);
            if (hiddenCount != null && hiddenCount > 0) throw BizException.conflict("含隐藏项的目录不能直接转入共享空间");
        }
        if (sourceSpace == targetSpace && targetAncestors.stream().anyMatch(a -> a.id().equals(source.id()))) {
            throw BizException.conflict("不能将目录移动到自身或子目录");
        }
        int depth = subtreeDepth(sourceSpace, id);
        if (targetAncestors.size() + depth > policy.maxDirectoryDepth()) {
            throw BizException.conflict("目标目录层级超过系统深度限制");
        }
        if ("MOVE".equals(input.mode())) {
            if (source.revision() != input.revision()) {
                throw BizException.conflict("文件已被修改，请刷新重试");
            }
            if (sourceSpace == targetSpace) {
                return change(user, sourceSpace, id, new ChangeInput(source.name(), targetParent, input.revision()));
            }
            // 跨空间移出共享空间仅允许 OWNER 或 MANAGER，防止普通协作者搬空所有者文件
            if ("SHARED".equals(sourceKind)) {
                String srcRole = resolveSpaceRole(user, sourceSpace, false);
                if (!"OWNER".equals(srcRole) && !"MANAGER".equals(srcRole)) {
                    throw new BizException(HttpStatus.FORBIDDEN, 403, "仅空间所有者或管理员可将文件移出共享空间");
                }
            }
            // 禁止跨空间移动含回收站子节点的目录，避免源空间回收站子节点失去父级永久无法恢复
            Long trashedChildren = db.queryForObject(
                    "SELECT COUNT(*) FROM file_node_closure c JOIN file_node n ON n.id=c.descendant_id "
                            + "WHERE c.space_id=? AND c.ancestor_id=? AND n.deleted_at IS NOT NULL",
                    Long.class, sourceSpace, id);
            if (trashedChildren != null && trashedChildren > 0) {
                throw BizException.conflict("该目录包含回收站中的子项，请先清理或恢复后再跨空间移动");
            }
            if (spaceOwnerId(sourceSpace) != spaceOwnerId(targetSpace)) {
                Long moveBytes = db.queryForObject(
                        "SELECT COALESCE(SUM(b.size_bytes), 0) FROM file_node_closure c "
                                + "JOIN file_node n ON n.id=c.descendant_id "
                                + "JOIN file_version v ON v.file_id=n.id "
                                + "JOIN blob_object b ON b.id=v.blob_id "
                                + "WHERE c.space_id=? AND c.ancestor_id=? AND n.deleted_at IS NULL",
                        Long.class, sourceSpace, id);
                checkQuotaForSpace(targetSpace, moveBytes == null ? 0L : moveBytes);
            }
            unique(targetSpace, targetParent, source.name(), 0);
            List<Map<String, Object>> subtreeRows = db.queryForList(
                    "SELECT c.descendant_id, n.live_photo_owner_id FROM file_node_closure c JOIN file_node n ON n.id=c.descendant_id "
                            + "WHERE c.space_id=? AND c.ancestor_id=? AND n.deleted_at IS NULL ORDER BY c.depth ASC",
                    sourceSpace, id);
            // 先把子树内部闭包边复制到目标空间，再清理源空间旧闭包边，最后挂载目标祖先
            db.update("INSERT IGNORE INTO file_node_closure(space_id,ancestor_id,descendant_id,depth) "
                    + "SELECT ?, c.ancestor_id, c.descendant_id, c.depth FROM file_node_closure c "
                    + "JOIN file_node_closure a ON a.space_id=? AND a.ancestor_id=? AND a.descendant_id=c.ancestor_id "
                    + "JOIN file_node_closure d ON d.space_id=? AND d.ancestor_id=? AND d.descendant_id=c.descendant_id "
                    + "JOIN file_node n ON n.id=c.descendant_id AND n.deleted_at IS NULL "
                    + "WHERE c.space_id=?",
                    targetSpace, sourceSpace, id, sourceSpace, id, sourceSpace);
            for (var subRow : subtreeRows) {
                long nodeId = ((Number) subRow.get("descendant_id")).longValue();
                db.update("DELETE FROM file_node_closure WHERE space_id=? AND (ancestor_id=? OR descendant_id=?)",
                        sourceSpace, nodeId, nodeId);
                db.update("UPDATE file_node SET space_id=?, updated_at=UTC_TIMESTAMP(3) WHERE id=?", targetSpace, nodeId);
                db.update("DELETE FROM user_quick_access WHERE node_id=?", nodeId);
                db.update("DELETE FROM user_recent_access WHERE node_id=?", nodeId);
                db.update("UPDATE share_link SET disabled_at=UTC_TIMESTAMP(3) WHERE space_id=? AND node_id=? AND disabled_at IS NULL", sourceSpace, nodeId);
                db.update("UPDATE resource_share SET revoked_at=UTC_TIMESTAMP(3) WHERE space_id=? AND node_id=? AND revoked_at IS NULL", sourceSpace, nodeId);
                if (hideExport || "PRIVATE".equals(targetKind)) {
                    db.update("DELETE FROM file_favorite WHERE file_id=?", nodeId);
                    db.update("DELETE FROM search_text_chunk WHERE node_id=?", nodeId);
                }
                if (hideExport) db.update("UPDATE file_node SET hidden=TRUE WHERE id=?", nodeId);
            }
            db.update("UPDATE file_node SET parent_id=?, revision=revision+1, updated_at=UTC_TIMESTAMP(3) WHERE id=?",
                    targetParent, id);
            if (targetParent > 0) {
                db.update("INSERT IGNORE INTO file_node_closure(space_id,ancestor_id,descendant_id,depth) "
                        + "SELECT ?, a.ancestor_id, d.descendant_id, a.depth + d.depth + 1 "
                        + "FROM file_node_closure a JOIN file_node_closure d ON a.space_id=? AND d.space_id=? "
                        + "WHERE a.descendant_id=? AND d.ancestor_id=?",
                        targetSpace, targetSpace, targetSpace, targetParent, id);
            }
            if (normalExport) db.update("UPDATE file_node SET hidden=FALSE WHERE space_id=? AND (id=? OR live_photo_owner_id=?)", targetSpace, id, id);
            for (var subRow : subtreeRows) {
                if (subRow.get("live_photo_owner_id") != null) continue;
                long nodeId = ((Number) subRow.get("descendant_id")).longValue();
                enqueueSearchEvent(hideExport || "PRIVATE".equals(targetKind) ? "DELETE" : "UPSERT", targetSpace, nodeId, null);
            }
            return getNode(targetSpace, id, false);
        }
        // COPY 模式：深拷贝子树节点并复用不可变物理对象（blob_object）
        Long copyBytes = db.queryForObject(
                "SELECT COALESCE(SUM(b.size_bytes), 0) FROM file_node_closure c "
                        + "JOIN file_node n ON n.id=c.descendant_id "
                        + "JOIN file_version v ON v.file_id=n.id "
                        + "JOIN blob_object b ON b.id=v.blob_id "
                        + "WHERE c.space_id=? AND c.ancestor_id=? AND n.deleted_at IS NULL",
                Long.class, sourceSpace, id);
        checkQuotaForSpace(targetSpace, copyBytes == null ? 0L : copyBytes);
        unique(targetSpace, targetParent, source.name(), 0);
        long copiedRootId = copySubtree(user, sourceSpace, targetSpace, id, targetParent, hideExport, normalExport, "PRIVATE".equals(targetKind));
        return getNode(targetSpace, copiedRootId, false);
    }

    /**
     * 公开分享一键转存：将来源空间内已校验在分享范围内的可见子树深拷贝到目标用户的指定空间与目录，
     * 严格校验目标写权限、目录深度、名称唯一性与目标用户存储配额，且过滤所有隐藏节点。
     */
    @Transactional
    public Node copySubtreeFromPublicShare(
            long targetUser,
            long sourceSpace,
            long sourceRootId,
            long targetSpace,
            long targetParentId) {
        resolveNodeAccess(targetUser, targetSpace, targetParentId, true, true);
        parent(targetSpace, targetParentId);
        Node source = getNode(sourceSpace, sourceRootId, false);
        if (source.hidden()) {
            throw BizException.notFound("分享内容不存在或不可转存");
        }
        List<Node> targetAncestors = ancestors(targetSpace, targetParentId);
        int depth = subtreeDepth(sourceSpace, sourceRootId);
        if (targetAncestors.size() + depth > policy.maxDirectoryDepth()) {
            throw BizException.conflict("目标目录层级超过系统深度限制");
        }
        Long totalBytes = db.queryForObject(
                "SELECT COALESCE(SUM(b.size_bytes), 0) "
                        + "FROM file_node_closure c "
                        + "JOIN file_node n ON n.id=c.descendant_id "
                        + "LEFT JOIN file_version v ON v.id=n.current_version_id "
                        + "LEFT JOIN blob_object b ON b.id=v.blob_id "
                        + "WHERE c.space_id=? AND c.ancestor_id=? AND n.deleted_at IS NULL AND n.hidden=FALSE",
                Long.class, sourceSpace, sourceRootId);
        checkQuotaForSpace(targetSpace, totalBytes == null ? 0L : totalBytes);
        unique(targetSpace, targetParentId, source.name(), 0);

        var subtreeRows = db.queryForList(
                "SELECT n.id, n.parent_id, n.node_type, n.name, n.current_version_id, n.live_photo_owner_id, c.depth "
                        + "FROM file_node_closure c JOIN file_node n ON n.id=c.descendant_id "
                        + "WHERE c.space_id=? AND c.ancestor_id=? AND n.deleted_at IS NULL AND n.hidden=FALSE "
                        + "ORDER BY c.depth ASC, n.id ASC",
                sourceSpace, sourceRootId);
        Map<Long, Long> idMap = new HashMap<>();
        Map<Long, Long> versionMap = new HashMap<>();
        for (var row : subtreeRows) {
            long oldId = ((Number) row.get("id")).longValue();
            long oldParent = ((Number) row.get("parent_id")).longValue();
            Long mappedParent = oldId == sourceRootId ? targetParentId : idMap.get(oldParent);
            if (mappedParent == null) {
                // 父级为隐藏目录时，跳过其子项，严禁泄露隐藏子树
                continue;
            }
            long newId = IdWorker.getId();
            idMap.put(oldId, newId);

            String nodeType = String.valueOf(row.get("node_type"));
            String name = String.valueOf(row.get("name"));
            Long newVersionId = null;

            if ("FILE".equals(nodeType) && row.get("current_version_id") != null) {
                long oldVerId = ((Number) row.get("current_version_id")).longValue();
                var ver = db.queryForMap("SELECT blob_id, mime_type FROM file_version WHERE id=?", oldVerId);
                long reusedBlobId = ((Number) ver.get("blob_id")).longValue();
                lockBlobForReuse(reusedBlobId);
                newVersionId = IdWorker.getId();
                versionMap.put(oldVerId, newVersionId);
                db.update(
                        "INSERT INTO file_version(id,file_id,blob_id,version_number,mime_type,created_by) VALUES (?,?,?,1,?,?)",
                        newVersionId, newId, reusedBlobId, ver.get("mime_type"), targetUser);
            }
            db.update(
                    "INSERT INTO file_node(id,space_id,parent_id,node_type,name,current_version_id,hidden,created_by) VALUES (?,?,?,?,?,?,FALSE,?)",
                    newId, targetSpace, mappedParent, nodeType, name, newVersionId, targetUser);
            insertClosure(targetSpace, newId, mappedParent);
            copyComponentOwner(row, idMap, newId);
            if (row.get("live_photo_owner_id") == null) enqueueSearchEvent("UPSERT", targetSpace, newId, null);
        }
        copyLivePhotoPairs(targetUser, idMap, versionMap);
        return getNode(targetSpace, idMap.get(sourceRootId), false);
    }
    private long copySubtree(long user, long sourceSpace, long targetSpace, long sourceId, long targetParentId, boolean hideExport, boolean normalExport, boolean privateTarget) {
        var subtreeRows = db.queryForList(
                "SELECT n.id, n.parent_id, n.node_type, n.name, n.hidden, n.current_version_id, n.live_photo_owner_id, c.depth "
                        + "FROM file_node_closure c JOIN file_node n ON n.id=c.descendant_id "
                        + "WHERE c.space_id=? AND c.ancestor_id=? AND n.deleted_at IS NULL ORDER BY c.depth ASC, n.id ASC",
                sourceSpace, sourceId);
        Map<Long, Long> idMap = new HashMap<>();
        Map<Long, Long> versionMap = new HashMap<>();
        for (var row : subtreeRows) {
            long oldId = ((Number) row.get("id")).longValue();
            long oldParent = ((Number) row.get("parent_id")).longValue();
            long newId = IdWorker.getId();
            long newParent = oldId == sourceId ? targetParentId : idMap.get(oldParent);
            idMap.put(oldId, newId);

            String nodeType = String.valueOf(row.get("node_type"));
            String name = String.valueOf(row.get("name"));
            boolean hidden = hideExport || Boolean.TRUE.equals(row.get("hidden")) || (row.get("hidden") instanceof Number number && number.intValue() != 0);
            if (normalExport && (oldId == sourceId || (row.get("live_photo_owner_id") instanceof Number owner && owner.longValue() == sourceId))) hidden = false;
            Long newVersionId = null;

            if ("FILE".equals(nodeType) && row.get("current_version_id") != null) {
                long oldVerId = ((Number) row.get("current_version_id")).longValue();
                var ver = db.queryForMap("SELECT blob_id, mime_type FROM file_version WHERE id=?", oldVerId);
                long reusedBlobId = ((Number) ver.get("blob_id")).longValue();
                lockBlobForReuse(reusedBlobId);
                newVersionId = IdWorker.getId();
                versionMap.put(oldVerId, newVersionId);
                db.update("INSERT INTO file_version(id,file_id,blob_id,version_number,mime_type,created_by) VALUES (?,?,?,1,?,?)",
                        newVersionId, newId, reusedBlobId, ver.get("mime_type"), user);
            }
            db.update("INSERT INTO file_node(id,space_id,parent_id,node_type,name,current_version_id,hidden,created_by) VALUES (?,?,?,?,?,?,?,?)",
                    newId, targetSpace, newParent, nodeType, name, newVersionId, hidden, user);
            insertClosure(targetSpace, newId, newParent);
            copyComponentOwner(row, idMap, newId);
            if (!hidden && !privateTarget && row.get("live_photo_owner_id") == null) enqueueSearchEvent("UPSERT", targetSpace, newId, null);
        }
        copyLivePhotoPairs(user, idMap, versionMap);
        return idMap.get(sourceId);
    }
    private void copyComponentOwner(Map<String, Object> row, Map<Long, Long> ids, long newId) {
        Object owner = row.get("live_photo_owner_id");
        if (owner != null && ids.containsKey(((Number) owner).longValue()))
            db.update("UPDATE file_node SET live_photo_owner_id=? WHERE id=?", ids.get(((Number) owner).longValue()), newId);
    }

    private Long copyPinnedVersion(long user, Map<Long, Long> ids, Map<Long, Long> versions, long node, long version) {
        if (!ids.containsKey(node)) throw BizException.conflict("实况配套资源不完整，无法复制");
        if (versions.containsKey(version)) return versions.get(version);
        var source = db.queryForMap("SELECT blob_id,mime_type FROM file_version WHERE id=? AND file_id=?", version, node);
        long copied = IdWorker.getId();
        int number = db.queryForObject("SELECT COALESCE(MAX(version_number),0)+1 FROM file_version WHERE file_id=?", Integer.class, ids.get(node));
        db.update("INSERT INTO file_version(id,file_id,blob_id,version_number,mime_type,created_by) VALUES (?,?,?,?,?,?)", copied, ids.get(node), source.get("blob_id"), number, source.get("mime_type"), user);
        versions.put(version, copied);
        return copied;
    }

    private void copyLivePhotoPairs(long user, Map<Long, Long> ids, Map<Long, Long> versions) {
        for (long oldVersion : new ArrayList<>(versions.keySet())) {
            for (var pair : db.queryForList("SELECT video_node_id,video_version_id,poster_node_id,poster_version_id FROM live_photo_pair WHERE photo_version_id=?", oldVersion)) {
                long video = ((Number) pair.get("video_node_id")).longValue();
                long videoVersion = ((Number) pair.get("video_version_id")).longValue();
                Long poster = pair.get("poster_node_id") == null ? null : ((Number) pair.get("poster_node_id")).longValue();
                Long copiedPoster = poster == null ? null : copyPinnedVersion(user, ids, versions, poster, ((Number) pair.get("poster_version_id")).longValue());
                db.update("INSERT INTO live_photo_pair(photo_version_id,video_node_id,video_version_id,poster_node_id,poster_version_id) VALUES (?,?,?,?,?)", versions.get(oldVersion), ids.get(video), copyPinnedVersion(user, ids, versions, video, videoVersion), poster == null ? null : ids.get(poster), copiedPoster);
            }
        }
    }

    private int subtreeDepth(long space,long id) {
        return db.queryForObject("WITH RECURSIVE tree AS (SELECT id,1 depth FROM file_node WHERE id=? AND space_id=? UNION ALL SELECT n.id,t.depth+1 FROM file_node n JOIN tree t ON n.parent_id=t.id WHERE n.space_id=? AND n.deleted_at IS NULL AND t.depth<257) SELECT COALESCE(MAX(depth),1) FROM tree",Integer.class,id,space,space);
    }
    @Transactional
    public void trash(long user,long space,long id,long revision) {
        requireIndependentNode(id);
        access(user,space,true); Node n=getNode(space,id,false); requireHiddenRead(user, space, n);
        if(n.revision()!=revision) throw BizException.conflict("文件已被修改，请刷新重试");
        // A recursive result is materialized before changing the tree, preserving earlier trash batches.
        var ids=db.queryForList("WITH RECURSIVE tree AS (SELECT id FROM file_node WHERE id=? AND space_id=? AND deleted_at IS NULL UNION ALL SELECT n.id FROM file_node n JOIN tree t ON n.parent_id=t.id WHERE n.space_id=? AND n.deleted_at IS NULL) SELECT id FROM tree",Long.class,id,space,space);
        // 子树包含任意隐藏节点时，必须为空间 OWNER 且已解锁 Vault
        Long hiddenInSubtree = db.queryForObject(
                "WITH RECURSIVE tree AS (SELECT id, hidden FROM file_node WHERE id=? AND space_id=? AND deleted_at IS NULL "
                        + "UNION ALL SELECT n.id, n.hidden FROM file_node n JOIN tree t ON n.parent_id=t.id WHERE n.space_id=? AND n.deleted_at IS NULL) "
                        + "SELECT COUNT(*) FROM tree WHERE hidden=TRUE",
                Long.class, id, space, space);
        if (hiddenInSubtree != null && hiddenInSubtree > 0) {
            if (!"OWNER".equals(resolveSpaceRole(user, space, false))) {
                throw new BizException(HttpStatus.FORBIDDEN, 403, "目录包含所有者隐藏文件，无权删除");
            }
            if (!"PRIVATE".equals(db.queryForObject("SELECT kind FROM space WHERE id=?", String.class, space))) {
                requireVaultSession(user);
            }
        }
        for(long child:ids) {
            db.update("UPDATE file_node SET deleted_at=UTC_TIMESTAMP(3),deleted_batch=?,revision=revision+1 WHERE id=?",id,child);
            db.update("UPDATE share_link SET disabled_at=UTC_TIMESTAMP(3) WHERE space_id=? AND node_id=? AND disabled_at IS NULL", space, child);
            db.update("UPDATE resource_share SET revoked_at=UTC_TIMESTAMP(3) WHERE space_id=? AND node_id=? AND revoked_at IS NULL", space, child);
            db.update("DELETE FROM user_quick_access WHERE node_id=?", child);
            db.update("DELETE FROM user_recent_access WHERE node_id=?", child);
        }
        db.update("DELETE f FROM file_favorite f JOIN file_node n ON n.id=f.file_id WHERE n.space_id=? AND n.deleted_at IS NOT NULL",space);
        for (long targetId : ids) {
            enqueueSearchEvent("DELETE", space, targetId, null);
        }
    }
    @Transactional
    public void restore(long user,long space,long id) {
        requireIndependentNode(id);
        access(user,space,true); Node n=getNode(space,id,true); requireHiddenRead(user, space, n);
        long batch=db.queryForObject("SELECT deleted_batch FROM file_node WHERE id=?",Long.class,id);
        if(batch!=id) throw BizException.conflict("请先恢复被删除的上级文件夹");
        long parentId = Long.parseLong(n.parentId());
        parent(space, parentId);
        int maxDepth = policy.maxDirectoryDepth();
        List<Node> parentAncestors = ancestors(space, parentId);
        Integer batchDepth = db.queryForObject(
                "WITH RECURSIVE tree AS (SELECT id, 1 depth FROM file_node WHERE id=? AND space_id=? "
                        + "UNION ALL SELECT c.id, t.depth+1 FROM file_node c JOIN tree t ON c.parent_id=t.id WHERE c.space_id=? AND c.deleted_batch=? AND t.depth<257) "
                        + "SELECT COALESCE(MAX(depth),1) FROM tree",
                Integer.class, id, space, space, id);
        if (parentAncestors.size() + (batchDepth == null ? 1 : batchDepth) > maxDepth) {
            throw BizException.conflict("恢复后目录层级超过系统深度限制");
        }
        var nodes=db.query("SELECT id,parent_id,name FROM file_node WHERE space_id=? AND deleted_batch=? AND deleted_at IS NOT NULL",(r,i)->new String[]{r.getString(1),r.getString(2),r.getString(3)},space,id);
        for(var item:nodes) unique(space,Long.parseLong(item[1]),item[2],Long.parseLong(item[0]));
        db.update("UPDATE file_node SET deleted_at=NULL,deleted_batch=0,revision=revision+1,updated_at=UTC_TIMESTAMP(3) WHERE space_id=? AND deleted_batch=?",space,id);
        for (var item : nodes) {
            enqueueSearchEvent("UPSERT", space, Long.parseLong(item[0]), null);
        }
    }
    private void purgeNodeMetadata(long space, long targetId) {
        List<Long> versionIds = db.queryForList("SELECT id FROM file_version WHERE file_id=?", Long.class, targetId);
        db.update("DELETE FROM file_node_closure WHERE space_id=? AND (ancestor_id=? OR descendant_id=?)", space, targetId, targetId);
        db.update("DELETE FROM search_text_chunk WHERE node_id=?", targetId);
        db.update("DELETE FROM user_quick_access WHERE node_id=?", targetId);
        db.update("DELETE FROM user_recent_access WHERE node_id=?", targetId);
        db.update("DELETE FROM file_favorite WHERE file_id=?", targetId);
        db.update("DELETE FROM user_file_progress WHERE node_id=?", targetId);
        db.update("DELETE FROM live_photo_pair WHERE photo_version_id IN (SELECT id FROM file_version WHERE file_id=?) OR video_node_id=? OR poster_node_id=?", targetId, targetId, targetId);
        db.update("DELETE FROM preview_asset WHERE file_id=?", targetId);
        db.update("DELETE FROM media_metadata WHERE node_id=?", targetId);
        db.update("DELETE FROM file_version WHERE file_id=?", targetId);
        cancelVideoStreamingAfterCommit(versionIds);
    }

    @Transactional
    public int purgeTrashNode(long user, long space, long id) {
        requireIndependentNode(id);
        String role = resolveSpaceRole(user, space, true);
        if (!"OWNER".equals(role) && !"MANAGER".equals(role) && !"EDITOR".equals(role)) {
            throw new BizException(HttpStatus.FORBIDDEN, 403, "没有该空间的写权限");
        }
        Node target = getNode(space, id, true);
        if (target.hidden()) {
            requireHiddenRead(user, space, target);
        }
        // 按 deleted_batch 精确收集当前批次节点，避免误删同目录下独立删除的其他批次子文件
        var ids = db.queryForList(
                "SELECT id FROM file_node WHERE space_id=? AND deleted_at IS NOT NULL AND (id=? OR deleted_batch=?)",
                Long.class, space, id, id);
        Long hiddenCount = db.queryForObject(
                "SELECT COUNT(*) FROM file_node WHERE space_id=? AND deleted_at IS NOT NULL AND (id=? OR deleted_batch=?) AND hidden=TRUE",
                Long.class, space, id, id);
        if (hiddenCount != null && hiddenCount > 0) {
            if (!"OWNER".equals(role)) {
                throw new BizException(HttpStatus.FORBIDDEN, 403, "该记录包含所有者隐藏文件，无权彻底删除");
            }
            if (!"PRIVATE".equals(db.queryForObject("SELECT kind FROM space WHERE id=?", String.class, space))) {
                requireVaultSession(user);
            }
        }
        int removed = 0;
        for (long targetId : ids) {
            purgeNodeMetadata(space, targetId);
            removed += db.update("DELETE FROM file_node WHERE id=? AND space_id=? AND deleted_at IS NOT NULL", targetId, space);
        }
        return removed;
    }
    @Transactional
    public int emptyTrash(long user, long space) {
        String role = resolveSpaceRole(user, space, true);
        if (!"OWNER".equals(role) && !"MANAGER".equals(role) && !"EDITOR".equals(role)) {
            throw new BizException(HttpStatus.FORBIDDEN, 403, "没有该空间的写权限");
        }
        boolean canPurgeHidden = "OWNER".equals(role) && hasValidVaultSession(user);
        // 未解锁隐藏保护时，连带跳过任何包含 hidden=TRUE 成员的整个 deleted_batch，防止删掉父目录留下死锁隐藏孤儿
        var ids = canPurgeHidden
                ? db.queryForList("SELECT id FROM file_node WHERE space_id=? AND deleted_at IS NOT NULL", Long.class, space)
                : db.queryForList(
                        "SELECT id FROM file_node n WHERE n.space_id=? AND n.deleted_at IS NOT NULL AND n.hidden=FALSE "
                                + "AND NOT EXISTS(SELECT 1 FROM file_node h WHERE h.space_id=n.space_id AND h.deleted_at IS NOT NULL AND h.hidden=TRUE "
                                + "  AND h.deleted_batch<>0 AND (h.deleted_batch=n.deleted_batch OR h.deleted_batch=n.id)) "
                                + "AND NOT EXISTS(SELECT 1 FROM file_node_closure c JOIN file_node h ON h.id=c.descendant_id WHERE c.space_id=n.space_id AND c.ancestor_id=n.id AND h.deleted_at IS NOT NULL AND h.hidden=TRUE)",
                        Long.class, space);
        int removed = 0;
        for (long targetId : ids) {
            purgeNodeMetadata(space, targetId);
            removed += db.update("DELETE FROM file_node WHERE id=? AND space_id=? AND deleted_at IS NOT NULL", targetId, space);
        }
        return removed;
    }
    public Node upload(long user,long space,long parent,String name,String mime,InputStream input,long length,Long replace,Long expectedRevision) throws IOException {
        return upload(user, space, parent, name, mime, input, length, replace, expectedRevision, null, null);
    }
    public Node upload(long user,long space,long parent,String name,String mime,InputStream input,long length,Long replace,Long expectedRevision,String expectedSha256) throws IOException {
        return upload(user, space, parent, name, mime, input, length, replace, expectedRevision, expectedSha256, null);
    }
    /** Pre-validates without locking space, streams blob outside DB transactions, then commits atomically inside a short transaction. */
    public Node upload(long user,long space,long parent,String name,String mime,InputStream input,long length,Long replace,Long expectedRevision,String expectedSha256,Long targetProfileId) throws IOException {
        resolveNodeAccess(user, space, parent, true, false); parent(space,parent); validName(name); checkUploadPolicy(name, length); checkQuotaForSpace(space, length);
        long id=replace==null?IdWorker.getId():replace;
        if(replace==null) unique(space,parent,name,0);
        else {
            requireIndependentNode(id);
            Node current=getNode(space,id,false);
            if(!current.nodeType().equals("FILE") || expectedRevision==null || current.revision()!=expectedRevision) throw BizException.conflict("文件版本已变更");
        }
        var prepared = prepareUpload(input, length, expectedSha256, targetProfileId);
        if (txTemplate != null) {
            return txTemplate.execute(status -> commitPreparedUpload(user, space, parent, name, mime, replace, expectedRevision, prepared));
        }
        return commitPreparedUpload(user, space, parent, name, mime, replace, expectedRevision, prepared);
    }

    public record PreparedUpload(long profileId, com.wanyue.cloud.modules.drive.storage.StorageProvider.StoredObject blob, boolean retainOnFailure) {
        public PreparedUpload(long profileId, com.wanyue.cloud.modules.drive.storage.StorageProvider.StoredObject blob) { this(profileId, blob, false); }
    }

    /** File I/O deliberately has no transaction; callers commit metadata separately. */
    public PreparedUpload prepareUpload(InputStream input, long length, String expectedSha256, Long targetProfileId) throws IOException {
        long profileId = targetProfileId != null ? targetProfileId : storageRouter.resolveProfileIdForUsage(
                com.wanyue.cloud.modules.drive.storage.StorageRouterService.USAGE_USER_FILES);
        long maxBytes = Math.min(length, policy.uploadMaxFileBytes());
        var blob = storageRouter.write(profileId, input, maxBytes);
        if(blob.size()!=length) { storageRouter.delete(profileId, blob.key()); throw new IOException("文件长度不一致"); }
        if(expectedSha256 != null && !expectedSha256.isBlank() && !blob.sha256().equalsIgnoreCase(expectedSha256.strip())) {
            storageRouter.delete(profileId, blob.key());
            throw BizException.conflict("文件 SHA-256 校验失败，内容可能已损坏");
        }
        return new PreparedUpload(profileId, blob);
    }

    public void discardPreparedUpload(PreparedUpload prepared) throws IOException {
        storageRouter.delete(prepared.profileId(), prepared.blob().key());
    }

    @Transactional(rollbackFor = Exception.class)
    public Node commitPreparedUpload(long user, long space, long parent, String name, String mime,
                                    Long replace, Long expectedRevision, PreparedUpload prepared) {
        return commitPreparedUpload(user, space, parent, name, mime, replace, expectedRevision, prepared, null);
    }

    @Transactional(rollbackFor = Exception.class)
    public Node commitPreparedUpload(long user, long space, long parent, String name, String mime,
                                    Long replace, Long expectedRevision, PreparedUpload prepared, Long excludeUploadSessionId) {
        long profileId = prepared.profileId();
        var blob = prepared.blob();
        final long committedProfileId = profileId;
        TransactionSynchronizationManager.registerSynchronization(new TransactionSynchronization() {
            @Override public void afterCompletion(int status) {
                if(status!=STATUS_COMMITTED && !prepared.retainOnFailure()) try { storageRouter.delete(committedProfileId, blob.key()); } catch(IOException e) { /* Orphan scan can retry. */ }
            }
        });
        // Revalidate permissions, name, revision and quota after potentially slow storage I/O.
        resolveNodeAccess(user, space, parent, true, true); parent(space,parent); validName(name);
        checkUploadPolicy(name, blob.size()); checkQuotaForSpace(space, blob.size(), excludeUploadSessionId);
        long id=replace==null?IdWorker.getId():replace;
        if(replace==null) unique(space,parent,name,0);
        else {
            requireIndependentNode(id);
            Node current=getNode(space,id,false);
            if(!current.nodeType().equals("FILE") || expectedRevision==null || current.revision()!=expectedRevision) throw BizException.conflict("文件版本已变更");
        }
        long blobId=IdWorker.getId(),version=IdWorker.getId();
        db.update("INSERT INTO blob_object(id,storage_profile_id,storage_key,size_bytes,sha256) VALUES (?,?,?,?,?)",blobId,profileId,blob.key(),blob.size(),blob.sha256());
        int number=db.queryForObject("SELECT COALESCE(MAX(version_number),0)+1 FROM file_version WHERE file_id=?",Integer.class,id);
        db.update("INSERT INTO file_version(id,file_id,blob_id,version_number,mime_type,created_by) VALUES (?,?,?,?,?,?)",version,id,blobId,number,safeMime(name),user);
        boolean inheritHidden = parent > 0 && isProtectedMedia(space, parent)
                && !"PRIVATE".equals(db.queryForObject("SELECT kind FROM space WHERE id=?", String.class, space));
        if(replace==null) {
            db.update("INSERT INTO file_node(id,space_id,parent_id,node_type,name,current_version_id,hidden,created_by) VALUES (?,?,?,'FILE',?,?,?,?)",id,space,parent,name,version,inheritHidden,user);
            insertClosure(space, id, parent);
        } else {
            db.update("UPDATE file_node SET current_version_id=?,revision=revision+1,updated_at=UTC_TIMESTAMP(3) WHERE id=?",version,id);
        }
        pruneVersionsForFile(spaceOwnerId(space), id, version);
        if (!inheritHidden) enqueueSearchEvent("UPSERT", space, id, version);
        warmImageAfterCommit(space, id, version, name, blob.size());
        return getNode(space,id,false);
    }

    /**
     * 用户作用域 SHA-256 秒传查找：严格限定在当前用户已有可读权限的未删除节点范围内，
     * 严禁跨用户匹配，杜绝通过哈希碰撞探测他人文件存在性的隐私泄露。
     */
    public Optional<Long> findUserReadableBlobBySha256(long user, String expectedSha256, long expectedSize) {
        if (expectedSha256 == null || expectedSha256.isBlank() || expectedSize < 0) return Optional.empty();
        String normalized = expectedSha256.strip().toLowerCase(Locale.ROOT);
        var candidates = db.queryForList(
                "SELECT b.id blob_id, n.space_id, n.id node_id "
                        + "FROM blob_object b "
                        + "JOIN file_version v ON v.blob_id=b.id "
                        + "JOIN file_node n ON n.current_version_id=v.id AND n.deleted_at IS NULL "
                        + "JOIN space s ON s.id=n.space_id AND s.deleted=0 AND s.status='ACTIVE' "
                        + "LEFT JOIN space_member sm ON sm.space_id=s.id AND sm.user_id=? AND sm.deleted=0 AND (sm.expires_at IS NULL OR sm.expires_at>UTC_TIMESTAMP(3)) "
                        + "WHERE b.sha256=? AND b.size_bytes=? "
                        + "AND (s.owner_user_id=? OR sm.id IS NOT NULL) "
                        + "LIMIT 10",
                user, normalized, expectedSize, user);
        for (var row : candidates) {
            long sid = ((Number) row.get("space_id")).longValue();
            long nid = ((Number) row.get("node_id")).longValue();
            try {
                resolveNodeAccess(user, sid, nid, false, false);
                return Optional.of(((Number) row.get("blob_id")).longValue());
            } catch (BizException ignored) {
                // 无权或未解锁私密空间则跳过
            }
        }
        return Optional.empty();
    }

    /** 命中用户级秒传后，直接复用已有物理 blob 创建新文件节点与版本，跳过分片传输。 */
    @Transactional
    public Node instantCreateFromBlob(long user, long space, long parent, String name, long blobId, long length) {
        resolveNodeAccess(user, space, parent, true, true);
        parent(space, parent);
        validName(name);
        checkUploadPolicy(name, length);
        checkQuotaForSpace(space, length);
        unique(space, parent, name, 0);
        lockBlobForReuse(blobId);

        boolean inheritHidden = parent > 0 && isProtectedMedia(space, parent)
                && !"PRIVATE".equals(db.queryForObject("SELECT kind FROM space WHERE id=?", String.class, space));
        long id = IdWorker.getId();
        long version = IdWorker.getId();
        db.update("INSERT INTO file_version(id,file_id,blob_id,version_number,mime_type,created_by) VALUES (?,?,?,1,?,?)",
                version, id, blobId, safeMime(name), user);
        db.update("INSERT INTO file_node(id,space_id,parent_id,node_type,name,current_version_id,hidden,created_by) VALUES (?,?,?,'FILE',?,?,?,?)",
                id, space, parent, name, version, inheritHidden, user);
        insertClosure(space, id, parent);
        if (!inheritHidden) enqueueSearchEvent("UPSERT", space, id, version);
        warmImageAfterCommit(space, id, version, name, length);
        return getNode(space, id, false);
    }
    private void warmImageAfterCommit(long space, long node, long version, String name, long size) {
        if (imageThumbnails == null || size <= 0 || size > 64L * 1024 * 1024
                || !"image/jpeg".equals(safeMime(name)) || !TransactionSynchronizationManager.isSynchronizationActive()) return;
        TransactionSynchronizationManager.registerSynchronization(new TransactionSynchronization() {
            @Override public void afterCommit() {
                imageThumbnails.warmImage(version, () -> {
                    // Do not materialize protected or deleted media in speculative background jobs.
                    var current = db.queryForObject("SELECT COUNT(*) FROM file_node WHERE id=? AND space_id=? AND deleted_at IS NULL AND current_version_id=?", Long.class, node, space, version);
                    if (current == null || current == 0 || isProtectedMedia(space, node))
                        throw BizException.notFound("预览资源已变更");
                    return materializeMediaSource(loadMediaSourceByVersion(name, node, version));
                }, size > 512L * 1024);
            }
        });
    }

    public int getSystemMaxVersions() {
        var rows = db.queryForList("SELECT policy_value FROM sys_policy WHERE policy_key='max_file_versions'");
        if (rows.isEmpty()) return 20;
        try { return Math.max(1, Math.min(200, Integer.parseInt(String.valueOf(rows.get(0).get("policy_value"))))); }
        catch (Exception e) { return 20; }
    }
    public int getEffectiveMaxVersions(long user) {
        int sysMax = getSystemMaxVersions();
        var rows = db.queryForList("SELECT max_versions FROM user_version_policy WHERE user_id=?", user);
        if (rows.isEmpty()) return Math.min(10, sysMax);
        int userMax = ((Number) rows.get(0).get("max_versions")).intValue();
        return Math.max(1, Math.min(sysMax, userMax));
    }
    private void pruneVersionsForFile(long user, long fileId, long keepVersionId) {
        int limit = getEffectiveMaxVersions(user);
        List<Long> allIds = db.queryForList(
                "SELECT id FROM file_version WHERE file_id=? ORDER BY version_number DESC", Long.class, fileId);
        if (allIds.size() <= limit) return;
        List<Long> pruned = new ArrayList<>();
        Set<Long> candidateComponents = new LinkedHashSet<>();
        for (int i = limit; i < allIds.size(); i++) {
            long vid = allIds.get(i);
            if (vid != keepVersionId) {
                for (var pair : db.queryForList(
                        "SELECT video_node_id, poster_node_id FROM live_photo_pair WHERE photo_version_id=?", vid)) {
                    if (pair.get("video_node_id") != null) candidateComponents.add(((Number) pair.get("video_node_id")).longValue());
                    if (pair.get("poster_node_id") != null) candidateComponents.add(((Number) pair.get("poster_node_id")).longValue());
                }
                db.update("DELETE FROM preview_asset WHERE version_id=?", vid);
                db.update("DELETE FROM live_photo_pair WHERE photo_version_id=?", vid);
                db.update("DELETE FROM file_version WHERE id=?", vid);
                pruned.add(vid);
            }
        }
        if (!candidateComponents.isEmpty()) {
            var spaceRows = db.queryForList("SELECT space_id FROM file_node WHERE id=?", fileId);
            if (!spaceRows.isEmpty()) {
                long spaceId = ((Number) spaceRows.get(0).get("space_id")).longValue();
                for (long compId : candidateComponents) {
                    Long refs = db.queryForObject(
                            "SELECT COUNT(*) FROM live_photo_pair WHERE video_node_id=? OR poster_node_id=?",
                            Long.class, compId, compId);
                    if (refs == null || refs == 0) {
                        Long owned = db.queryForObject(
                                "SELECT COUNT(*) FROM file_node WHERE id=? AND space_id=? AND live_photo_owner_id=?",
                                Long.class, compId, spaceId, fileId);
                        if (owned != null && owned > 0) {
                            purgeNodeMetadata(spaceId, compId);
                            db.update("DELETE FROM file_node WHERE id=? AND space_id=? AND live_photo_owner_id=?", compId, spaceId, fileId);
                        }
                    }
                }
            }
        }
        cancelVideoStreamingAfterCommit(pruned);
    }
    public static String safeMime(String name) {
        String extension=name.toLowerCase(Locale.ROOT).replaceFirst("^.*\\.","");
        return switch(extension) {
            case "heic"->"image/heic"; case "heif"->"image/heif"; case "png"->"image/png"; case "jpg","jpeg"->"image/jpeg"; case "gif"->"image/gif"; case "webp"->"image/webp";
            case "pdf"->"application/pdf"; case "txt","md","java","js","ts","json","css","xml","csv","py","log","yaml","yml","html","svg"->"text/plain";
            case "mp3"->"audio/mpeg"; case "wav"->"audio/wav"; case "ogg"->"audio/ogg"; case "mp4","m4v"->"video/mp4"; case "webm"->"video/webm";
            case "mov"->"video/quicktime"; case "mkv"->"video/x-matroska"; case "avi"->"video/x-msvideo"; case "ogv"->"video/ogg";
            default->"application/octet-stream";
        };
    }
    public static String originalExtension(String name, String mime) {
        return switch (mime == null ? "" : mime.toLowerCase(Locale.ROOT)) {
            case "image/heic" -> "heic";
            case "image/heif" -> "heif";
            case "image/jpeg" -> "jpg";
            case "video/quicktime" -> "mov";
            case "video/mp4" -> "mp4";
            default -> {
                String extension=name.replaceFirst("^.*\\.", "");
                yield extension.matches("[A-Za-z0-9]{1,16}") ? extension : "bin";
            }
        };
    }
    private record BlobMeta(long profileId, String storageKey, long size, String mimeType, String sha256) {}

    private Content loadContentByVersion(String fileName, long id, long versionId) {
        return materializeMediaSource(loadMediaSourceByVersion(fileName, id, versionId));
    }

    private MediaSource loadMediaSourceByVersion(String fileName, long id, long versionId) {
        // 先只查询元数据并立即释放 JDBC 连接，避免在 RowMapper 持有连接期间嵌套查库或执行 S3 远程下载导致连接池死锁。
        var rows = db.query(
                "SELECT b.storage_profile_id,b.storage_key,b.size_bytes,v.mime_type,b.sha256 FROM file_version v JOIN blob_object b ON b.id=v.blob_id WHERE v.id=? AND v.file_id=?",
                (r, i) -> new BlobMeta(r.getLong(1), r.getString(2), r.getLong(3), r.getString(4), r.getString(5)),
                versionId, id);
        if (rows.isEmpty()) throw BizException.notFound("文件内容不存在");
        BlobMeta meta = rows.get(0);
        return new MediaSource(versionId, meta.profileId(), meta.storageKey(), meta.size(), fileName, meta.mimeType(), meta.sha256());
    }

    /** 超过物化上限的远端文件直接读取，Range 请求从目标偏移开始，避免先下载整份。 */
    public org.springframework.core.io.Resource downloadResource(MediaSource source) {
        if (!storageRouter.bypassCache(source)) {
            return new org.springframework.core.io.FileSystemResource(materializeMediaSource(source).path());
        }
        return new org.springframework.core.io.AbstractResource() {
            @Override public String getDescription() { return "remote version " + source.versionId(); }
            @Override public String getFilename() { return source.name(); }
            @Override public long contentLength() { return source.size(); }
            @Override public java.io.InputStream getInputStream() {
                return new java.io.InputStream() {
                    private long offset;
                    private java.io.InputStream current;
                    private java.io.InputStream stream() throws java.io.IOException {
                        if (current == null) current = offset >= source.size() ? java.io.InputStream.nullInputStream()
                                : storageRouter.openRange(source, offset, source.size() - 1);
                        return current;
                    }
                    @Override public long skip(long n) throws java.io.IOException {
                        if (current != null) return current.skip(n);
                        long count = Math.min(Math.max(0L, n), source.size() - offset);
                        offset += count;
                        return count;
                    }
                    @Override public int read() throws java.io.IOException { return stream().read(); }
                    @Override public int read(byte[] b, int off, int len) throws java.io.IOException { return stream().read(b, off, len); }
                    @Override public void close() throws java.io.IOException { if (current != null) current.close(); }
                };
            }
        };
    }

    public Content materializeMediaSource(MediaSource source) {
        java.nio.file.Path path = storageRouter.resolveReadablePath(source.profileId(), source.storageKey());
        if (!java.nio.file.Files.isRegularFile(path)) throw BizException.notFound("文件内容不存在");
        return new Content(path, source.size(), source.name(), source.mimeType(), source.etag());
    }

    /** Privacy follows ancestors as well as the node itself. */
    public boolean isProtectedMedia(long space, long id) {
        Long count = db.queryForObject("SELECT COUNT(*) FROM file_node n JOIN space s ON s.id=n.space_id "
                + "WHERE n.space_id=? AND n.id=? AND n.deleted_at IS NULL AND (s.kind='PRIVATE' OR n.hidden=TRUE OR EXISTS "
                + "(SELECT 1 FROM file_node_closure c JOIN file_node a ON a.id=c.ancestor_id AND a.space_id=c.space_id "
                + "WHERE c.space_id=n.space_id AND c.descendant_id=n.id AND a.hidden=TRUE))", Long.class, space, id);
        return count != null && count > 0;
    }

    /** Bind a ticket to a server-side private session ID, never expose its secret token. */
    public Long mediaTicketSession(long user, long space, long id) {
        if (!isProtectedMedia(space, id)) return null;
        String token = com.wanyue.cloud.modules.drive.personal.PrivateTokenFilter.currentToken();
        if (token == null || token.isBlank()) throw new BizException(HttpStatus.LOCKED, 423, "私密媒体已锁定");
        String kind = db.queryForObject("SELECT kind FROM space WHERE id=?", String.class, space);
        long scope = "PRIVATE".equals(kind) ? space : 0;
        var rows = db.queryForList("SELECT p.id FROM private_space_session p JOIN space s ON s.id=? AND s.owner_user_id=p.user_id "
                + "WHERE p.user_id=? AND p.space_id IN (0, ?) AND p.token_hash=? AND p.revoked_at IS NULL AND p.expires_at>UTC_TIMESTAMP(3)", space, user, scope,
                com.wanyue.cloud.modules.drive.sharelink.ShareLinkService.sha256Hex(token));
        if (rows.isEmpty()) throw new BizException(HttpStatus.LOCKED, 423, "私密媒体会话已失效");
        return ((Number)rows.get(0).get("id")).longValue();
    }

    /** Validate every Range/HLS request without extending the private idle deadline. */
    public void validateMediaTicket(long user, long space, long id, Long sessionId) {
        requireActiveUser(user);
        boolean protectedMedia = isProtectedMedia(space, id);
        if (!protectedMedia && sessionId == null) {
            resolveNodeAccess(user, space, id, false, false);
            return;
        }
        if (sessionId == null) throw new BizException(HttpStatus.LOCKED, 423, "私密媒体需要重新授权");
        String kind = db.queryForObject("SELECT kind FROM space WHERE id=?", String.class, space);
        long scope = "PRIVATE".equals(kind) ? space : 0;
        Long count = db.queryForObject("SELECT COUNT(*) FROM private_space_session p JOIN space s ON s.id=? AND s.owner_user_id=p.user_id AND s.deleted=0 AND s.status='ACTIVE' "
                + "WHERE p.id=? AND p.user_id=? AND p.space_id IN (0, ?) AND p.revoked_at IS NULL AND p.expires_at>UTC_TIMESTAMP(3)", Long.class, space, sessionId, user, scope);
        if (count == null || count == 0) throw new BizException(HttpStatus.LOCKED, 423, "私密媒体会话已失效");
    }

    public void requireHiddenRead(long user, long space, Node node) {
        if (!node.hidden() && !isProtectedMedia(space, Long.parseLong(node.id()))) return;
        if ("PRIVATE".equals(db.queryForObject("SELECT kind FROM space WHERE id=?", String.class, space))) return;
        requireSpaceOwner(user, space, false);
        requireVaultSession(user);
    }

    public MediaSource mediaSource(long user, long space, long id, Long versionId) {
        resolveNodeAccess(user, space, id, false, false);
        Node n = getNode(space, id, false);
        requireHiddenRead(user, space, n);
        ancestors(space, id);
        if (!"FILE".equals(n.nodeType())) throw BizException.notFound("文件不存在");
        return loadMediaSourceByVersion(n.name(), id, versionId == null ? Long.parseLong(n.currentVersionId()) : versionId);
    }

    public MediaSource mediaSourceByVerifiedTicket(long space, long id, long versionId) {
        Node n = getNode(space, id, false);
        ancestors(space, id);
        if (!"FILE".equals(n.nodeType())) throw BizException.notFound("文件不存在");
        return loadMediaSourceByVersion(n.name(), id, versionId);
    }

    public Content content(long user,long space,long id,Long versionId) {
        resolveNodeAccess(user, space, id, false, false); Node n=getNode(space,id,false); requireHiddenRead(user, space, n); ancestors(space,id);
        if(!n.nodeType().equals("FILE")) throw BizException.notFound("文件不存在");
        long version=versionId==null?Long.parseLong(n.currentVersionId()):versionId;
        return loadContentByVersion(n.name(), id, version);
    }
    /** 仅限已验签的短期媒体流票据调用：跳过请求头鉴权与私密空间会话头，直接读取已授权文件版本。 */
    public Content contentByVerifiedTicket(long space, long id, long versionId) {
        Node n = getNode(space, id, false);
        ancestors(space, id);
        if (!n.nodeType().equals("FILE")) throw BizException.notFound("文件不存在");
        return loadContentByVersion(n.name(), id, versionId);
    }

    /** Caller has already verified a public share or authenticated access to the photo. */
    public Content completeContentByVerifiedTicket(long space, long id, long versionId) {
        Content photo = contentByVerifiedTicket(space, id, versionId);
        var pairs = db.queryForList("SELECT video_node_id,video_version_id FROM live_photo_pair WHERE photo_version_id=?", versionId);
        if (pairs.isEmpty()) return photo;
        var pair = pairs.get(0);
        long videoId = ((Number) pair.get("video_node_id")).longValue();
        var owned = db.queryForList("SELECT id FROM file_node WHERE id=? AND space_id=? AND live_photo_owner_id=? AND deleted_at IS NULL", videoId, space, id);
        if (owned.isEmpty()) throw BizException.conflict("实况配套资源尚未归属到照片，无法完整下载");
        Content video = contentByVerifiedTicket(space, videoId, ((Number) pair.get("video_version_id")).longValue());
        var root = java.nio.file.Path.of(previewRoot, "live-exports").toAbsolutePath().normalize();
        var target = root.resolve(versionId + ".zip");
        try {
            java.nio.file.Files.createDirectories(root);
            if (!java.nio.file.Files.isRegularFile(target)) {
                var temporary = java.nio.file.Files.createTempFile(root, versionId + "-", ".tmp");
                try {
                    try (var zip = new java.util.zip.ZipOutputStream(java.nio.file.Files.newOutputStream(temporary))) {
                        for (var item : List.of(photo, video)) {
                            String extension = originalExtension(item.name(),item.mimeType());
                            zip.putNextEntry(new java.util.zip.ZipEntry((item == photo ? "photo." : "paired.") + extension));
                            java.nio.file.Files.copy(item.path(), zip);
                            zip.closeEntry();
                        }
                    }
                    java.nio.file.Files.move(temporary, target, java.nio.file.StandardCopyOption.REPLACE_EXISTING);
                } finally { java.nio.file.Files.deleteIfExists(temporary); }
            }
            return new Content(target, java.nio.file.Files.size(target), photo.name().replaceFirst("\\.[^.]+$", "") + ".zip", "application/zip");
        } catch (IOException error) { throw BizException.conflict("实况原件打包失败，请重试"); }
    }
    public TextChunk readTextChunk(long user, long space, long id, Long versionId, long offset, int limit) throws IOException {
        Content c = content(user, space, id, versionId);
        long safeOffset = Math.max(0L, offset);
        int safeLimit = Math.max(1024, Math.min(512 * 1024, limit));
        if (safeOffset >= c.size()) {
            return new TextChunk("", safeOffset, 0, c.size(), false, false);
        }
        int toRead = (int) Math.min(safeLimit, c.size() - safeOffset);
        byte[] buf = new byte[toRead];
        int totalRead = 0;
        try (var channel = java.nio.file.Files.newByteChannel(c.path(), java.nio.file.StandardOpenOption.READ)) {
            channel.position(safeOffset);
            var bb = java.nio.ByteBuffer.wrap(buf);
            while (bb.hasRemaining()) {
                int n = channel.read(bb);
                if (n < 0) break;
                totalRead += n;
            }
        }
        for (int i = 0; i < Math.min(totalRead, 4096); i++) {
            if (buf[i] == 0) {
                return new TextChunk("", safeOffset, 0, c.size(), false, true);
            }
        }
        int validLen = totalRead;
        if (safeOffset + totalRead < c.size() && totalRead > 0) {
            validLen = trimIncompleteUtf8Tail(buf, totalRead);
        }
        String text = new String(buf, 0, validLen, java.nio.charset.StandardCharsets.UTF_8);
        boolean hasMore = safeOffset + validLen < c.size();
        return new TextChunk(text, safeOffset, validLen, c.size(), hasMore, false);
    }
    private static int trimIncompleteUtf8Tail(byte[] buf, int len) {
        int i = len - 1;
        int minStart = Math.max(0, len - 4);
        while (i >= minStart && (buf[i] & 0xC0) == 0x80) {
            i--;
        }
        if (i < minStart) return len;
        int lead = buf[i] & 0xFF;
        int expected;
        if ((lead & 0x80) == 0) expected = 1;
        else if ((lead & 0xE0) == 0xC0) expected = 2;
        else if ((lead & 0xF0) == 0xE0) expected = 3;
        else if ((lead & 0xF8) == 0xF0) expected = 4;
        else return len;
        return (len - i < expected) ? i : len;
    }
    public List<Version> versions(long user,long space,long id) {
        resolveNodeAccess(user, space, id, false, false); requireHiddenRead(user, space, getNode(space,id,false));
        return db.query("SELECT v.*,b.size_bytes,COALESCE(u.display_name,'') created_by_name FROM file_version v "
                        + "JOIN blob_object b ON b.id=v.blob_id LEFT JOIN sys_user u ON u.id=v.created_by "
                        + "WHERE v.file_id=? ORDER BY v.version_number DESC",
                (r,i)->new Version(r.getString("id"),r.getInt("version_number"),r.getLong("size_bytes"),
                        r.getString("mime_type"),
                        r.getObject("created_at",java.time.LocalDateTime.class).toInstant(java.time.ZoneOffset.UTC).toString(),
                        r.getString("created_by_name")),id);
    }
    @Transactional
    public Node restoreVersion(long user,long space,long id,long version,long revision) {
        requireIndependentNode(id);
        access(user,space,true); Node n=getNode(space,id,false); requireHiddenRead(user, space, n);
        if(n.revision()!=revision) throw BizException.conflict("文件版本已变更");
        var rows=db.queryForList(
                "SELECT v.blob_id, v.mime_type, b.size_bytes FROM file_version v JOIN blob_object b ON b.id=v.blob_id WHERE v.id=? AND v.file_id=?",
                version, id);
        if(rows.isEmpty()) throw BizException.notFound("版本不存在");
        long reusedBlobId = ((Number) rows.get(0).get("blob_id")).longValue();
        lockBlobForReuse(reusedBlobId);
        // 恢复历史版本复用当前文件已有的物理 blob，不产生新物理占用，避免满配额时无法通过恢复版本自救
        long next=IdWorker.getId();
        int number=db.queryForObject("SELECT MAX(version_number)+1 FROM file_version WHERE file_id=?",Integer.class,id);
        db.update("INSERT INTO file_version(id,file_id,blob_id,mime_type,version_number,created_by) VALUES (?,?,?,?,?,?)",next,id,reusedBlobId,rows.get(0).get("mime_type"),number,user);
        db.update("INSERT INTO live_photo_pair(photo_version_id,video_node_id,video_version_id,poster_node_id,poster_version_id) SELECT ?,video_node_id,video_version_id,poster_node_id,poster_version_id FROM live_photo_pair WHERE photo_version_id=?", next, version);
        db.update("UPDATE file_node SET current_version_id=?,revision=revision+1,updated_at=UTC_TIMESTAMP(3) WHERE id=?",next,id);
        pruneVersionsForFile(spaceOwnerId(space), id, next);
        enqueueSearchEvent("UPSERT", space, id, null);
        return getNode(space,id,false);
    }
    @Transactional
    public void setHidden(long user, long space, long id, boolean enabled) {
        requireIndependentNode(id);
        if (!enabled) requireVaultSession(user); // 取消私密只能在已解锁的私密设置中进行
        String role = resolveSpaceRole(user, space, true);
        if (!"OWNER".equals(role)) {
            throw new BizException(HttpStatus.FORBIDDEN, 403, "仅空间所有者可修改文件私密状态");
        }
        getNode(space, id, false);
        db.update("UPDATE file_node SET hidden=?, revision=revision+1, updated_at=UTC_TIMESTAMP(3) WHERE space_id=? AND id=? AND deleted_at IS NULL",
                enabled ? 1 : 0, space, id);
        db.update("UPDATE file_node SET hidden=? WHERE live_photo_owner_id=? AND space_id=?", enabled ? 1 : 0, id, space);
        if (enabled) {
            // Explicitly protect every descendant; independent child flags are not reset by unhiding the root.
            List<Long> protectedIds = db.queryForList("SELECT descendant_id FROM file_node_closure WHERE space_id=? AND ancestor_id=?", Long.class, space, id);
            for (long child : protectedIds) {
                if (child != id) db.update("UPDATE file_node SET hidden=TRUE, revision=revision+1 WHERE space_id=? AND id=? AND deleted_at IS NULL", space, child);
                db.update("DELETE FROM file_favorite WHERE file_id=?", child);
                db.update("DELETE FROM user_quick_access WHERE node_id=?", child);
                db.update("DELETE FROM user_recent_access WHERE node_id=?", child);
                db.update("DELETE FROM search_text_chunk WHERE node_id=?", child);
                db.update("UPDATE share_link SET disabled_at=UTC_TIMESTAMP(3) WHERE space_id=? AND node_id=? AND disabled_at IS NULL", space, child);
                db.update("UPDATE resource_share SET revoked_at=UTC_TIMESTAMP(3) WHERE space_id=? AND node_id=? AND revoked_at IS NULL", space, child);
                enqueueSearchEvent("DELETE", space, child, null);
            }
            db.update("DELETE FROM file_favorite WHERE file_id=?", id);
            db.update("DELETE FROM user_quick_access WHERE node_id=?", id);
            db.update("UPDATE share_link SET disabled_at=UTC_TIMESTAMP(3) WHERE space_id=? AND node_id=? AND disabled_at IS NULL", space, id);
            db.update("UPDATE resource_share SET revoked_at=UTC_TIMESTAMP(3) WHERE space_id=? AND node_id=? AND revoked_at IS NULL", space, id);
            enqueueSearchEvent("DELETE", space, id, null);
        } else {
            enqueueSearchEvent("UPSERT", space, id, null);
        }
    }

    @Transactional
    public void favorite(long user,long space,long id,boolean enabled) {
        requireIndependentNode(id);
        access(user,space,true); Node n=getNode(space,id,false);
        if(n.hidden() || isProtectedMedia(space, id)) throw BizException.conflict("私密文件不能收藏");
        if(enabled) db.update("INSERT IGNORE INTO file_favorite(user_id,file_id) VALUES (?,?)",user,id);
        else db.update("DELETE FROM file_favorite WHERE user_id=? AND file_id=?",user,id);
    }
}
