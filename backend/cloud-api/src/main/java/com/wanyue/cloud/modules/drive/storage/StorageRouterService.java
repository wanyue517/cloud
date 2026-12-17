package com.wanyue.cloud.modules.drive.storage;

import com.wanyue.cloud.common.exception.BizException;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.http.HttpStatus;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;

import java.io.*;
import java.nio.file.*;
import java.nio.file.attribute.FileTime;
import java.security.DigestInputStream;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.time.Instant;
import java.util.*;

/**
 * 统一存储路由服务（需求 6.3 / 6.5 / 6.7）：
 * 根据 storage_profile_id 动态路由至 LOCAL（支持多独立根目录）、DB（数据库小文件存储）或 S3（AWS SigV4 兼容对象存储），
 * 实现默认存储实例热切换且历史对象按原 profile 正常读取。
 */
@Service
public class StorageRouterService {
    @org.springframework.beans.factory.annotation.Autowired
    private com.wanyue.cloud.modules.ops.DiskCacheQuota quota;
    private final JdbcTemplate db;
    private final LocalStorageProvider defaultLocal;
    private final DatabaseStorageProvider dbProvider;
    private final S3StorageProvider s3Provider;
    private final SecretCipher cipher;
    private final Path materializeCacheDir;
    private final long cacheMaxBytes;
    private final Object[] materializeLocks = java.util.stream.IntStream.range(0, 64).mapToObj(i -> new Object()).toArray();
    private static final long PROFILE_CACHE_TTL_MS = 30_000L;
    private record CachedEntry<T>(T value, long expiresAtMs) {
        boolean valid(long now) { return now < expiresAtMs; }
    }
    private final java.util.concurrent.ConcurrentHashMap<Long, CachedEntry<StorageProfileMeta>> profileCache = new java.util.concurrent.ConcurrentHashMap<>();
    private final java.util.concurrent.ConcurrentHashMap<Long, CachedEntry<PlaybackPolicy>> playbackCache = new java.util.concurrent.ConcurrentHashMap<>();

    public void evictCache() {
        profileCache.clear();
        playbackCache.clear();
    }

    public StorageRouterService(
            JdbcTemplate db,
            LocalStorageProvider defaultLocal,
            DatabaseStorageProvider dbProvider,
            S3StorageProvider s3Provider,
            SecretCipher cipher,
            @Value("${cloud.storage.worker-tmp:data/worker-tmp}") String workerTmp,
            @Value("${cloud.storage.cache-max-bytes:2147483648}") long cacheMaxBytes) throws IOException {
        this.db = db;
        this.defaultLocal = defaultLocal;
        this.dbProvider = dbProvider;
        this.s3Provider = s3Provider;
        this.cipher = cipher;
        this.materializeCacheDir = Path.of(workerTmp, "storage-cache").toAbsolutePath().normalize();
        this.cacheMaxBytes = Math.max(64L * 1024 * 1024, cacheMaxBytes);
        Files.createDirectories(this.materializeCacheDir);
    }

    public record StorageProfileMeta(
            long id, String provider, String rootPath,
            String endpoint, String bucket, String region,
            String accessKey, String secretCipher, Long maxFileBytes) {}

    public static final String USAGE_USER_FILES = "user_files";
    public static final String USAGE_SITE_ASSETS = "site_assets";
    public static final String USAGE_USER_AVATARS = "user_avatars";

    public record PlaybackPolicy(String mode, String endpoint) {}

    public PlaybackPolicy playbackPolicy(long profileId) {
        long now = System.currentTimeMillis();
        CachedEntry<PlaybackPolicy> cached = playbackCache.get(profileId);
        if (cached != null && cached.valid(now)) return cached.value();
        var rows = db.queryForList("SELECT playback_mode,playback_endpoint FROM storage_profile WHERE id=?", profileId);
        PlaybackPolicy policy = rows.isEmpty()
                ? new PlaybackPolicy("PROXY", "")
                : new PlaybackPolicy(Objects.toString(rows.get(0).get("playback_mode"), "AUTO"), Objects.toString(rows.get(0).get("playback_endpoint"), ""));
        playbackCache.put(profileId, new CachedEntry<>(policy, now + PROFILE_CACHE_TTL_MS));
        return policy;
    }

    public boolean isRemote(long profileId) { return "S3".equalsIgnoreCase(getProfile(profileId).provider()); }

    public String signedReadUrl(long profileId, String key, int ttl, boolean browser) {
        return signedReadUrl(profileId, key, ttl, browser, null);
    }

    public String signedReadUrl(long profileId, String key, int ttl, boolean browser, String responseContentType) {
        return signedReadUrl(profileId, key, ttl, browser, responseContentType, null);
    }

    public String signedReadUrl(long profileId, String key, int ttl, boolean browser, String responseContentType, String responseContentDisposition) {
        var profile = getProfile(profileId);
        if (!"S3".equalsIgnoreCase(profile.provider())) throw BizException.conflict("当前存储不支持签名直连");
        if (browser) {
            String endpoint = playbackPolicy(profileId).endpoint();
            if (!endpoint.isBlank()) profile = new StorageProfileMeta(profile.id(), profile.provider(), profile.rootPath(), endpoint,
                    profile.bucket(), profile.region(), profile.accessKey(), profile.secretCipher(), profile.maxFileBytes());
        }
        return s3Provider.generatePresignedGetUrl(profile, cipher.decrypt(profile.secretCipher()), key, ttl, responseContentType, responseContentDisposition);
    }

    public String signedDownloadUrl(long profileId, String key, int ttl, String fileName, String responseContentType) {
        String disposition = org.springframework.http.ContentDisposition.attachment()
                .filename(fileName == null || fileName.isBlank() ? "download" : fileName, java.nio.charset.StandardCharsets.UTF_8)
                .build().toString();
        return signedReadUrl(profileId, key, ttl, true, responseContentType, disposition);
    }

    public String signedPutUrl(long profileId, String key, int ttl) {
        var profile = getProfile(profileId);
        if (!"S3".equalsIgnoreCase(profile.provider())) throw BizException.conflict("当前存储不支持直传");
        return s3Provider.generatePresignedPutUrl(profile.endpoint(), profile.bucket(), profile.region(),
                profile.accessKey(), cipher.decrypt(profile.secretCipher()), key, ttl);
    }

    public long headRemoteObjectSize(long profileId, String key) throws IOException {
        var profile = getProfile(profileId);
        if (!"S3".equalsIgnoreCase(profile.provider())) return -1L;
        return s3Provider.headObjectSize(profile, cipher.decrypt(profile.secretCipher()), key);
    }

    public String probeInput(com.wanyue.cloud.modules.drive.DriveModels.MediaSource source) {
        return isRemote(source.profileId()) ? signedReadUrl(source.profileId(), source.storageKey(), 300, false)
                : resolveReadablePath(source.profileId(), source.storageKey()).toString();
    }

    public InputStream openMediaRange(com.wanyue.cloud.modules.drive.DriveModels.MediaSource source, long start, long end) throws IOException {
        var profile = getProfile(source.profileId());
        if (!"S3".equalsIgnoreCase(profile.provider())) throw new IOException("当前存储不是远程对象存储");
        return s3Provider.openRange(profile, cipher.decrypt(profile.secretCipher()), source.storageKey(), start, end, source.size());
    }

    public InputStream openRange(com.wanyue.cloud.modules.drive.DriveModels.MediaSource source, long start, long end) throws IOException {
        var profile = getProfile(source.profileId());
        if (start < 0 || end < start || end >= source.size()) throw new IllegalArgumentException("invalid range");
        if ("S3".equalsIgnoreCase(profile.provider()))
            return s3Provider.openRange(profile, cipher.decrypt(profile.secretCipher()), source.storageKey(), start, end, source.size());
        if ("DB".equalsIgnoreCase(profile.provider())) return dbProvider.getRange(source.storageKey(), start, end);
        Path path = localPath(profile, source.storageKey());
        if (!Files.isRegularFile(path)) throw new FileNotFoundException(source.storageKey());
        var channel = java.nio.channels.FileChannel.open(path, StandardOpenOption.READ);
        channel.position(start);
        InputStream raw = java.nio.channels.Channels.newInputStream(channel);
        long length = end - start + 1;
        return new FilterInputStream(raw) {
            long remaining = length;
            @Override public int read() throws IOException { if (remaining == 0) return -1; int b = super.read(); if (b >= 0) remaining--; return b; }
            @Override public int read(byte[] b, int off, int len) throws IOException { if (remaining == 0) return -1; int n = super.read(b, off, (int)Math.min(len, remaining)); if (n > 0) remaining -= n; return n; }
        };
    }

    public InputStream openStream(com.wanyue.cloud.modules.drive.DriveModels.MediaSource source) throws IOException {
        return source.size() == 0 ? InputStream.nullInputStream() : openRange(source, 0, source.size() - 1);
    }

    private Path localPath(StorageProfileMeta profile, String storageKey) {
        if (profile.id() == 1L || profile.rootPath().isBlank()) return defaultLocal.resolve(storageKey);
        Path root = Path.of(profile.rootPath()).toAbsolutePath().normalize();
        Path resolved = root.resolve(storageKey).normalize();
        if (!resolved.startsWith(root)) throw new BizException(HttpStatus.BAD_REQUEST, 400, "illegal storage path");
        return resolved;
    }

    public long resolveDefaultProfileId() {
        var rows = db.queryForList("SELECT id FROM storage_profile WHERE is_default=TRUE ORDER BY id ASC LIMIT 1");
        if (!rows.isEmpty()) {
            return ((Number) rows.get(0).get("id")).longValue();
        }
        return 1L;
    }

    /** 按业务场景解析对应存储方案（user_files / site_assets / user_avatars），未单独指定时回退到系统默认存储实例。 */
    public long resolveProfileIdForUsage(String usage) {
        if (usage != null && !usage.isBlank()) {
            String key = "storage.route." + usage.strip().toLowerCase(Locale.ROOT);
            var rows = db.queryForList("SELECT policy_value FROM sys_policy WHERE policy_key=? LIMIT 1", key);
            if (!rows.isEmpty() && rows.get(0).get("policy_value") != null) {
                String raw = String.valueOf(rows.get(0).get("policy_value")).strip();
                if (!raw.isEmpty()) {
                    try {
                        long pid = Long.parseLong(raw);
                        Integer exists = db.queryForObject("SELECT COUNT(*) FROM storage_profile WHERE id=?", Integer.class, pid);
                        if (exists != null && exists > 0) {
                            return pid;
                        }
                    } catch (NumberFormatException ignored) { /* fallback to default */ }
                }
            }
        }
        return resolveDefaultProfileId();
    }

    public StorageProfileMeta getProfile(long profileId) {
        long now = System.currentTimeMillis();
        CachedEntry<StorageProfileMeta> cached = profileCache.get(profileId);
        if (cached != null && cached.valid(now)) return cached.value();
        var rows = db.queryForList(
                "SELECT id, provider, root_path, endpoint, bucket, region, access_key, secret_cipher, max_file_bytes "
                        + "FROM storage_profile WHERE id=?",
                profileId);
        StorageProfileMeta meta;
        if (rows.isEmpty()) {
            meta = new StorageProfileMeta(1L, "LOCAL", "", null, null, null, null, null, null);
        } else {
            var row = rows.get(0);
            meta = new StorageProfileMeta(
                    ((Number) row.get("id")).longValue(),
                    String.valueOf(row.get("provider")),
                    row.get("root_path") == null ? "" : String.valueOf(row.get("root_path")),
                    row.get("endpoint") == null ? "" : String.valueOf(row.get("endpoint")),
                    row.get("bucket") == null ? "" : String.valueOf(row.get("bucket")),
                    row.get("region") == null ? "us-east-1" : String.valueOf(row.get("region")),
                    row.get("access_key") == null ? "" : String.valueOf(row.get("access_key")),
                    row.get("secret_cipher") == null ? "" : String.valueOf(row.get("secret_cipher")),
                    row.get("max_file_bytes") == null ? null : ((Number) row.get("max_file_bytes")).longValue());
        }
        profileCache.put(profileId, new CachedEntry<>(meta, now + PROFILE_CACHE_TTL_MS));
        return meta;
    }

    public StorageProvider.StoredObject write(long profileId, InputStream input, long maxBytes) throws IOException {
        StorageProfileMeta profile = getProfile(profileId);
        if ("DB".equalsIgnoreCase(profile.provider())) {
            long limit = profile.maxFileBytes() != null ? Math.min(maxBytes, profile.maxFileBytes()) : maxBytes;
            return dbProvider.put("db/" + UUID.randomUUID().toString().replace("-", ""), input, limit);
        }
        if ("S3".equalsIgnoreCase(profile.provider())) {
            String key = "objects/" + UUID.randomUUID().toString().replace("-", "");
            String secret = cipher.decrypt(profile.secretCipher());
            return s3Provider.putObject(profile.endpoint(), profile.bucket(), profile.region(),
                    profile.accessKey(), secret, key, input, maxBytes);
        }
        if (profile.id() == 1L || profile.rootPath().isBlank()) {
            return defaultLocal.put(UUID.randomUUID().toString(), input, maxBytes);
        }
        return writeLocalAtRoot(Path.of(profile.rootPath()).toAbsolutePath().normalize(), input, maxBytes);
    }

    public Path resolveReadablePath(long profileId, String storageKey) {
        StorageProfileMeta profile = getProfile(profileId);
        if ("DB".equalsIgnoreCase(profile.provider())) {
            synchronized (materializeLocks[Math.floorMod(java.util.Objects.hash(profileId, storageKey), materializeLocks.length)]) {
                return materializeDbObject(profileId, storageKey);
            }
        }
        if ("S3".equalsIgnoreCase(profile.provider())) {
            synchronized (materializeLocks[Math.floorMod(java.util.Objects.hash(profileId, storageKey), materializeLocks.length)]) {
                return materializeS3Object(profile, storageKey);
            }
        }
        if (profile.id() == 1L || profile.rootPath().isBlank()) {
            return defaultLocal.resolve(storageKey);
        }
        Path root = Path.of(profile.rootPath()).toAbsolutePath().normalize();
        Path resolved = root.resolve(storageKey).normalize();
        if (!resolved.startsWith(root)) {
            throw new BizException(HttpStatus.BAD_REQUEST, 400, "非法存储对象路径");
        }
        return resolved;
    }

    public void delete(long profileId, String storageKey) throws IOException {
        StorageProfileMeta profile = getProfile(profileId);
        if ("DB".equalsIgnoreCase(profile.provider())) {
            dbProvider.delete(storageKey);
            Files.deleteIfExists(cacheFileFor(profileId, storageKey));
            return;
        }
        if ("S3".equalsIgnoreCase(profile.provider())) {
            String secret = cipher.decrypt(profile.secretCipher());
            s3Provider.deleteObject(profile.endpoint(), profile.bucket(), profile.region(),
                    profile.accessKey(), secret, storageKey);
            Files.deleteIfExists(cacheFileFor(profileId, storageKey));
            return;
        }
        if (profile.id() == 1L || profile.rootPath().isBlank()) {
            defaultLocal.delete(storageKey);
            return;
        }
        Path root = Path.of(profile.rootPath()).toAbsolutePath().normalize();
        Path resolved = root.resolve(storageKey).normalize();
        if (resolved.startsWith(root)) {
            Files.deleteIfExists(resolved);
        }
    }

    private Path cacheFileFor(long profileId, String storageKey) {
        String safeName = profileId + "_" + storageKey.replaceAll("[^a-zA-Z0-9._-]", "_");
        return materializeCacheDir.resolve(safeName + ".bin").normalize();
    }

    private void touchCache(Path cached) {
        try {
            Files.setLastModifiedTime(cached, FileTime.from(Instant.now()));
        } catch (IOException ignored) { /* best-effort LRU touch */ }
    }

    public boolean bypassCache(com.wanyue.cloud.modules.drive.DriveModels.MediaSource source) {
        if (quota == null || source.size() <= quota.limit(com.wanyue.cloud.modules.ops.DiskCacheQuota.Kind.STORAGE)) return false;
        String provider = getProfile(source.profileId()).provider();
        return "S3".equalsIgnoreCase(provider) || "DB".equalsIgnoreCase(provider);
    }

    private void commitCache(Path tmp, Path cached) throws IOException {
        if (quota == null) {
            Files.move(tmp, cached, StandardCopyOption.REPLACE_EXISTING);
            evictCacheIfNeeded(cached);
        } else {
            quota.publish(com.wanyue.cloud.modules.ops.DiskCacheQuota.Kind.STORAGE, tmp, cached);
        }
        touchCache(cached);
    }

    /** 非 Spring 独立实例沿用构造器指定的限额。 */
    private void evictCacheIfNeeded(Path protectedPath) {
        try (var stream = Files.list(materializeCacheDir)) {
            record Entry(Path path, long size, long lastModified) {}
            List<Entry> entries = new ArrayList<>();
            long total = 0L;
            for (Path p : stream.toList()) {
                if (!Files.isRegularFile(p) || !p.getFileName().toString().endsWith(".bin")) continue;
                try {
                    long sz = Files.size(p);
                    long lm = Files.getLastModifiedTime(p).toMillis();
                    entries.add(new Entry(p, sz, lm));
                    total += sz;
                } catch (IOException ignored) { /* file removed concurrently */ }
            }
            if (total <= cacheMaxBytes) return;
            long target = (long) (cacheMaxBytes * 0.8);
            entries.sort(Comparator.comparingLong(Entry::lastModified));
            for (Entry e : entries) {
                if (total <= target) break;
                if (e.path().equals(protectedPath)) continue;
                try {
                    if (Files.deleteIfExists(e.path())) {
                        total -= e.size();
                    }
                } catch (IOException ignored) { /* ignore busy file */ }
            }
        } catch (IOException ignored) { /* non-blocking eviction */ }
    }

    private Path materializeDbObject(long profileId, String storageKey) {
        Path cached = cacheFileFor(profileId, storageKey);
        if (Files.isRegularFile(cached)) {
            touchCache(cached);
            return cached;
        }
        try (InputStream in = dbProvider.get(storageKey)) {
            Files.createDirectories(materializeCacheDir);
            Path tmp = Files.createTempFile(materializeCacheDir, "db-", ".tmp");
            try {
                Files.copy(in, tmp, StandardCopyOption.REPLACE_EXISTING);
                commitCache(tmp, cached);
                return cached;
            } finally {
                Files.deleteIfExists(tmp);
            }
        } catch (IOException e) {
            throw BizException.notFound("数据库存储对象读取失败");
        }
    }

    private Path materializeS3Object(StorageProfileMeta profile, String storageKey) {
        Path cached = cacheFileFor(profile.id(), storageKey);
        if (Files.isRegularFile(cached)) {
            touchCache(cached);
            return cached;
        }
        try {
            Files.createDirectories(materializeCacheDir);
            Path tmp = Files.createTempFile(materializeCacheDir, "s3-", ".tmp");
            try {
                String secret = cipher.decrypt(profile.secretCipher());
                s3Provider.downloadToPath(profile.endpoint(), profile.bucket(), profile.region(),
                        profile.accessKey(), secret, storageKey, tmp);
                commitCache(tmp, cached);
                return cached;
            } finally {
                Files.deleteIfExists(tmp);
            }
        } catch (IOException e) {
            throw BizException.notFound("S3 对象读取失败: " + e.getMessage());
        }
    }

    private StorageProvider.StoredObject writeLocalAtRoot(Path root, InputStream input, long maxBytes) throws IOException {
        Files.createDirectories(root);
        String key = UUID.randomUUID().toString();
        Path target = root.resolve(key).normalize();
        Path tmp = Files.createTempFile(root, ".put-", ".tmp");
        try {
            MessageDigest sha = MessageDigest.getInstance("SHA-256");
            long total = 0L;
            byte[] buf = new byte[65536];
            try (DigestInputStream din = new DigestInputStream(input, sha);
                 OutputStream out = Files.newOutputStream(tmp)) {
                int n;
                while ((n = din.read(buf)) >= 0) {
                    total += n;
                    if (total > maxBytes) {
                        throw new BizException(HttpStatus.PAYLOAD_TOO_LARGE, 413, "文件大小超出系统上传限制");
                    }
                    out.write(buf, 0, n);
                }
            }
            Files.move(tmp, target, StandardCopyOption.REPLACE_EXISTING);
            return new StorageProvider.StoredObject(key, total, HexFormat.of().formatHex(sha.digest()));
        } catch (NoSuchAlgorithmException e) {
            throw new IllegalStateException(e);
        } finally {
            Files.deleteIfExists(tmp);
        }
    }
}
