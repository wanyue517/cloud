package com.wanyue.cloud.modules.ops;

import org.springframework.beans.factory.annotation.Value;
import org.springframework.stereotype.Component;
import org.springframework.scheduling.annotation.Scheduled;
import org.slf4j.LoggerFactory;
import java.io.IOException;
import java.nio.file.*;
import java.nio.file.attribute.BasicFileAttributes;
import java.util.*;

/** 仅管理三个可重新生成的缓存目录。按类别串行提交，下载和转码本身不占锁。 */
@Component
public final class DiskCacheQuota {
    public enum Kind { THUMBS, PREVIEWS, STORAGE }
    private static final long MB = 1L << 20;
    private final SystemPolicyService policy;
    private final EnumMap<Kind, Bucket> buckets = new EnumMap<>(Kind.class);
    private static final class Bucket {
        final Path root;
        final Set<Path> writing = new HashSet<>();
        long used = -1;
        Bucket(Path path) { root = path.toAbsolutePath().normalize(); }
    }
    public record Result(int deleted, long freed, long remaining) {}
    private record Entry(Path path, long size, long time) {}

    public DiskCacheQuota(SystemPolicyService policy,
            @Value("${cloud.storage.preview-root:data/previews}") String previewRoot,
            @Value("${cloud.storage.worker-tmp:data/worker-tmp}") String workerTmp) {
        this.policy = policy;
        buckets.put(Kind.THUMBS, new Bucket(Path.of(previewRoot, "thumbs")));
        buckets.put(Kind.PREVIEWS, new Bucket(Path.of(previewRoot)));
        buckets.put(Kind.STORAGE, new Bucket(Path.of(workerTmp, "storage-cache")));
    }

    public long limit(Kind kind) {
        return MB * switch (kind) {
            case THUMBS -> policy.getInt("cache_thumbs_max_mb", 1024, 128, 51200);
            case PREVIEWS -> policy.getInt("cache_previews_max_mb", 2048, 128, 102400);
            case STORAGE -> policy.getInt("cache_storage_max_mb", 1024, 128, 51200);
        };
    }

    public void publish(Kind kind, Path temp, Path target) throws IOException {
        Bucket b = buckets.get(kind);
        synchronized (b) {
            Path dst = target.toAbsolutePath().normalize();
            if (!dst.startsWith(b.root) || (kind == Kind.PREVIEWS && dst.startsWith(b.root.resolve("thumbs"))))
                throw new IOException("缓存路径不匹配");
            long cap = limit(kind), size = Files.size(temp);
            if (size > cap) throw new IOException("单个文件超过缓存上限");
            long old = Files.isRegularFile(dst) ? Files.size(dst) : 0;
            if (b.used < 0 || !b.writing.isEmpty() || b.used + size - old > cap) {
                reconcile(kind, b, 0, cap, dst, size - old);
            }
            if (b.used + size - old > cap) throw new IOException("缓存空间不足，请稍后重试");
            Files.move(temp, dst, StandardCopyOption.REPLACE_EXISTING);
            b.used = Math.max(0, b.used + size - old);
        }
    }

    public Result trim(Kind kind, long ageMs) {
        Bucket b = buckets.get(kind);
        synchronized (b) {
            try {
                return reconcile(kind, b, ageMs, limit(kind), null, 0);
            } catch (IOException ex) {
                b.used = -1;
                LoggerFactory.getLogger(getClass()).warn("缓存目录巡检失败 {}", kind, ex);
                return new Result(0, 0, -1);
            }
        }
    }

    public void startHls(Path dir) {
        Bucket b = buckets.get(Kind.PREVIEWS);
        synchronized (b) { b.writing.add(dir); b.used = -1; }
    }

    public void finishHls(Path dir) {
        Bucket b = buckets.get(Kind.PREVIEWS);
        synchronized (b) { b.writing.remove(dir); trim(Kind.PREVIEWS, 0); }
    }

    /** 与写入配合，覆盖重启前的旧缓存、外部生成文件及策略变更。 */
    @Scheduled(fixedDelay = 60000, initialDelay = 5000)
    public void checkLimits() {
        for (Kind kind : Kind.values()) trim(kind, 0);
    }

    private Result reconcile(Kind kind, Bucket b, long ageMs, long cap, Path replacing, long delta) throws IOException {
        if (!Files.exists(b.root)) { b.used = 0; return new Result(0, 0, 0); }
        long now = System.currentTimeMillis();
        List<Entry> candidates = new ArrayList<>();
        Map<Path, List<Entry>> streams = new HashMap<>();
        long[] total = {0};
        Path hls = b.root.resolve("hls");
        Files.walkFileTree(b.root, new SimpleFileVisitor<Path>() {
            @Override public FileVisitResult preVisitDirectory(Path dir, BasicFileAttributes attrs) {
                if (kind == Kind.PREVIEWS && dir.equals(b.root.resolve("thumbs"))) return FileVisitResult.SKIP_SUBTREE;
                return FileVisitResult.CONTINUE;
            }
            @Override public FileVisitResult visitFile(Path file, BasicFileAttributes attrs) {
                if (!attrs.isRegularFile()) return FileVisitResult.CONTINUE;
                String name = file.getFileName().toString();
                long modified = attrs.lastModifiedTime().toMillis();
                Entry entry = new Entry(file, attrs.size(), modified);
                if (kind == Kind.PREVIEWS && file.startsWith(hls) && hls.relativize(file).getNameCount() >= 2) {
                    Path dir = hls.resolve(hls.relativize(file).getName(0));
                    if (!b.writing.contains(dir)) streams.computeIfAbsent(dir, key -> new ArrayList<>()).add(entry);
                    total[0] += attrs.size();
                    return FileVisitResult.CONTINUE;
                }
                // 正在生成的中间文件不属于已提交缓存，提交时再计入。
                if ((name.endsWith(".tmp") || name.contains(".tmp.") || name.startsWith("motion-"))
                        && now - modified < 3600000L) return FileVisitResult.CONTINUE;
                total[0] += attrs.size();
                if (!file.equals(replacing)) candidates.add(entry);
                return FileVisitResult.CONTINUE;
            }
            @Override public FileVisitResult visitFileFailed(Path file, IOException ex) throws IOException {
                if (ex instanceof NoSuchFileException) return FileVisitResult.CONTINUE;
                throw ex;
            }
        });
        // 整组回收，不能只删除某个切片而保留有效播放清单。
        streams.forEach((path, parts) -> candidates.add(new Entry(path,
                parts.stream().mapToLong(Entry::size).sum(), parts.stream().mapToLong(Entry::time).max().orElse(0))));
        long remaining = total[0], freed = 0;
        int deleted = 0;
        boolean overflow = remaining + delta > cap;
        if (!overflow && ageMs == 0) { b.used = remaining; return new Result(0, 0, remaining); }
        if (overflow) candidates.sort(Comparator.comparingLong(Entry::time));
        long target = Math.max(0, cap * 4 / 5 - Math.max(0, delta));
        for (Entry entry : candidates) {
            boolean expired = ageMs > 0 && now - entry.time > ageMs;
            if (!expired && (!overflow || remaining <= target)) continue;
            for (Entry part : streams.getOrDefault(entry.path, List.of(entry))) {
                try {
                    if (Files.deleteIfExists(part.path)) { freed += part.size; deleted++; }
                    remaining -= part.size;
                } catch (IOException failure) {
                    LoggerFactory.getLogger(getClass()).warn("缓存文件回收失败 {}", part.path, failure);
                }
            }
        }
        b.used = remaining;
        return new Result(deleted, freed, remaining);
    }
}
