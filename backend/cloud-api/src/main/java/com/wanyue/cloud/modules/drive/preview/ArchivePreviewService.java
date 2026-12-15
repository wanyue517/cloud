package com.wanyue.cloud.modules.drive.preview;

import com.wanyue.cloud.common.exception.BizException;
import com.wanyue.cloud.modules.drive.DriveModels;
import com.wanyue.cloud.modules.drive.preview.PreviewModels.*;
import com.wanyue.cloud.modules.drive.storage.StorageRouterService;
import org.apache.commons.compress.archivers.tar.TarArchiveEntry;
import org.apache.commons.compress.archivers.tar.TarArchiveInputStream;
import org.apache.commons.compress.archivers.zip.ZipArchiveEntry;
import org.apache.commons.compress.archivers.zip.ZipFile;
import org.apache.commons.compress.compressors.gzip.GzipCompressorInputStream;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.http.HttpStatus;
import org.springframework.stereotype.Service;

import java.io.*;
import java.nio.ByteBuffer;
import java.nio.channels.ClosedChannelException;
import java.nio.channels.FileChannel;
import java.nio.channels.NonWritableChannelException;
import java.nio.channels.SeekableByteChannel;
import java.nio.charset.Charset;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardOpenOption;
import java.time.Instant;
import java.util.*;

@Service
public class ArchivePreviewService {
    private static final Charset ZIP_FALLBACK_CHARSET = resolveZipFallbackCharset();
    private static final int RANGE_BLOCK_SIZE = 128 * 1024;
    private static final int RANGE_MAX_CACHED_BLOCKS = 16;

    private final int maxEntries;
    private final long maxExtractBytes;
    private final double maxCompressionRatio;

    public ArchivePreviewService(
            @Value("${cloud.preview.archive-max-entries:2000}") int maxEntries,
            @Value("${cloud.preview.archive-max-extract-bytes:52428800}") long maxExtractBytes,
            @Value("${cloud.preview.archive-max-compression-ratio:100.0}") double maxCompressionRatio) {
        this.maxEntries = maxEntries;
        this.maxExtractBytes = maxExtractBytes;
        this.maxCompressionRatio = Math.max(10.0, maxCompressionRatio);
    }

    private static Charset resolveZipFallbackCharset() {
        try {
            return Charset.forName("GB18030");
        } catch (Exception ignored) {
            return StandardCharsets.UTF_8;
        }
    }

    /** 基于对象存储 / 本地存储的按需 Range 通道列出归档目录：ZIP 仅读取末尾中央目录，无需全量下载整包。 */
    public ArchiveListing listEntries(DriveModels.MediaSource source, StorageRouterService storage) throws IOException {
        String lower = source.name() == null ? "" : source.name().toLowerCase(Locale.ROOT);
        if (lower.endsWith(".zip")) {
            try (SeekableByteChannel channel = new RangeSeekableByteChannel(source, storage)) {
                return listZip(channel);
            }
        }
        if (lower.endsWith(".tar") || lower.endsWith(".tar.gz") || lower.endsWith(".tgz")) {
            try (InputStream stream = storage.openStream(source)) {
                return listTar(stream, lower.endsWith(".gz") || lower.endsWith(".tgz"));
            }
        }
        throw new BizException(HttpStatus.BAD_REQUEST, 400, "暂仅支持 ZIP / TAR / TAR.GZ 归档目录解析");
    }

    /** 基于对象存储 / 本地存储的按需 Range 通道提取单个文件：ZIP 仅拉取目标条目的压缩片段。 */
    public ExtractedEntry extractEntry(DriveModels.MediaSource source, StorageRouterService storage, String rawEntryPath) throws IOException {
        String normalizedTarget = normalizeSafeEntryPath(rawEntryPath);
        String lower = source.name() == null ? "" : source.name().toLowerCase(Locale.ROOT);
        if (lower.endsWith(".zip")) {
            try (SeekableByteChannel channel = new RangeSeekableByteChannel(source, storage)) {
                return extractZipEntry(channel, normalizedTarget);
            }
        }
        if (lower.endsWith(".tar") || lower.endsWith(".tar.gz") || lower.endsWith(".tgz")) {
            try (InputStream stream = storage.openStream(source)) {
                return extractTarEntry(stream, lower.endsWith(".gz") || lower.endsWith(".tgz"), normalizedTarget);
            }
        }
        throw new BizException(HttpStatus.BAD_REQUEST, 400, "暂不支持该压缩格式按需提取");
    }

    public ArchiveListing listEntries(Path archivePath, String fileName) throws IOException {
        String lower = fileName == null ? "" : fileName.toLowerCase(Locale.ROOT);
        if (lower.endsWith(".zip")) {
            try (SeekableByteChannel channel = FileChannel.open(archivePath, StandardOpenOption.READ)) {
                return listZip(channel);
            }
        }
        if (lower.endsWith(".tar") || lower.endsWith(".tar.gz") || lower.endsWith(".tgz")) {
            try (InputStream stream = Files.newInputStream(archivePath)) {
                return listTar(stream, lower.endsWith(".gz") || lower.endsWith(".tgz"));
            }
        }
        throw new BizException(HttpStatus.BAD_REQUEST, 400, "暂仅支持 ZIP / TAR / TAR.GZ 归档目录解析");
    }

    public ExtractedEntry extractEntry(Path archivePath, String fileName, String rawEntryPath) throws IOException {
        String normalizedTarget = normalizeSafeEntryPath(rawEntryPath);
        String lower = fileName == null ? "" : fileName.toLowerCase(Locale.ROOT);
        if (lower.endsWith(".zip")) {
            try (SeekableByteChannel channel = FileChannel.open(archivePath, StandardOpenOption.READ)) {
                return extractZipEntry(channel, normalizedTarget);
            }
        }
        if (lower.endsWith(".tar") || lower.endsWith(".tar.gz") || lower.endsWith(".tgz")) {
            try (InputStream stream = Files.newInputStream(archivePath)) {
                return extractTarEntry(stream, lower.endsWith(".gz") || lower.endsWith(".tgz"), normalizedTarget);
            }
        }
        throw new BizException(HttpStatus.BAD_REQUEST, 400, "暂不支持该压缩格式按需提取");
    }

    public record ExtractedEntry(String fileName, byte[] data) {}

    private ZipFile openZip(SeekableByteChannel channel) throws IOException {
        return ZipFile.builder()
                .setSeekableByteChannel(channel)
                .setCharset(ZIP_FALLBACK_CHARSET)
                .setUseUnicodeExtraFields(true)
                .setIgnoreLocalFileHeader(true)
                .get();
    }

    private ArchiveListing listZip(SeekableByteChannel channel) throws IOException {
        acquireExtractSlot();
        List<ArchiveEntry> entries = new ArrayList<>();
        boolean truncated = false;
        int total = 0;
        int maxScan = Math.max(maxEntries * 10, 50_000);
        try (ZipFile zip = openZip(channel)) {
            Enumeration<ZipArchiveEntry> en = zip.getEntries();
            while (en.hasMoreElements()) {
                ZipArchiveEntry e = en.nextElement();
                String safe = tryNormalizeEntryPath(e.getName());
                if (safe == null || safe.isEmpty()) continue;
                total++;
                if (entries.size() >= maxEntries) {
                    truncated = true;
                    if (total >= maxScan) break;
                    continue;
                }
                entries.add(new ArchiveEntry(
                        safe,
                        extractBaseName(safe),
                        e.isDirectory(),
                        Math.max(0L, e.getSize()),
                        Math.max(0L, e.getCompressedSize()),
                        e.getTime() > 0 ? Instant.ofEpochMilli(e.getTime()).toString() : ""));
            }
        } finally {
            extractSlots.release();
        }
        return new ArchiveListing("ZIP", total, truncated, entries);
    }

    private static final long MAX_TAR_DECOMPRESS_BYTES = 256L * 1024 * 1024;
    private final java.util.concurrent.Semaphore extractSlots = new java.util.concurrent.Semaphore(4);

    private ArchiveListing listTar(InputStream rawStream, boolean gzip) throws IOException {
        acquireExtractSlot();
        List<ArchiveEntry> entries = new ArrayList<>();
        boolean truncated = false;
        int total = 0;
        try (InputStream raw = new BufferedInputStream(rawStream);
             InputStream unwrapped = gzip ? new BoundedReadStream(new GzipCompressorInputStream(raw), MAX_TAR_DECOMPRESS_BYTES) : raw;
             TarArchiveInputStream tar = new TarArchiveInputStream(unwrapped)) {
            TarArchiveEntry e;
            while ((e = tar.getNextEntry()) != null) {
                String safe = tryNormalizeEntryPath(e.getName());
                if (safe == null || safe.isEmpty()) continue;
                total++;
                if (entries.size() >= maxEntries) {
                    truncated = true;
                    break;
                }
                entries.add(new ArchiveEntry(
                        safe,
                        extractBaseName(safe),
                        e.isDirectory(),
                        Math.max(0L, e.getSize()),
                        Math.max(0L, e.getSize()),
                        e.getLastModifiedDate() != null ? e.getLastModifiedDate().toInstant().toString() : ""));
            }
        } finally {
            extractSlots.release();
        }
        return new ArchiveListing(gzip ? "TAR.GZ" : "TAR", total, truncated, entries);
    }

    private ExtractedEntry extractZipEntry(SeekableByteChannel channel, String targetPath) throws IOException {
        acquireExtractSlot();
        try (ZipFile zip = openZip(channel)) {
            Enumeration<ZipArchiveEntry> en = zip.getEntries();
            while (en.hasMoreElements()) {
                ZipArchiveEntry e = en.nextElement();
                if (e.isDirectory()) continue;
                String safe = tryNormalizeEntryPath(e.getName());
                if (targetPath.equals(safe)) {
                    if (e.getSize() > maxExtractBytes) {
                        throw new BizException(HttpStatus.PAYLOAD_TOO_LARGE, 413, "压缩包内该文件较大，暂不支持在线预览，请下载后查看");
                    }
                    if (e.getCompressedSize() > 0 && e.getSize() > 1024 * 1024
                            && ((double) e.getSize() / (double) e.getCompressedSize()) > maxCompressionRatio) {
                        throw new BizException(HttpStatus.UNPROCESSABLE_ENTITY, 422, "该文件存在安全风险，暂不支持在线解压");
                    }
                    try (InputStream in = zip.getInputStream(e)) {
                        return new ExtractedEntry(extractBaseName(safe), readBounded(in, maxExtractBytes, e.getCompressedSize(), maxCompressionRatio));
                    }
                }
            }
        } finally {
            extractSlots.release();
        }
        throw BizException.notFound("压缩包内不存在该文件");
    }

    private ExtractedEntry extractTarEntry(InputStream rawStream, boolean gzip, String targetPath) throws IOException {
        acquireExtractSlot();
        try (InputStream raw = new BufferedInputStream(rawStream);
             InputStream unwrapped = gzip ? new BoundedReadStream(new GzipCompressorInputStream(raw), MAX_TAR_DECOMPRESS_BYTES) : raw;
             TarArchiveInputStream tar = new TarArchiveInputStream(unwrapped)) {
            TarArchiveEntry e;
            while ((e = tar.getNextEntry()) != null) {
                if (e.isDirectory()) continue;
                String safe = tryNormalizeEntryPath(e.getName());
                if (targetPath.equals(safe)) {
                    if (e.getSize() > maxExtractBytes) {
                        throw new BizException(HttpStatus.PAYLOAD_TOO_LARGE, 413, "压缩包内该文件较大，暂不支持在线预览，请下载后查看");
                    }
                    return new ExtractedEntry(extractBaseName(safe), readBounded(tar, maxExtractBytes));
                }
            }
        } finally {
            extractSlots.release();
        }
        throw BizException.notFound("压缩包内不存在该文件");
    }

    private void acquireExtractSlot() {
        try {
            if (!extractSlots.tryAcquire(5, java.util.concurrent.TimeUnit.SECONDS)) {
                throw new BizException(HttpStatus.SERVICE_UNAVAILABLE, 503, "在线解压较繁忙，请稍后重试");
            }
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            throw new BizException(HttpStatus.SERVICE_UNAVAILABLE, 503, "在线解压已中断，请重试");
        }
    }

    private static final class BoundedReadStream extends FilterInputStream {
        private final long maxBytes;
        private long readCount;

        BoundedReadStream(InputStream in, long maxBytes) {
            super(in);
            this.maxBytes = maxBytes;
        }

        @Override
        public int read() throws IOException {
            int b = super.read();
            if (b != -1 && ++readCount > maxBytes) {
                throw new BizException(HttpStatus.UNPROCESSABLE_ENTITY, 422, "压缩包解压体积超出安全上限，请下载后查看");
            }
            return b;
        }

        @Override
        public int read(byte[] b, int off, int len) throws IOException {
            int n = super.read(b, off, len);
            if (n > 0) {
                readCount += n;
                if (readCount > maxBytes) {
                    throw new BizException(HttpStatus.UNPROCESSABLE_ENTITY, 422, "压缩包解压体积超出安全上限，请下载后查看");
                }
            }
            return n;
        }
    }

    private static byte[] readBounded(InputStream in, long maxBytes) throws IOException {
        return readBounded(in, maxBytes, -1L, 0.0);
    }

    private static byte[] readBounded(InputStream in, long maxBytes, long compressedSize, double maxRatio) throws IOException {
        ByteArrayOutputStream out = new ByteArrayOutputStream();
        byte[] buf = new byte[8192];
        long total = 0;
        int n;
        while ((n = in.read(buf)) >= 0) {
            total += n;
            if (total > maxBytes) {
                throw new BizException(HttpStatus.PAYLOAD_TOO_LARGE, 413, "解压输出超出安全大小上限");
            }
            if (compressedSize > 0 && maxRatio > 0 && total > 1024L * 1024L
                    && ((double) total / (double) compressedSize) > maxRatio) {
                throw new BizException(HttpStatus.UNPROCESSABLE_ENTITY, 422, "该文件存在安全风险，暂不支持在线解压");
            }
            out.write(buf, 0, n);
        }
        return out.toByteArray();
    }

    /**
     * 只读分块缓存 SeekableByteChannel：按 128KB 对齐向 StorageRouterService.openRange 按需拉取，
     * 避免把整个大 ZIP 下载到服务器本地即可毫秒级解析中央目录或提取单个条目。
     */
    static final class RangeSeekableByteChannel implements SeekableByteChannel {
        private final DriveModels.MediaSource source;
        private final StorageRouterService storage;
        private final long totalSize;
        private final LinkedHashMap<Long, byte[]> blockCache = new LinkedHashMap<>(RANGE_MAX_CACHED_BLOCKS + 1, 0.75f, true) {
            @Override
            protected boolean removeEldestEntry(Map.Entry<Long, byte[]> eldest) {
                return size() > RANGE_MAX_CACHED_BLOCKS;
            }
        };
        private long pos = 0L;
        private boolean open = true;

        RangeSeekableByteChannel(DriveModels.MediaSource source, StorageRouterService storage) {
            this.source = source;
            this.storage = storage;
            this.totalSize = Math.max(0L, source.size());
        }

        private void ensureOpen() throws ClosedChannelException {
            if (!open) throw new ClosedChannelException();
        }

        private byte[] fetchBlock(long blockIndex) throws IOException {
            byte[] cached = blockCache.get(blockIndex);
            if (cached != null) return cached;
            long start = blockIndex * RANGE_BLOCK_SIZE;
            long end = Math.min(totalSize - 1, start + RANGE_BLOCK_SIZE - 1);
            int expected = (int) (end - start + 1);
            byte[] buf = new byte[expected];
            int offset = 0;
            try (InputStream in = storage.openRange(source, start, end)) {
                while (offset < expected) {
                    int n = in.read(buf, offset, expected - offset);
                    if (n < 0) break;
                    offset += n;
                }
            }
            if (offset < expected) {
                buf = Arrays.copyOf(buf, offset);
            }
            blockCache.put(blockIndex, buf);
            return buf;
        }

        @Override
        public int read(ByteBuffer dst) throws IOException {
            ensureOpen();
            if (pos >= totalSize) return -1;
            int totalRead = 0;
            while (dst.hasRemaining() && pos < totalSize) {
                long blockIndex = pos / RANGE_BLOCK_SIZE;
                int blockOffset = (int) (pos % RANGE_BLOCK_SIZE);
                byte[] block = fetchBlock(blockIndex);
                if (blockOffset >= block.length) break;
                int toCopy = Math.min(dst.remaining(), block.length - blockOffset);
                dst.put(block, blockOffset, toCopy);
                pos += toCopy;
                totalRead += toCopy;
            }
            return totalRead == 0 ? -1 : totalRead;
        }

        @Override
        public int write(ByteBuffer src) {
            throw new NonWritableChannelException();
        }

        @Override
        public long position() throws IOException {
            ensureOpen();
            return pos;
        }

        @Override
        public SeekableByteChannel position(long newPosition) throws IOException {
            ensureOpen();
            if (newPosition < 0) throw new IllegalArgumentException("Negative position: " + newPosition);
            this.pos = newPosition;
            return this;
        }

        @Override
        public long size() throws IOException {
            ensureOpen();
            return totalSize;
        }

        @Override
        public SeekableByteChannel truncate(long size) {
            throw new NonWritableChannelException();
        }

        @Override
        public boolean isOpen() {
            return open;
        }

        @Override
        public void close() {
            open = false;
            blockCache.clear();
        }
    }

    public static String normalizeSafeEntryPath(String rawPath) {
        String safe = tryNormalizeEntryPath(rawPath);
        if (safe == null || safe.isEmpty()) {
            throw new BizException(HttpStatus.BAD_REQUEST, 400, "非法归档条目路径");
        }
        return safe;
    }

    private static String tryNormalizeEntryPath(String raw) {
        if (raw == null || raw.isBlank()) return null;
        String replaced = raw.replace('\\', '/').trim();
        while (replaced.startsWith("/")) replaced = replaced.substring(1);
        while (replaced.endsWith("/")) replaced = replaced.substring(0, replaced.length() - 1);
        if (replaced.isEmpty()) return null;
        String[] parts = replaced.split("/");
        List<String> clean = new ArrayList<>();
        for (String p : parts) {
            if (p.isEmpty() || ".".equals(p)) continue;
            if ("..".equals(p)) return null;
            clean.add(p);
        }
        return clean.isEmpty() ? null : String.join("/", clean);
    }

    private static String extractBaseName(String normalizedPath) {
        int idx = normalizedPath.lastIndexOf('/');
        return idx >= 0 ? normalizedPath.substring(idx + 1) : normalizedPath;
    }
}
