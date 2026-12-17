package com.wanyue.cloud.modules.drive.preview;

import com.wanyue.cloud.modules.drive.DriveModels;
import org.apache.pdfbox.Loader;
import org.apache.pdfbox.pdmodel.PDDocument;
import org.apache.pdfbox.rendering.ImageType;
import org.apache.pdfbox.rendering.PDFRenderer;
import org.apache.poi.ss.usermodel.Cell;
import org.apache.poi.ss.usermodel.DataFormatter;
import org.apache.poi.ss.usermodel.Row;
import org.apache.poi.ss.usermodel.Sheet;
import org.apache.poi.ss.usermodel.Workbook;
import org.apache.poi.ss.usermodel.WorkbookFactory;
import org.apache.poi.xslf.usermodel.XMLSlideShow;
import org.apache.poi.xslf.usermodel.XSLFSlide;
import org.apache.poi.xwpf.usermodel.XWPFDocument;
import org.apache.poi.xwpf.usermodel.XWPFParagraph;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.stereotype.Service;
import jakarta.annotation.PreDestroy;

import javax.imageio.ImageIO;
import javax.imageio.ImageReader;
import javax.imageio.stream.ImageInputStream;
import com.wanyue.cloud.common.exception.BizException;
import org.springframework.http.HttpStatus;
import java.awt.*;
import java.awt.geom.Dimension2D;
import java.awt.image.BufferedImage;
import java.io.BufferedReader;
import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.util.ArrayList;
import java.util.Enumeration;
import java.util.List;
import java.util.Locale;
import java.util.Optional;
import java.util.Set;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.Semaphore;
import java.util.concurrent.TimeoutException;
import java.util.zip.ZipEntry;
import java.util.zip.ZipFile;

/**
 * 全类型文件缩略图生成与缓存服务：
 * 支持图片、视频抽帧、音频专辑封面、PDF 首页、PPTX 首页、DOCX 正文、XLSX/XLS/CSV 表格、代码/Markdown/文本、ZIP 目录预览。
 * 产物按 versionId 缓存于 previewRoot/thumbs，源文件替换时自动隔离新旧版本缓存。
 */
@Service
public class ThumbnailService {
    @org.springframework.beans.factory.annotation.Autowired
    private com.wanyue.cloud.modules.ops.DiskCacheQuota quota;
    private static final Set<String> IMAGE_EXTS = Set.of(
            "png", "jpg", "jpeg", "jpe", "gif", "bmp", "webp", "avif",
            "heic", "heif", "hif", "heics",
            "dng", "raw", "cr2", "cr3", "nef", "arw", "orf", "rw2", "raf",
            "tif", "tiff", "jp2"
    );
    private static final Set<String> HEIF_IMAGE_EXTS = Set.of("heic", "heif", "hif", "heics");
    private static final Set<String> RAW_IMAGE_EXTS = Set.of("dng", "raw", "cr2", "cr3", "nef", "arw", "orf", "rw2", "raf");
    private static final Set<String> VIDEO_EXTS = Set.of(
            "mp4", "webm", "mov", "qt", "mkv", "avi", "m4v", "3gp", "3g2", "mts", "m2ts", "flv", "wmv", "ogv"
    );
    private static final Set<String> AUDIO_EXTS = Set.of("mp3", "flac", "m4a", "ogg", "opus", "aac", "wav");
    private static final Set<String> SHEET_EXTS = Set.of("xlsx", "xls", "csv");
    private static final Set<String> CODE_EXTS = Set.of(
            "js", "mjs", "cjs", "jsx", "ts", "mts", "cts", "tsx", "vue",
            "html", "htm", "css", "scss", "less", "json", "xml", "yaml", "yml",
            "java", "kt", "py", "go", "rs", "c", "cpp", "h", "hpp", "cs",
            "php", "rb", "sql", "sh", "bash", "ps1", "toml", "ini", "conf", "properties"
    );
    private static final Set<String> TEXT_EXTS = Set.of("md", "markdown", "mdx", "txt", "log", "env");

    public static final String IMAGE_CACHE_REVISION = "orientation-v2";
    // Allow 48MP–108MP smartphone photos (readSampledImage subsamples before decoding pixels).
    private static final long MAX_IMAGE_PIXELS = 120_000_000L;
    private static final long MAX_PDF_BYTES = 100L * 1024 * 1024;
    private static final long MAX_OFFICE_BYTES = 50L * 1024 * 1024;

    private final Path thumbDir;
    private final String ffmpegBin;
    private final String heifConvertBin;
    // Bound both working decoders and request threads waiting for generation.
    private final Semaphore generationSlots;
    private final long slotAcquireTimeoutSeconds;
    private final Semaphore admissionSlots = new Semaphore(32, true);
    private final ConcurrentHashMap<Path, CompletableFuture<Optional<Path>>> inFlight = new ConcurrentHashMap<>();
    private final java.util.concurrent.ThreadPoolExecutor videoWorkers = new java.util.concurrent.ThreadPoolExecutor(
            2, 2, 0, TimeUnit.SECONDS, new java.util.concurrent.ArrayBlockingQueue<>(16),
            r -> { var t = new Thread(r, "video-thumbnail"); t.setDaemon(true); return t; });
    // Background image warm worker keeps interactive slots responsive while pre-warming batch uploads.
    private final java.util.concurrent.ThreadPoolExecutor imageWarmWorker = new java.util.concurrent.ThreadPoolExecutor(
            1, 1, 0, TimeUnit.SECONDS, new java.util.concurrent.ArrayBlockingQueue<>(128),
            r -> { var thread = new Thread(r, "image-preview-warm"); thread.setDaemon(true); return thread; });
    private final Set<Path> pendingVideo = ConcurrentHashMap.newKeySet();
    private final ConcurrentHashMap<Path, Long> videoCooldown = new ConcurrentHashMap<>();

    @org.springframework.beans.factory.annotation.Autowired
    public ThumbnailService(
            @Value("${cloud.storage.preview-root:data/previews}") String previewRoot,
            @Value("${cloud.preview.ffmpeg-bin:ffmpeg}") String ffmpegBin,
            @Value("${cloud.preview.heif-convert-bin:heif-convert}") String heifConvertBin,
            @Value("${cloud.preview.thumb-concurrency:4}") int concurrency,
            @Value("${cloud.preview.thumb-wait-seconds:12}") long slotAcquireTimeoutSeconds) throws IOException {
        this.thumbDir = Path.of(previewRoot, "thumbs").toAbsolutePath().normalize();
        Files.createDirectories(this.thumbDir);
        this.ffmpegBin = ffmpegBin;
        this.heifConvertBin = heifConvertBin;
        int boundedConcurrency = Math.max(1, Math.min(8, concurrency));
        this.generationSlots = new Semaphore(boundedConcurrency, true);
        this.slotAcquireTimeoutSeconds = Math.max(1L, slotAcquireTimeoutSeconds);
    }

    public ThumbnailService(String previewRoot, String ffmpegBin, int concurrency, long slotAcquireTimeoutSeconds) throws IOException {
        this(previewRoot, ffmpegBin, "heif-convert", concurrency, slotAcquireTimeoutSeconds);
    }

    public ThumbnailService(String previewRoot, String ffmpegBin) throws IOException {
        this(previewRoot, ffmpegBin, "heif-convert", 4, 12);
    }

    private static int normalizedWidth(int requestedWidth) {
        return requestedWidth == 2048 ? 2048 : requestedWidth <= 240 ? 240 : requestedWidth <= 480 ? 480 : 640;
    }

    private Path cachedPath(long versionId, int width, boolean video) {
        return thumbDir.resolve(versionId + "_" + width + (video ? "" : "_" + IMAGE_CACHE_REVISION) + ".jpg");
    }

    public Optional<Path> findCached(long versionId, int requestedWidth) {
        Path cached = cachedPath(versionId, normalizedWidth(requestedWidth), false);
        return Files.isRegularFile(cached) ? Optional.of(cached) : Optional.empty();
    }

    public Optional<Path> getOrGenerate(long versionId, DriveModels.Content source, int requestedWidth) {
        return getOrGenerate(versionId, source.name(), source.path(), source.path().toAbsolutePath().toString(), requestedWidth);
    }

    public Optional<Path> getOrGenerateLazy(long versionId, java.util.function.Supplier<DriveModels.Content> loader, int requestedWidth) {
        return generateCached(versionId, requestedWidth, false, loader, (source, target, width) ->
                generate(source.name(), source.path(), source.path().toAbsolutePath().toString(), target, width));
    }

    public Optional<Path> getOrGenerateVideo(long versionId, String fileName, String input, int requestedWidth) {
        return getOrGenerate(versionId, "video.mp4", null, input, requestedWidth);
    }

    public Optional<Path> getOrRequestVideo(long versionId, String fileName, String input, int requestedWidth) {
        int width = requestedWidth <= 240 ? 240 : requestedWidth <= 480 ? 480 : 640;
        Path cached = thumbDir.resolve(versionId + "_" + width + ".jpg");
        if (Files.isRegularFile(cached)) return Optional.of(cached);
        boolean remote = input.startsWith("http://") || input.startsWith("https://");
        if (remote && videoCooldown.getOrDefault(cached, 0L) > System.nanoTime()) return Optional.empty();
        if (pendingVideo.add(cached)) {
            try {
                videoWorkers.execute(() -> {
                    try {
                        if (getOrGenerateVideo(versionId, fileName, input, width).isEmpty()) {
                            if (videoCooldown.size() > 500) {
                                long nowNano = System.nanoTime();
                                videoCooldown.entrySet().removeIf(e -> e.getValue() <= nowNano);
                            }
                            videoCooldown.put(cached, System.nanoTime() + TimeUnit.SECONDS.toNanos(15));
                        }
                    } finally { pendingVideo.remove(cached); }
                });
            } catch (java.util.concurrent.RejectedExecutionException busy) {
                pendingVideo.remove(cached);
                throw busy();
            }
        }
        return Optional.empty();
    }

    /** Best-effort, post-commit derivative generation. Queue saturation never blocks uploads. */
    public void warmImage(long versionId, java.util.function.Supplier<DriveModels.Content> loader, boolean screen) {
        try {
            imageWarmWorker.execute(() -> {
                try {
                    getOrGenerateLazy(versionId, loader, 480);
                    if (screen) getOrGenerateLazy(versionId, loader, 2048);
                } catch (RuntimeException ignored) { /* lazy preview remains available */ }
            });
        } catch (java.util.concurrent.RejectedExecutionException ignored) { /* bounded queue */ }
    }

    @PreDestroy public void close() { videoWorkers.shutdownNow(); imageWarmWorker.shutdownNow(); }

    @FunctionalInterface
    private interface ContentGenerator<T> {
        Optional<Path> generate(T source, Path target, int width);
    }

    private Optional<Path> getOrGenerate(long versionId, String fileName, Path localPath, String input, int requestedWidth) {
        return generateCached(versionId, requestedWidth, VIDEO_EXTS.contains(extensionOf(fileName)), null,
                (unused, target, width) -> generate(fileName, localPath, input, target, width));
    }

    private <T> Optional<Path> generateCached(
            long versionId,
            int requestedWidth,
            boolean video,
            java.util.function.Supplier<T> preloader,
            ContentGenerator<T> generator) {
        int width = normalizedWidth(requestedWidth);
        Path cached = cachedPath(versionId, width, video);
        if (Files.isRegularFile(cached)) {
            return Optional.of(cached);
        }
        if (!admissionSlots.tryAcquire()) throw busy();
        var task = new CompletableFuture<Optional<Path>>();
        var existing = inFlight.putIfAbsent(cached, task);
        boolean acquired = false;
        try {
            if (existing != null) return existing.get(slotAcquireTimeoutSeconds + 8, TimeUnit.SECONDS);
            // Materialize remote object-storage blobs BEFORE acquiring a CPU decode slot
            // so slow S3/OSS downloads do not stall concurrent image decoders.
            T prepared = preloader != null ? preloader.get() : null;
            if (Files.isRegularFile(cached)) {
                Optional<Path> hit = Optional.of(cached);
                task.complete(hit);
                return hit;
            }
            acquired = generationSlots.tryAcquire(slotAcquireTimeoutSeconds, TimeUnit.SECONDS);
            if (!acquired) throw busy();
            // Another generation may have completed between the first cache check and admission.
            Optional<Path> result = Files.isRegularFile(cached)
                    ? Optional.of(cached) : generator.generate(prepared, cached, width);
            task.complete(result);
            return result;
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            task.completeExceptionally(e);
            throw busy();
        } catch (TimeoutException e) {
            throw busy();
        } catch (ExecutionException e) {
            if (e.getCause() instanceof RuntimeException cause) throw cause;
            if (e.getCause() instanceof Error cause) throw cause;
            throw busy();
        } catch (RuntimeException | Error e) {
            task.completeExceptionally(e);
            throw e;
        } finally {
            if (acquired) generationSlots.release();
            if (existing == null) inFlight.remove(cached, task);
            admissionSlots.release();
        }
    }

    private static BizException busy() {
        return new BizException(HttpStatus.SERVICE_UNAVAILABLE, 503, "缩略图生成繁忙，请稍后重试");
    }

    private Optional<Path> generate(String fileName, Path localPath, String input, Path cached, int width) {
        String ext = extensionOf(fileName);
        if (IMAGE_EXTS.contains(ext)) {
            return localPath == null ? Optional.empty() : generateImageThumb(localPath, cached, width);
        }
        if (VIDEO_EXTS.contains(ext)) {
            return generateVideoPoster(input, cached, width);
        }
        if (AUDIO_EXTS.contains(ext)) {
            return localPath == null ? Optional.empty() : generateAudioCover(localPath, cached, width);
        }
        if ("pdf".equals(ext)) {
            return localPath == null ? Optional.empty() : generatePdfThumb(localPath, cached, width);
        }
        if ("pptx".equals(ext)) {
            return localPath == null ? Optional.empty() : generatePptxThumb(localPath, cached, width);
        }
        if ("docx".equals(ext)) {
            return localPath == null ? Optional.empty() : generateDocxThumb(localPath, cached, width);
        }
        if (SHEET_EXTS.contains(ext)) {
            return localPath == null ? Optional.empty() : generateSheetThumb(localPath, ext, cached, width);
        }
        if ("zip".equals(ext)) {
            return localPath == null ? Optional.empty() : generateZipThumb(localPath, cached, width);
        }
        if (CODE_EXTS.contains(ext)) {
            return localPath == null ? Optional.empty() : generateTextCardThumb(localPath, ext.toUpperCase(Locale.ROOT), cached, width, true);
        }
        if (TEXT_EXTS.contains(ext)) {
            return localPath == null ? Optional.empty() : generateTextCardThumb(localPath, ext.toUpperCase(Locale.ROOT), cached, width, false);
        }
        return Optional.empty();
    }

    Optional<Path> generateImageThumb(Path src, Path target, int maxWidth) {
        String ext = src.getFileName() == null ? "" : extensionOf(src.getFileName().toString());
        if (RAW_IMAGE_EXTS.contains(ext) || isTiffOrRawContainer(src)) {
            Optional<Path> rawPreview = generateRawPreview(src, target, maxWidth);
            if (rawPreview.isPresent()) return rawPreview;
        }
        if (HEIF_IMAGE_EXTS.contains(ext) || isHeifContainer(src)) {
            Optional<Path> heifPreview = generateHeifPreview(src, target, maxWidth);
            if (heifPreview.isPresent()) return heifPreview;
        }
        try (ImageInputStream input = ImageIO.createImageInputStream(src.toFile())) {
            if (input == null) return Optional.empty();
            var readers = ImageIO.getImageReaders(input);
            if (!readers.hasNext()) {
                // ImageIO 不原生支持 webp / heic / avif 等格式时，回退到 FFmpeg 转换
                int orientation = jpegOrientation(src);
                if (orientation == 1) return runFfmpegFrame(src, target, List.of(
                        ffmpegBin, "-loglevel", "error", "-y", "-i", src.toAbsolutePath().toString(),
                        "-vframes", "1", "-vf", "scale='min(" + maxWidth + ",iw)':-2"));
                Path raw = Files.createTempFile(thumbDir, "orientation-", ".tmp.jpg");
                try {
                    if (runFfmpegFrame(src, raw, List.of(ffmpegBin, "-loglevel", "error", "-y", "-noautorotate",
                            "-i", src.toAbsolutePath().toString(), "-vframes", "1",
                            "-vf", "scale=w='min(" + (maxWidth * 2) + ",iw)':h='min(" + (maxWidth * 2) + ",ih)':force_original_aspect_ratio=decrease")).isEmpty())
                        return Optional.empty();
                    BufferedImage image = ImageIO.read(raw.toFile());
                    if (image == null) return Optional.empty();
                    try {
                        BufferedImage oriented = orientJpeg(image, orientation);
                        try { return writeScaledJpeg(oriented, target, maxWidth); }
                        finally { if (oriented != image) oriented.flush(); }
                    } finally { image.flush(); }
                } finally { Files.deleteIfExists(raw); }
            }
            ImageReader reader = readers.next();
            try {
                reader.setInput(input, true, true);
                int orientation = jpegOrientation(src);
                BufferedImage img = readSampledImage(reader, maxWidth, orientation);
                if (img == null) return Optional.empty();
                try {
                    BufferedImage oriented = orientJpeg(img, orientation);
                    try { return writeScaledJpeg(oriented, target, maxWidth); }
                    finally { if (oriented != img) oriented.flush(); }
                } finally {
                    img.flush();
                }
            } finally {
                reader.dispose();
            }
        } catch (Exception e) {
            return Optional.empty();
        }
    }

    /**
     * 使用 libheif 的 heif-convert 解码 iPhone HEIC/HEIF/HIF（含多瓦片网格与 10-bit HDR）。
     * 若容器含多帧/辅助图，heif-convert 会生成 base-1.jpg 等文件，自动择优取主图并清理临时文件。
     */
    private Optional<Path> generateHeifPreview(Path src, Path target, int maxWidth) {
        if (heifConvertBin == null || heifConvertBin.isBlank()) return Optional.empty();
        Path workDir = null;
        try {
            workDir = Files.createTempDirectory(thumbDir, "heif-");
            Path outBase = workDir.resolve("decoded.jpg");
            Process proc = new ProcessBuilder(
                    heifConvertBin, "-q", "90",
                    src.toAbsolutePath().toString(),
                    outBase.toAbsolutePath().toString()
            ).redirectErrorStream(true).redirectOutput(ProcessBuilder.Redirect.DISCARD).start();
            boolean finished = proc.waitFor(35, TimeUnit.SECONDS);
            if (!finished) {
                proc.destroyForcibly();
                return Optional.empty();
            }
            if (proc.exitValue() != 0) return Optional.empty();
            Path decoded = Files.isRegularFile(outBase) && Files.size(outBase) > 0 ? outBase : null;
            if (decoded == null) {
                Path firstMulti = workDir.resolve("decoded-1.jpg");
                if (Files.isRegularFile(firstMulti) && Files.size(firstMulti) > 0) {
                    decoded = firstMulti;
                } else {
                    try (var stream = Files.list(workDir)) {
                        decoded = stream
                                .filter(p -> p.getFileName().toString().endsWith(".jpg"))
                                .filter(p -> { try { return Files.size(p) > 0; } catch (IOException e) { return false; } })
                                .sorted()
                                .findFirst()
                                .orElse(null);
                    }
                }
            }
            if (decoded == null) return Optional.empty();
            int orientation = jpegOrientation(decoded);
            BufferedImage img = readSampledFile(decoded, maxWidth, orientation);
            if (img == null) return Optional.empty();
            try {
                BufferedImage oriented = orientJpeg(img, orientation);
                try {
                    return writeScaledJpeg(oriented, target, maxWidth);
                } finally {
                    if (oriented != img) oriented.flush();
                }
            } finally {
                img.flush();
            }
        } catch (Exception ignored) {
            return Optional.empty();
        } finally {
            if (workDir != null) {
                try (var stream = Files.list(workDir)) {
                    for (Path p : stream.toList()) Files.deleteIfExists(p);
                } catch (IOException ignored) { }
                try { Files.deleteIfExists(workDir); } catch (IOException ignored) { }
            }
        }
    }

    /**
     * 从 Apple ProRAW DNG 及常见相机 RAW 文件中提取最大内嵌 JPEG 预览图（纯 Java 零外部依赖，低内存流式扫描）。
     */
    Optional<Path> generateRawPreview(Path src, Path target, int maxWidth) {
        try {
            byte[] bestJpeg = extractLargestEmbeddedJpeg(src);
            if (bestJpeg == null || bestJpeg.length == 0) return Optional.empty();
            Path tmp = Files.createTempFile(thumbDir, "raw-jpeg-", ".tmp.jpg");
            try {
                Files.write(tmp, bestJpeg);
                int orientation = jpegOrientation(tmp);
                if (orientation == 1) orientation = jpegOrientation(src);
                BufferedImage img = readSampledFile(tmp, maxWidth, orientation);
                if (img == null) return Optional.empty();
                try {
                    BufferedImage oriented = orientJpeg(img, orientation);
                    try {
                        return writeScaledJpeg(oriented, target, maxWidth);
                    } finally {
                        if (oriented != img) oriented.flush();
                    }
                } finally {
                    img.flush();
                }
            } finally {
                Files.deleteIfExists(tmp);
            }
        } catch (Exception ignored) {
            return Optional.empty();
        }
    }

    private BufferedImage readSampledFile(Path imageFile, int maxWidth, int orientation) throws IOException {
        try (ImageInputStream input = ImageIO.createImageInputStream(imageFile.toFile())) {
            if (input == null) return null;
            java.util.Iterator<ImageReader> readers = ImageIO.getImageReaders(input);
            if (!readers.hasNext()) return null;
            ImageReader reader = readers.next();
            try {
                reader.setInput(input, true, true);
                return readSampledImage(reader, maxWidth, orientation);
            } finally {
                reader.dispose();
            }
        }
    }

    private static final int MAX_EMBEDDED_JPEG_BYTES = 24 * 1024 * 1024;

    static byte[] extractLargestEmbeddedJpeg(Path src) throws IOException {
        long fileSize = Files.size(src);
        if (fileSize < 16 || fileSize > 256L * 1024 * 1024) return null;
        long bestStart = -1;
        int bestLen = 0;
        try (var raf = new java.io.RandomAccessFile(src.toFile(), "r")) {
            byte[] buf = new byte[64 * 1024];
            long offset = 0;
            while (offset < fileSize) {
                raf.seek(offset);
                int n = raf.read(buf);
                if (n <= 0) break;
                for (int i = 0; i < n - 3; i++) {
                    if ((buf[i] & 0xff) == 0xff && (buf[i + 1] & 0xff) == 0xd8 && (buf[i + 2] & 0xff) == 0xff) {
                        int marker = buf[i + 3] & 0xff;
                        if (marker == 0xe0 || marker == 0xe1 || marker == 0xdb || marker == 0xc0 || marker == 0xc4 || marker == 0xfe) {
                            long start = offset + i;
                            int len = measureEmbeddedJpeg(raf, start, fileSize);
                            if (len > bestLen) {
                                bestStart = start;
                                bestLen = len;
                            }
                            if (len > 0) {
                                long nextPos = start + len;
                                if (nextPos > offset + n) {
                                    offset = nextPos - 3;
                                    i = n;
                                    break;
                                } else {
                                    i = (int) (nextPos - offset) - 1;
                                }
                            }
                        }
                    }
                }
                if (n < buf.length) break;
                offset += n - 3;
            }
            if (bestStart < 0 || bestLen < 1024) return null;
            byte[] result = new byte[bestLen];
            raf.seek(bestStart);
            raf.readFully(result);
            return result;
        }
    }

    private static int measureEmbeddedJpeg(java.io.RandomAccessFile raf, long start, long fileSize) throws IOException {
        long limit = Math.min(fileSize, start + MAX_EMBEDDED_JPEG_BYTES);
        long pos = start + 2;
        boolean sawSof = false;
        boolean sawSos = false;
        while (pos + 4 <= limit) {
            raf.seek(pos);
            int b0 = raf.read();
            if (b0 != 0xff) return 0;
            int marker = raf.read();
            while (marker == 0xff) {
                pos++;
                marker = raf.read();
            }
            if (marker < 0) return 0;
            if (marker == 0xd9) return (int) (pos - start + 2);
            if (marker == 0x01 || (marker >= 0xd0 && marker <= 0xd7)) {
                pos += 2;
                continue;
            }
            int lenHi = raf.read();
            int lenLo = raf.read();
            if (lenHi < 0 || lenLo < 0) return 0;
            int segLen = (lenHi << 8) | lenLo;
            if (segLen < 2) return 0;
            if (marker == 0xc0 || marker == 0xc1 || marker == 0xc2) sawSof = true;
            pos += 2 + segLen;
            if (marker == 0xda) {
                sawSos = true;
                break;
            }
        }
        if (!sawSof || !sawSos) return 0;
        // Scan entropy-coded data until EOI (0xFF 0xD9)
        byte[] scan = new byte[32 * 1024];
        long cur = pos;
        int prev = 0;
        while (cur < limit) {
            raf.seek(cur);
            int toRead = (int) Math.min(scan.length, limit - cur);
            int n = raf.read(scan, 0, toRead);
            if (n <= 0) return 0;
            for (int i = 0; i < n; i++) {
                int v = scan[i] & 0xff;
                if (prev == 0xff && v == 0xd9) {
                    return (int) (cur + i - start + 1);
                }
                prev = v;
            }
            cur += n;
        }
        return 0;
    }

    private static boolean isTiffOrRawContainer(Path src) {
        try (var in = Files.newInputStream(src)) {
            byte[] header = in.readNBytes(12);
            if (header.length < 4) return false;
            boolean tiffLe = header[0] == 'I' && header[1] == 'I' && header[2] == 0x2a && header[3] == 0x00;
            boolean tiffBe = header[0] == 'M' && header[1] == 'M' && header[2] == 0x00 && header[3] == 0x2a;
            boolean olympus = header[0] == 'I' && header[1] == 'I' && header[2] == 0x52 && header[3] == 0x4f;
            boolean panasonic = header[0] == 'I' && header[1] == 'I' && header[2] == 0x55 && header[3] == 0x00;
            boolean cr3 = header.length >= 12 && header[4] == 'f' && header[5] == 't' && header[6] == 'y' && header[7] == 'p'
                    && header[8] == 'c' && header[9] == 'r' && header[10] == 'x' && header[11] == ' ';
            return tiffLe || tiffBe || olympus || panasonic || cr3;
        } catch (IOException ignored) {
            return false;
        }
    }

    private static boolean isHeifContainer(Path src) {
        try (var in = Files.newInputStream(src)) {
            byte[] header = in.readNBytes(16);
            if (header.length < 12) return false;
            if (header[4] != 'f' || header[5] != 't' || header[6] != 'y' || header[7] != 'p') return false;
            String brand = new String(header, 8, 4, StandardCharsets.US_ASCII).toLowerCase(Locale.ROOT);
            return brand.startsWith("hei") || brand.startsWith("hev") || brand.equals("mif1") || brand.equals("msf1");
        } catch (IOException ignored) {
            return false;
        }
    }

    // ImageIO ignores EXIF orientation. Read bounded metadata without decoding pixels.
    private static final int MAX_EXIF_BYTES = 1024 * 1024;
    static int jpegOrientation(Path src) {
        try (var in = new java.io.DataInputStream(new java.io.BufferedInputStream(Files.newInputStream(src)))) {
            int magic = in.readUnsignedShort();
            if (magic == 0xffd8) {
                int scanned = 2;
                while (scanned < MAX_EXIF_BYTES) {
                    if (in.readUnsignedByte() != 0xff) break;
                    int marker;
                    do { marker = in.readUnsignedByte(); scanned++; } while (marker == 0xff && scanned < MAX_EXIF_BYTES);
                    if (marker == 0xda || marker == 0xd9) break;
                    if (marker == 0x01 || marker >= 0xd0 && marker <= 0xd7) continue;
                    int length = in.readUnsignedShort() - 2;
                    if (length < 0 || scanned + length > MAX_EXIF_BYTES) break;
                    byte[] data = in.readNBytes(length);
                    scanned += length + 4;
                    if (marker == 0xe1 && hasExifPrefix(data)) return tiffOrientation(data, 6);
                }
            } else if (magic == 0x4949 || magic == 0x4d4d) {
                // Raw TIFF / DNG header starts directly with II (little-endian) or MM (big-endian).
                byte[] rest = in.readNBytes(Math.min(MAX_EXIF_BYTES, 65536));
                byte[] tiff = new byte[rest.length + 2];
                tiff[0] = (byte) ((magic >> 8) & 0xff);
                tiff[1] = (byte) (magic & 0xff);
                System.arraycopy(rest, 0, tiff, 2, rest.length);
                return tiffOrientation(tiff, 0);
            } else if (magic == 0x8950 && in.readUnsignedShort() == 0x4e47 && in.readInt() == 0x0d0a1a0a) {
                // PNG eXIf carries a raw TIFF header. Skip image chunks without allocating them.
                long remaining = Files.size(src) - 8;
                for (int i = 0; i < 10000 && remaining >= 12; i++) {
                    long len = Integer.toUnsignedLong(in.readInt());
                    int type = in.readInt();
                    if (len > remaining - 12) break;
                    if (type == 0x65584966 && len <= MAX_EXIF_BYTES) return tiffOrientation(in.readNBytes((int) len), 0);
                    if (type == 0x49454e44) break;
                    in.skipNBytes(len + 4);
                    remaining -= len + 12;
                }
            } else if (magic == 0x5249 && in.readUnsignedShort() == 0x4646) {
                long riffSize = Integer.toUnsignedLong(Integer.reverseBytes(in.readInt()));
                if (in.readInt() != 0x57454250) return 1;
                long remaining = Math.min(riffSize - 4, Files.size(src) - 12);
                for (int i = 0; i < 10000 && remaining >= 8; i++) {
                    int type = in.readInt();
                    long len = Integer.toUnsignedLong(Integer.reverseBytes(in.readInt()));
                    long padded = len + (len & 1);
                    if (padded > remaining - 8) break;
                    if (type == 0x45584946 && len <= MAX_EXIF_BYTES) {
                        byte[] data = in.readNBytes((int) len);
                        return tiffOrientation(data, hasExifPrefix(data) ? 6 : 0);
                    }
                    in.skipNBytes(padded);
                    remaining -= padded + 8;
                }
            }
        } catch (IOException | RuntimeException ignored) { /* malformed EXIF is not fatal */ }
        return 1;
    }

    private static boolean hasExifPrefix(byte[] data) {
        return data.length >= 14 && data[0] == 'E' && data[1] == 'x' && data[2] == 'i' && data[3] == 'f' && data[4] == 0 && data[5] == 0;
    }

    private static int tiffOrientation(byte[] data, int start) {
        if (data.length - start < 8) return 1;
        var tiff = java.nio.ByteBuffer.wrap(data, start, data.length - start).slice();
        if (tiff.get(0) == 'I' && tiff.get(1) == 'I') tiff.order(java.nio.ByteOrder.LITTLE_ENDIAN);
        else if (tiff.get(0) != 'M' || tiff.get(1) != 'M') return 1;
        if (Short.toUnsignedInt(tiff.getShort(2)) != 42) return 1;
        int offset = tiff.getInt(4);
        if (offset < 8 || offset > tiff.limit() - 2) return 1;
        int count = Short.toUnsignedInt(tiff.getShort(offset));
        for (int i = 0; i < count; i++) {
            long entry = offset + 2L + i * 12L;
            if (entry + 12 > tiff.limit()) break;
            int pos = (int) entry;
            if (Short.toUnsignedInt(tiff.getShort(pos)) == 0x112
                    && Short.toUnsignedInt(tiff.getShort(pos + 2)) == 3 && tiff.getInt(pos + 4) == 1) {
                int value = Short.toUnsignedInt(tiff.getShort(pos + 8));
                return value >= 1 && value <= 8 ? value : 1;
            }
        }
        return 1;
    }

    static BufferedImage orientJpeg(BufferedImage image, int orientation) {
        if (orientation <= 1 || orientation > 8) return image;
        int w = image.getWidth(), h = image.getHeight();
        var transform = switch (orientation) {
            case 2 -> new java.awt.geom.AffineTransform(-1, 0, 0, 1, w, 0);
            case 3 -> new java.awt.geom.AffineTransform(-1, 0, 0, -1, w, h);
            case 4 -> new java.awt.geom.AffineTransform(1, 0, 0, -1, 0, h);
            case 5 -> new java.awt.geom.AffineTransform(0, 1, 1, 0, 0, 0);
            case 6 -> new java.awt.geom.AffineTransform(0, 1, -1, 0, h, 0);
            case 7 -> new java.awt.geom.AffineTransform(0, -1, -1, 0, h, w);
            default -> new java.awt.geom.AffineTransform(0, -1, 1, 0, 0, w);
        };
        var result = new BufferedImage(orientation >= 5 ? h : w, orientation >= 5 ? w : h, BufferedImage.TYPE_INT_RGB);
        var graphics = result.createGraphics();
        try { graphics.drawImage(image, transform, null); }
        finally { graphics.dispose(); }
        return result;
    }

    static BufferedImage readSampledImage(ImageReader reader, int maxWidth) throws IOException {
        return readSampledImage(reader, maxWidth, 1);
    }

    static BufferedImage readSampledImage(ImageReader reader, int maxWidth, int orientation) throws IOException {
        int w = reader.getWidth(0);
        int h = reader.getHeight(0);
        if (w <= 0 || h <= 0 || (long) w * h > MAX_IMAGE_PIXELS) return null;
        // Preserve the requested width for ordinary portraits; bound tall images too.
        // Subsample according to the displayed axes, not the encoded sensor axes.
        int displayWidth = orientation >= 5 && orientation <= 8 ? h : w;
        int displayHeight = orientation >= 5 && orientation <= 8 ? w : h;
        int sample = Math.max(1, Math.max(displayWidth / maxWidth, displayHeight / (maxWidth * 2)));
        var param = reader.getDefaultReadParam();
        param.setSourceSubsampling(sample, sample, 0, 0);
        return reader.read(0, param);
    }

    private Optional<Path> generateVideoPoster(Path src, Path target, int maxWidth) {
        return generateVideoPoster(src.toAbsolutePath().toString(), target, maxWidth);
    }

    private Optional<Path> generateVideoPoster(String input, Path target, int maxWidth) {
        // 先用快速前置 -ss 00:00:01 跳过黑帧，不足 1 秒的短视频再回退到 0 秒抽帧
        Optional<Path> at1s = runFfmpegFrame(input, target, List.of(
                ffmpegBin, "-loglevel", "error", "-y", "-ss", "00:00:01", "-i", input,
                "-vframes", "1", "-vf", "scale='min(" + maxWidth + ",iw)':-2"));
        if (at1s.isPresent()) return at1s;
        return runFfmpegFrame(input, target, List.of(
                ffmpegBin, "-loglevel", "error", "-y", "-i", input,
                "-vframes", "1", "-vf", "scale='min(" + maxWidth + ",iw)':-2"));
    }

    private Optional<Path> generateAudioCover(Path src, Path target, int maxWidth) {
        return runFfmpegFrame(src, target, List.of(
                ffmpegBin, "-loglevel", "error", "-y", "-i", src.toAbsolutePath().toString(),
                "-an", "-vcodec", "mjpeg", "-vframes", "1", "-vf", "scale='min(" + maxWidth + ",iw)':-2"));
    }

    private Optional<Path> runFfmpegFrame(Path src, Path target, List<String> baseCmd) {
        return runFfmpegFrame(src.toAbsolutePath().toString(), target, baseCmd);
    }

    private Optional<Path> runFfmpegFrame(String input, Path target, List<String> baseCmd) {
        try {
            Path tmp = Files.createTempFile(thumbDir, "ff-", ".tmp.jpg");
            try {
                List<String> cmd = new ArrayList<>(baseCmd);
                if (input.startsWith("http://") || input.startsWith("https://")) {
                    int inputIndex = cmd.indexOf("-i");
                    if (inputIndex >= 0) {
                        cmd.addAll(inputIndex, List.of("-protocol_whitelist", "http,https,tcp,tls", "-rw_timeout", "15000000"));
                    }
                }
                cmd.add(tmp.toAbsolutePath().toString());
                // 必须丢弃/消费子进程输出，否则 Windows/Linux 管道缓冲区写满会导致 FFmpeg 死锁超时
                Process proc = new ProcessBuilder(cmd)
                        .redirectOutput(ProcessBuilder.Redirect.DISCARD)
                        .redirectError(ProcessBuilder.Redirect.DISCARD)
                        .start();
                boolean ok = proc.waitFor(25, TimeUnit.SECONDS);
                if (!ok) {
                    proc.destroyForcibly();
                    return Optional.empty();
                }
                if (proc.exitValue() == 0 && Files.isRegularFile(tmp) && Files.size(tmp) > 0) {
                    if (quota != null) quota.publish(com.wanyue.cloud.modules.ops.DiskCacheQuota.Kind.THUMBS, tmp, target);
                    else Files.move(tmp, target, StandardCopyOption.REPLACE_EXISTING);
                    return Optional.of(target);
                }
                return Optional.empty();
            } finally {
                Files.deleteIfExists(tmp);
            }
        } catch (Exception e) {
            return Optional.empty();
        }
    }

    private Optional<Path> generatePdfThumb(Path src, Path target, int maxWidth) {
        try {
            if (Files.size(src) > MAX_PDF_BYTES) return Optional.empty();
            try (PDDocument doc = Loader.loadPDF(src.toFile())) {
                if (doc.getNumberOfPages() <= 0) return Optional.empty();
                PDFRenderer renderer = new PDFRenderer(doc);
                BufferedImage page = renderer.renderImageWithDPI(0, 96f, ImageType.RGB);
                return writeScaledJpeg(page, target, maxWidth);
            }
        } catch (Exception e) {
            return Optional.empty();
        }
    }

    private Optional<Path> generatePptxThumb(Path src, Path target, int maxWidth) {
        try {
            if (Files.size(src) > MAX_OFFICE_BYTES) return Optional.empty();
            try (InputStream in = Files.newInputStream(src); XMLSlideShow ppt = new XMLSlideShow(in)) {
                List<XSLFSlide> slides = ppt.getSlides();
                if (slides.isEmpty()) return Optional.empty();
                Dimension2D pageSize = ppt.getPageSize();
                double pw = Math.max(1.0, pageSize.getWidth());
                double ph = Math.max(1.0, pageSize.getHeight());
                double scale = maxWidth / pw;
                int maxH = Math.max(maxWidth, maxWidth * 2);
                if (ph * scale > maxH) {
                    scale = maxH / ph;
                }
                int w = Math.max(1, (int) Math.round(pw * scale));
                int h = Math.max(1, (int) Math.round(ph * scale));
                BufferedImage img = new BufferedImage(w, h, BufferedImage.TYPE_INT_RGB);
                Graphics2D g = img.createGraphics();
                try {
                    enableQualityHints(g);
                    g.setColor(Color.WHITE);
                    g.fillRect(0, 0, w, h);
                    g.scale(scale, scale);
                    slides.get(0).draw(g);
                } finally {
                    g.dispose();
                }
                return writeJpeg(img, target);
            }
        } catch (Exception e) {
            return Optional.empty();
        }
    }

    private Optional<Path> generateDocxThumb(Path src, Path target, int maxWidth) {
        try {
            if (Files.size(src) > MAX_OFFICE_BYTES) return Optional.empty();
            List<String> lines = new ArrayList<>();
            try (InputStream in = Files.newInputStream(src); XWPFDocument doc = new XWPFDocument(in)) {
                for (XWPFParagraph p : doc.getParagraphs()) {
                    String text = p.getText();
                    if (text == null) continue;
                    String cleaned = text.replaceAll("\\s+", " ").trim();
                    if (cleaned.isEmpty()) continue;
                    lines.add(cleaned);
                    if (lines.size() >= 18) break;
                }
            }
            if (lines.isEmpty()) lines.add("(空文档)");
            return renderDocumentCard("DOCX", new Color(37, 99, 235), lines, target, maxWidth, false);
        } catch (Exception e) {
            return Optional.empty();
        }
    }

    private Optional<Path> generateSheetThumb(Path src, String ext, Path target, int maxWidth) {
        try {
            if (Files.size(src) > MAX_OFFICE_BYTES) return Optional.empty();
            List<List<String>> rows = new ArrayList<>();
            int maxCols = 5;
            int maxRows = 10;
            if ("csv".equals(ext)) {
                try (BufferedReader br = Files.newBufferedReader(src, StandardCharsets.UTF_8)) {
                    String line;
                    while ((line = br.readLine()) != null && rows.size() < maxRows) {
                        String[] parts = line.split(",", -1);
                        List<String> cells = new ArrayList<>();
                        for (int c = 0; c < Math.min(maxCols, parts.length); c++) {
                            cells.add(parts[c].replace("\"", "").trim());
                        }
                        rows.add(cells);
                    }
                }
            } else {
                try (InputStream in = Files.newInputStream(src); Workbook wb = WorkbookFactory.create(in)) {
                    if (wb.getNumberOfSheets() <= 0) return Optional.empty();
                    Sheet sheet = wb.getSheetAt(0);
                    DataFormatter fmt = new DataFormatter();
                    int lastRow = Math.min(sheet.getLastRowNum(), maxRows - 1);
                    for (int r = 0; r <= lastRow; r++) {
                        Row row = sheet.getRow(r);
                        List<String> cells = new ArrayList<>();
                        for (int c = 0; c < maxCols; c++) {
                            Cell cell = row == null ? null : row.getCell(c);
                            cells.add(cell == null ? "" : fmt.formatCellValue(cell).trim());
                        }
                        rows.add(cells);
                    }
                }
            }
            if (rows.isEmpty()) return Optional.empty();

            int w = Math.max(240, maxWidth);
            int h = (int) Math.round(w * 0.75);
            BufferedImage img = new BufferedImage(w, h, BufferedImage.TYPE_INT_RGB);
            Graphics2D g = img.createGraphics();
            try {
                enableQualityHints(g);
                g.setColor(new Color(250, 252, 250));
                g.fillRect(0, 0, w, h);

                int topBarH = 26;
                g.setColor(new Color(22, 163, 74));
                g.fillRect(0, 0, w, topBarH);
                g.setColor(Color.WHITE);
                g.setFont(new Font(Font.SANS_SERIF, Font.BOLD, 11));
                g.drawString(ext.toUpperCase(Locale.ROOT) + " 表格预览", 10, 17);

                int pad = 8;
                int tableW = w - pad * 2;
                int tableH = h - topBarH - pad * 2;
                int colCount = Math.max(2, Math.min(maxCols, rows.stream().mapToInt(List::size).max().orElse(4)));
                int rowCount = Math.min(maxRows, Math.max(6, rows.size()));
                int colW = tableW / colCount;
                int rowH = Math.max(16, tableH / rowCount);

                g.setFont(new Font(Font.SANS_SERIF, Font.PLAIN, 10));
                for (int r = 0; r < rowCount; r++) {
                    int y = topBarH + pad + r * rowH;
                    if (y + rowH > h - pad) break;
                    if (r == 0) {
                        g.setColor(new Color(220, 252, 231));
                        g.fillRect(pad, y, colW * colCount, rowH);
                    } else if (r % 2 == 0) {
                        g.setColor(new Color(248, 250, 252));
                        g.fillRect(pad, y, colW * colCount, rowH);
                    }
                    List<String> rowData = r < rows.size() ? rows.get(r) : List.of();
                    for (int c = 0; c < colCount; c++) {
                        int x = pad + c * colW;
                        g.setColor(new Color(226, 232, 240));
                        g.drawRect(x, y, colW, rowH);
                        String val = c < rowData.size() ? rowData.get(c) : "";
                        if (!val.isEmpty()) {
                            g.setColor(r == 0 ? new Color(20, 83, 45) : new Color(51, 65, 85));
                            g.drawString(truncateToWidth(g, val, colW - 8), x + 4, y + rowH - 5);
                        }
                    }
                }
            } finally {
                g.dispose();
            }
            return writeJpeg(img, target);
        } catch (Exception e) {
            return Optional.empty();
        }
    }

    private Optional<Path> generateZipThumb(Path src, Path target, int maxWidth) {
        try {
            List<String> entries = new ArrayList<>();
            int total = 0;
            try (ZipFile zip = new ZipFile(src.toFile())) {
                Enumeration<? extends ZipEntry> en = zip.entries();
                while (en.hasMoreElements() && total < 500) {
                    ZipEntry e = en.nextElement();
                    total++;
                    if (entries.size() < 12) {
                        entries.add((e.isDirectory() ? "[目录] " : "· ") + e.getName());
                    }
                }
                boolean hasMore = en.hasMoreElements();
                if (entries.isEmpty()) entries.add("(空压缩包)");
                return renderDocumentCard("ZIP · " + total + (hasMore ? "+" : "") + " 项", new Color(217, 119, 6), entries, target, maxWidth, false);
            }
        } catch (Exception e) {
            return Optional.empty();
        }
    }

    private Optional<Path> generateTextCardThumb(Path src, String badge, Path target, int maxWidth, boolean darkCode) {
        try {
            byte[] buf = new byte[4096];
            int read;
            try (InputStream in = Files.newInputStream(src)) {
                read = in.read(buf);
            }
            if (read <= 0) return Optional.empty();
            String text = new String(buf, 0, read, StandardCharsets.UTF_8);
            List<String> lines = new ArrayList<>();
            for (String raw : text.split("\\r?\\n")) {
                String clean = raw.replace("\t", "  ");
                lines.add(clean);
                if (lines.size() >= 15) break;
            }
            Color accent = darkCode ? new Color(99, 102, 241) : new Color(71, 85, 105);
            return renderDocumentCard(badge, accent, lines, target, maxWidth, darkCode);
        } catch (Exception e) {
            return Optional.empty();
        }
    }

    private Optional<Path> renderDocumentCard(String badge, Color accent, List<String> lines, Path target, int maxWidth, boolean dark) throws IOException {
        int w = Math.max(240, maxWidth);
        int h = (int) Math.round(w * 0.75);
        BufferedImage img = new BufferedImage(w, h, BufferedImage.TYPE_INT_RGB);
        Graphics2D g = img.createGraphics();
        try {
            enableQualityHints(g);
            g.setColor(dark ? new Color(24, 24, 27) : new Color(252, 252, 253));
            g.fillRect(0, 0, w, h);

            int headerH = 26;
            g.setColor(dark ? new Color(39, 39, 42) : new Color(241, 245, 249));
            g.fillRect(0, 0, w, headerH);
            g.setColor(accent);
            g.fillRect(0, 0, w, 3);

            if (dark) {
                g.setColor(new Color(239, 68, 68));
                g.fillOval(10, 10, 7, 7);
                g.setColor(new Color(245, 158, 11));
                g.fillOval(22, 10, 7, 7);
                g.setColor(new Color(34, 197, 94));
                g.fillOval(34, 10, 7, 7);
            }
            g.setFont(new Font(Font.SANS_SERIF, Font.BOLD, 10));
            FontMetrics fmBadge = g.getFontMetrics();
            int bw = fmBadge.stringWidth(badge) + 12;
            int bx = w - bw - 8;
            g.setColor(accent);
            g.fillRoundRect(bx, 6, bw, 15, 6, 6);
            g.setColor(Color.WHITE);
            g.drawString(badge, bx + 6, 17);

            g.setFont(new Font(dark ? Font.MONOSPACED : Font.SANS_SERIF, Font.PLAIN, 11));
            g.setColor(dark ? new Color(228, 228, 231) : new Color(30, 41, 59));
            int y = headerH + 18;
            int lineH = 15;
            int maxTextW = w - 20;
            for (String line : lines) {
                if (y > h - 8) break;
                g.drawString(truncateToWidth(g, line, maxTextW), 10, y);
                y += lineH;
            }
        } finally {
            g.dispose();
        }
        return writeJpeg(img, target);
    }

    private static void enableQualityHints(Graphics2D g) {
        g.setRenderingHint(RenderingHints.KEY_INTERPOLATION, RenderingHints.VALUE_INTERPOLATION_BICUBIC);
        g.setRenderingHint(RenderingHints.KEY_RENDERING, RenderingHints.VALUE_RENDER_QUALITY);
        g.setRenderingHint(RenderingHints.KEY_ANTIALIASING, RenderingHints.VALUE_ANTIALIAS_ON);
        g.setRenderingHint(RenderingHints.KEY_TEXT_ANTIALIASING, RenderingHints.VALUE_TEXT_ANTIALIAS_ON);
    }

    private static String truncateToWidth(Graphics2D g, String text, int maxPx) {
        if (text == null || text.isEmpty()) return "";
        FontMetrics fm = g.getFontMetrics();
        if (fm.stringWidth(text) <= maxPx) return text;
        int end = text.length();
        while (end > 1 && fm.stringWidth(text.substring(0, end) + "…") > maxPx) {
            end--;
        }
        return text.substring(0, end) + "…";
    }

    private Optional<Path> writeScaledJpeg(BufferedImage img, Path target, int maxWidth) throws IOException {
        double ratio = Math.min(1d, Math.min((double) maxWidth / img.getWidth(), (double) maxWidth * 2 / img.getHeight()));
        int targetW = Math.max(1, (int) Math.round(img.getWidth() * ratio));
        int targetH = Math.max(1, (int) Math.round(img.getHeight() * ratio));
        BufferedImage scaled = new BufferedImage(targetW, targetH, BufferedImage.TYPE_INT_RGB);
        Graphics2D g = scaled.createGraphics();
        try {
            enableQualityHints(g);
            g.setColor(Color.WHITE);
            g.fillRect(0, 0, targetW, targetH);
            g.drawImage(img, 0, 0, targetW, targetH, null);
        } finally {
            g.dispose();
        }
        return writeJpeg(scaled, target);
    }

    private Optional<Path> writeJpeg(BufferedImage image, Path target) throws IOException {
        Path tmp = Files.createTempFile(thumbDir, "th-", ".tmp.jpg");
        try {
            ImageIO.write(image, "jpg", tmp.toFile());
            if (quota != null) quota.publish(com.wanyue.cloud.modules.ops.DiskCacheQuota.Kind.THUMBS, tmp, target);
            else Files.move(tmp, target, StandardCopyOption.REPLACE_EXISTING);
            return Optional.of(target);
        } finally {
            Files.deleteIfExists(tmp);
        }
    }

    private static String extensionOf(String name) {
        if (name == null || !name.contains(".")) return "";
        return name.substring(name.lastIndexOf('.') + 1).toLowerCase(Locale.ROOT);
    }
}
