package com.wanyue.cloud.modules.ops;

import com.wanyue.cloud.modules.drive.storage.StorageRouterService;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;
import org.springframework.transaction.support.TransactionTemplate;

import java.sql.Connection;
import java.util.*;

/**
 * 存储对象孤儿扫描与延迟回收服务。
 * 仅回收无任何 file_version 引用的孤儿 blob_object，绝不误删有效引用内容；支持 LOCAL / DB / S3 全存储类型。
 */
@Service
public class StorageGcService {
    private static final Logger log = LoggerFactory.getLogger(StorageGcService.class);

    private final JdbcTemplate db;
    private final StorageRouterService storageRouter;
    private final SystemPolicyService policy;
    private final TransactionTemplate txTemplate;

    public StorageGcService(
            JdbcTemplate db,
            StorageRouterService storageRouter,
            SystemPolicyService policy,
            TransactionTemplate txTemplate) {
        this.db = db;
        this.storageRouter = storageRouter;
        this.policy = policy;
        this.txTemplate = txTemplate;
    }

    /** 每日凌晨 3:30 自动清理超出系统 trash_retention_days 策略的回收站过期逻辑节点 */
    @org.springframework.scheduling.annotation.Scheduled(cron = "0 30 3 * * *")
    public void scheduledPurgeExpiredTrash() {
        try {
            purgeExpiredTrash();
        } catch (Exception e) {
            log.warn("Scheduled trash purge failed", e);
        }
    }

    public Map<String, Object> purgeExpiredTrash() {
        int retentionDays = policy.trashRetentionDays();
        return withAdvisoryLock("cloudlane:gc:trash", () -> {
            List<Long> expiredNodeIds = db.queryForList(
                    "SELECT id FROM file_node WHERE deleted_at IS NOT NULL AND deleted_at <= TIMESTAMPADD(DAY, -?, UTC_TIMESTAMP(3)) LIMIT 500",
                    Long.class, retentionDays);
            int purgedNodes = 0;
            for (long nodeId : expiredNodeIds) {
                Integer deleted = txTemplate.execute(status -> {
                    // 锁定并二次校验仍处于回收站状态，防止并发恢复后被误删
                    var locked = db.queryForList(
                            "SELECT id FROM file_node WHERE id=? AND deleted_at IS NOT NULL FOR UPDATE SKIP LOCKED",
                            nodeId);
                    if (locked.isEmpty()) return 0;
                    var versionIds = db.queryForList("SELECT id FROM file_version WHERE file_id=?", Long.class, nodeId);
                    for (long vid : versionIds) {
                        db.update("DELETE FROM preview_asset WHERE version_id=?", vid);
                        db.update("DELETE FROM media_metadata WHERE version_id=?", vid);
                        db.update("DELETE FROM live_photo_pair WHERE photo_version_id=? OR video_version_id=? OR poster_version_id=?", vid, vid, vid);
                    }
                    db.update("DELETE FROM file_node_closure WHERE ancestor_id=? OR descendant_id=?", nodeId, nodeId);
                    db.update("DELETE FROM search_text_chunk WHERE node_id=?", nodeId);
                    db.update("DELETE FROM user_quick_access WHERE node_id=?", nodeId);
                    db.update("DELETE FROM user_recent_access WHERE node_id=?", nodeId);
                    db.update("DELETE FROM user_file_progress WHERE node_id=?", nodeId);
                    db.update("DELETE FROM file_favorite WHERE file_id=?", nodeId);
                    db.update("DELETE FROM file_version WHERE file_id=?", nodeId);
                    return db.update("DELETE FROM file_node WHERE id=? AND deleted_at IS NOT NULL", nodeId);
                });
                if (deleted != null) purgedNodes += deleted;
            }
            return Map.<String, Object>of("retentionDays", retentionDays, "purgedNodes", purgedNodes);
        }, Map.of("retentionDays", retentionDays, "purgedNodes", 0, "skipped", true));
    }

    public Map<String, Object> scanAndCollect(boolean dryRun, int graceMinutes) {
        int safeGrace = Math.max(0, graceMinutes);
        if (dryRun) {
            return runScanAndCollect(true, safeGrace);
        }
        return withAdvisoryLock("cloudlane:gc:blobs", () -> runScanAndCollect(false, safeGrace),
                Map.of("dryRun", false, "graceMinutes", safeGrace, "orphanCount", 0, "deletedCount", 0, "reclaimedBytes", 0L, "skipped", true));
    }

    private Map<String, Object> runScanAndCollect(boolean dryRun, int safeGrace) {
        var orphans = db.queryForList(
                "SELECT b.id, b.storage_profile_id, b.storage_key, b.size_bytes, COALESCE(p.provider, 'LOCAL') provider "
                        + "FROM blob_object b "
                        + "LEFT JOIN storage_profile p ON p.id = b.storage_profile_id "
                        + "LEFT JOIN file_version v ON v.blob_id = b.id "
                        + "WHERE v.id IS NULL AND b.created_at <= TIMESTAMPADD(MINUTE, -?, UTC_TIMESTAMP(3)) "
                        + "LIMIT 500",
                safeGrace);

        int deletedCount = 0;
        int failedCount = 0;
        long reclaimedBytes = 0L;
        List<String> orphanIds = new ArrayList<>();

        for (var row : orphans) {
            long blobId = ((Number) row.get("id")).longValue();
            long profileId = row.get("storage_profile_id") == null ? 1L : ((Number) row.get("storage_profile_id")).longValue();
            String key = String.valueOf(row.get("storage_key"));
            long size = ((Number) row.get("size_bytes")).longValue();
            orphanIds.add(String.valueOf(blobId));

            if (dryRun) {
                reclaimedBytes += size;
                continue;
            }

            // 先在短事务中加行锁并加共享锁二次确认无任何 file_version 引用，先删元数据提交事务，再删物理对象（杜绝未提交事务被物理误删）
            Boolean deletedMeta = txTemplate.execute(status -> {
                var locked = db.queryForList("SELECT id FROM blob_object WHERE id=? FOR UPDATE SKIP LOCKED", blobId);
                if (locked.isEmpty()) return false;
                Integer refs = db.queryForObject("SELECT COUNT(*) FROM file_version WHERE blob_id=? FOR SHARE", Integer.class, blobId);
                if (refs != null && refs > 0) return false;
                return db.update("DELETE FROM blob_object WHERE id=?", blobId) == 1;
            });

            if (Boolean.TRUE.equals(deletedMeta)) {
                try {
                    storageRouter.delete(profileId, key);
                    deletedCount++;
                    reclaimedBytes += size;
                } catch (Exception e) {
                    log.warn("Physical blob deletion failed after metadata removal: blobId={}, profileId={}, key={}", blobId, profileId, key, e);
                    failedCount++;
                }
            }
        }

        Map<String, Object> result = new LinkedHashMap<>();
        result.put("dryRun", dryRun);
        result.put("graceMinutes", safeGrace);
        result.put("orphanCount", orphans.size());
        result.put("deletedCount", deletedCount);
        result.put("failedCount", failedCount);
        result.put("reclaimedBytes", reclaimedBytes);
        result.put("orphanIds", orphanIds);
        return result;
    }

    private <T> T withAdvisoryLock(String lockName, java.util.function.Supplier<T> action, T fallback) {
        var ds = db.getDataSource();
        if (ds == null) return action.get();
        try (Connection conn = ds.getConnection()) {
            try (var ps = conn.prepareStatement("SELECT GET_LOCK(?, 0)")) {
                ps.setString(1, lockName);
                try (var rs = ps.executeQuery()) {
                    if (!rs.next() || rs.getInt(1) != 1) return fallback;
                }
            }
            try {
                return action.get();
            } finally {
                try (var ps = conn.prepareStatement("SELECT RELEASE_LOCK(?)")) {
                    ps.setString(1, lockName);
                    ps.execute();
                } catch (Exception ignored) {
                }
            }
        } catch (Exception e) {
            log.warn("Failed to acquire advisory lock {}", lockName, e);
            return fallback;
        }
    }
}
