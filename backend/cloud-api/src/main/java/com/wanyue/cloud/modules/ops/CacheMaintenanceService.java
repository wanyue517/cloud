package com.wanyue.cloud.modules.ops;

import com.wanyue.cloud.modules.drive.UploadService;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.scheduling.annotation.Scheduled;
import org.springframework.stereotype.Service;

import java.io.IOException;
import java.nio.file.*;
import java.nio.file.attribute.BasicFileAttributes;
import java.time.Instant;
import java.util.*;

/**
 * 服务端磁盘缓存巡检与定时 LRU 清理服务：
 * 统一纳管缩略图缓存、派生预览缓存、远端存储物化缓存与临时分片目录，防止小磁盘服务器被历史缓存撑爆。
 */
@Service
public class CacheMaintenanceService {
    private static final long ACTIVE_TEMP_GRACE_MS = 10 * 60 * 1000L;
    @Autowired
    private DiskCacheQuota quota;

    private CleanupStats enforceLimits(long ageMs) {
        CleanupStats total = new CleanupStats();
        for (var kind : DiskCacheQuota.Kind.values()) {
            var result = quota.trim(kind, ageMs);
            total.deletedFiles += result.deleted();
            total.freedBytes += result.freed();
            if (result.remaining() < 0 || result.remaining() > quota.limit(kind)) total.pending = true;
        }
        return total;
    }

    private final Path previewRoot;
    private final Path thumbsDir;
    private final Path batchZipsDir;
    private final Path storageCacheDir;
    private final Path uploadTmpDir;
    private final SystemPolicyService policy;
    private final UploadService uploadService;
    private final StorageGcService storageGcService;

    private volatile String lastRunAt;
    private volatile int lastDeletedFiles;
    private volatile long lastFreedBytes;

    @Autowired
    public CacheMaintenanceService(
            @Value("${cloud.storage.preview-root:data/previews}") String previewRoot,
            @Value("${cloud.storage.worker-tmp:data/worker-tmp}") String workerTmp,
            @Value("${cloud.storage.upload-tmp:data/uploads}") String uploadTmp,
            SystemPolicyService policy,
            @Autowired(required = false) UploadService uploadService,
            @Autowired(required = false) StorageGcService storageGcService) {
        this.previewRoot = Path.of(previewRoot).toAbsolutePath().normalize();
        this.thumbsDir = this.previewRoot.resolve("thumbs").normalize();
        Path workerTmpPath = Path.of(workerTmp).toAbsolutePath().normalize();
        this.batchZipsDir = workerTmpPath.resolve("batch-zips").normalize();
        this.storageCacheDir = workerTmpPath.resolve("storage-cache").normalize();
        this.uploadTmpDir = Path.of(uploadTmp).toAbsolutePath().normalize();
        this.policy = policy;
        this.uploadService = uploadService;
        this.storageGcService = storageGcService;
    }

    public Map<String, Object> getPolicy() {
        Map<String, Object> map = new LinkedHashMap<>();
        map.put("enabled", policy.getBool("cache_cleanup_enabled", true));
        map.put("thumbsMaxMb", policy.getInt("cache_thumbs_max_mb", 1024, 128, 51200));
        map.put("previewsMaxMb", policy.getInt("cache_previews_max_mb", 2048, 128, 102400));
        map.put("storageCacheMaxMb", policy.getInt("cache_storage_max_mb", 1024, 128, 51200));
        map.put("maxAgeDays", policy.getInt("cache_max_age_days", 30, 1, 365));
        map.put("autoGcOrphans", policy.getBool("cache_auto_gc_orphans", false));
        map.put("lastRunAt", lastRunAt != null ? lastRunAt : policy.getString("cache_last_cleanup_at", ""));
        map.put("lastDeletedFiles", lastDeletedFiles);
        map.put("lastFreedBytes", lastFreedBytes);
        return map;
    }

    public synchronized Map<String, Object> updatePolicy(boolean enabled, int thumbsMaxMb, int previewsMaxMb, int storageCacheMaxMb, int maxAgeDays, boolean autoGcOrphans) {
        policy.put("cache_cleanup_enabled", String.valueOf(enabled));
        policy.put("cache_thumbs_max_mb", String.valueOf(Math.max(128, Math.min(51200, thumbsMaxMb))));
        policy.put("cache_previews_max_mb", String.valueOf(Math.max(128, Math.min(102400, previewsMaxMb))));
        policy.put("cache_storage_max_mb", String.valueOf(Math.max(128, Math.min(51200, storageCacheMaxMb))));
        policy.put("cache_max_age_days", String.valueOf(Math.max(1, Math.min(365, maxAgeDays))));
        policy.put("cache_auto_gc_orphans", String.valueOf(autoGcOrphans));
        policy.invalidateCache();
        CleanupStats stats = enforceLimits(0);
        lastRunAt = Instant.now().toString();
        lastDeletedFiles = stats.deletedFiles;
        lastFreedBytes = stats.freedBytes;
        var response = getPolicy();
        response.put("pendingCleanup", stats.pending);
        return response;
    }

    /** 每日凌晨 04:00 自动执行缓存过期与 LRU 限额清理 */
    @Scheduled(cron = "0 0 4 * * *")
    public void scheduledCleanup() {
        if (!policy.getBool("cache_cleanup_enabled", true)) return;
        int maxAgeDays = policy.getInt("cache_max_age_days", 30, 1, 365);
        long maxAgeMs = maxAgeDays * 86_400_000L;
        CleanupStats total = enforceLimits(maxAgeMs);
        total.add(pruneDirectory(batchZipsDir, null, 3_600_000L, 512L * 1024 * 1024));

        if (policy.getBool("cache_auto_gc_orphans", false) && storageGcService != null) {
            try {
                storageGcService.scanAndCollect(false, 60);
            } catch (Exception ignored) { }
        }

        lastRunAt = Instant.now().toString();
        lastDeletedFiles = total.deletedFiles;
        lastFreedBytes = total.freedBytes;
        try {
            policy.put("cache_last_cleanup_at", lastRunAt);
        } catch (Exception ignored) { }
    }

    /** 每 30 分钟自动清理超过 1 小时的批量 ZIP 打包临时文件，防止磁盘爆满（隔离在 batch-zips 目录，绝不碰触 s3-uploads） */
    @Scheduled(fixedDelay = 1_800_000L, initialDelay = 300_000L)
    public void scheduledCleanupBatchZips() {
        pruneDirectory(batchZipsDir, null, 3_600_000L, 512L * 1024 * 1024);
    }

    public Map<String, Object> inspectCaches() {
        long thumbsCap = policy.getInt("cache_thumbs_max_mb", 1024, 128, 51200) * 1024L * 1024L;
        long previewsCap = policy.getInt("cache_previews_max_mb", 2048, 128, 102400) * 1024L * 1024L;
        long storageCap = policy.getInt("cache_storage_max_mb", 1024, 128, 51200) * 1024L * 1024L;

        List<Map<String, Object>> dirs = new ArrayList<>();
        dirs.add(describeDir("thumbs", "缩略图缓存", "图片/视频/文档缩略图与 HEIC/DNG 兼容预览缓存", thumbsDir, null, thumbsCap));
        dirs.add(describeDir("previews", "派生预览缓存", "Office 转 PDF、视频转码、HLS 切片与实况导出缓存", previewRoot, thumbsDir, previewsCap));
        dirs.add(describeDir("storageCache", "远端对象物化缓存", "S3/R2/DB 远端文件按需拉取到本地的临时加速副本", storageCacheDir, null, storageCap));
        dirs.add(describeDir("batchZips", "批量打包临时目录", "用户打包下载生成的临时 ZIP 文件（超过 1 小时自动回收）", batchZipsDir, null, 512L * 1024 * 1024));
        dirs.add(describeDir("uploads", "分片上传临时目录", "未完成或已过期分片上传的临时分片文件", uploadTmpDir, null, 0L));

        long totalBytes = 0L;
        long totalFiles = 0L;
        for (var d : dirs) {
            totalBytes += ((Number) d.get("totalBytes")).longValue();
            totalFiles += ((Number) d.get("fileCount")).longValue();
        }

        Map<String, Object> out = new LinkedHashMap<>();
        out.put("totalBytes", totalBytes);
        out.put("totalFiles", totalFiles);
        out.put("directories", dirs);
        out.put("policy", getPolicy());
        return out;
    }

    public Map<String, Object> cleanupCategory(String category) {
        String key = category == null ? "all" : category.trim();
        CleanupStats stats = new CleanupStats();
        int expiredUploads = 0;

        if ("thumbs".equalsIgnoreCase(key) || "all".equalsIgnoreCase(key)) {
            stats.add(purgeDirectory(thumbsDir, null));
        }
        if ("previews".equalsIgnoreCase(key) || "all".equalsIgnoreCase(key)) {
            stats.add(purgeDirectory(previewRoot, thumbsDir));
        }
        if ("storageCache".equalsIgnoreCase(key) || "all".equalsIgnoreCase(key)) {
            stats.add(purgeDirectory(storageCacheDir, null));
        }
        if ("batchZips".equalsIgnoreCase(key) || "all".equalsIgnoreCase(key)) {
            stats.add(purgeDirectory(batchZipsDir, null));
        }
        if ("uploads".equalsIgnoreCase(key) || "all".equalsIgnoreCase(key)) {
            if (uploadService != null) {
                expiredUploads = uploadService.cleanExpiredAndCount();
            }
        }

        lastRunAt = Instant.now().toString();
        lastDeletedFiles = stats.deletedFiles;
        lastFreedBytes = stats.freedBytes;
        try {
            policy.put("cache_last_cleanup_at", lastRunAt);
        } catch (Exception ignored) { }

        Map<String, Object> res = new LinkedHashMap<>();
        res.put("category", key);
        res.put("deletedFiles", stats.deletedFiles);
        res.put("freedBytes", stats.freedBytes);
        res.put("expiredUploadsCleaned", expiredUploads);
        return res;
    }

    private Map<String, Object> describeDir(String key, String label, String description, Path dir, Path excludeSubtree, long maxBytes) {
        long files = 0L;
        long bytes = 0L;
        if (Files.isDirectory(dir)) {
            List<FileEntry> list = collectFiles(dir, excludeSubtree);
            files = list.size();
            for (var e : list) bytes += e.size;
        }
        Map<String, Object> item = new LinkedHashMap<>();
        item.put("key", key);
        item.put("label", label);
        item.put("description", description);
        item.put("path", dir.toString());
        item.put("fileCount", files);
        item.put("totalBytes", bytes);
        item.put("maxBytes", maxBytes);
        return item;
    }

    private CleanupStats purgeDirectory(Path dir, Path excludeSubtree) {
        CleanupStats stats = new CleanupStats();
        if (!Files.isDirectory(dir)) return stats;
        long now = System.currentTimeMillis();
        for (FileEntry entry : collectFiles(dir, excludeSubtree)) {
            if (isActiveTempFile(entry, now)) continue;
            try {
                if (Files.deleteIfExists(entry.path)) {
                    stats.deletedFiles++;
                    stats.freedBytes += entry.size;
                }
            } catch (IOException ignored) { }
        }
        return stats;
    }

    private CleanupStats pruneDirectory(Path dir, Path excludeSubtree, long maxAgeMs, long capBytes) {
        CleanupStats stats = new CleanupStats();
        if (!Files.isDirectory(dir)) return stats;
        long now = System.currentTimeMillis();
        List<FileEntry> entries = collectFiles(dir, excludeSubtree);
        List<FileEntry> survivors = new ArrayList<>(entries.size());
        long remainingBytes = 0L;

        for (FileEntry entry : entries) {
            if (isActiveTempFile(entry, now)) {
                remainingBytes += entry.size;
                continue;
            }
            if (maxAgeMs > 0 && now - entry.lastModifiedMs > maxAgeMs) {
                try {
                    if (Files.deleteIfExists(entry.path)) {
                        stats.deletedFiles++;
                        stats.freedBytes += entry.size;
                        continue;
                    }
                } catch (IOException ignored) { }
            }
            survivors.add(entry);
            remainingBytes += entry.size;
        }

        if (capBytes > 0 && remainingBytes > capBytes) {
            long target = (long) (capBytes * 0.8);
            survivors.sort(Comparator.comparingLong(e -> e.lastModifiedMs));
            for (FileEntry entry : survivors) {
                if (remainingBytes <= target) break;
                try {
                    if (Files.deleteIfExists(entry.path)) {
                        stats.deletedFiles++;
                        stats.freedBytes += entry.size;
                        remainingBytes -= entry.size;
                    }
                } catch (IOException ignored) { }
            }
        }
        return stats;
    }

    private static boolean isActiveTempFile(FileEntry entry, long nowMs) {
        String name = entry.path.getFileName().toString().toLowerCase(Locale.ROOT);
        return (name.endsWith(".tmp") || name.contains(".tmp.")) && (nowMs - entry.lastModifiedMs) < ACTIVE_TEMP_GRACE_MS;
    }

    private static List<FileEntry> collectFiles(Path root, Path excludeSubtree) {
        List<FileEntry> entries = new ArrayList<>();
        try {
            Files.walkFileTree(root, new SimpleFileVisitor<>() {
                @Override
                public FileVisitResult preVisitDirectory(Path dir, BasicFileAttributes attrs) {
                    if (excludeSubtree != null && dir.normalize().equals(excludeSubtree)) {
                        return FileVisitResult.SKIP_SUBTREE;
                    }
                    return FileVisitResult.CONTINUE;
                }

                @Override
                public FileVisitResult visitFile(Path file, BasicFileAttributes attrs) {
                    if (attrs.isRegularFile()) {
                        entries.add(new FileEntry(file, attrs.size(), attrs.lastModifiedTime().toMillis()));
                    }
                    return FileVisitResult.CONTINUE;
                }

                @Override
                public FileVisitResult visitFileFailed(Path file, IOException exc) {
                    return FileVisitResult.CONTINUE;
                }
            });
        } catch (IOException ignored) { }
        return entries;
    }

    private record FileEntry(Path path, long size, long lastModifiedMs) {}

    private static final class CleanupStats {
        boolean pending;
        int deletedFiles;
        long freedBytes;

        void add(CleanupStats other) {
            this.deletedFiles += other.deletedFiles;
            this.freedBytes += other.freedBytes;
        }
    }
}
