package com.wanyue.cloud.modules.drive.preview;

import com.baomidou.mybatisplus.core.toolkit.IdWorker;
import com.wanyue.cloud.common.exception.BizException;
import com.wanyue.cloud.modules.drive.DriveModels;
import com.wanyue.cloud.modules.drive.preview.PreviewModels.*;
import jakarta.annotation.PreDestroy;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.http.HttpStatus;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;

import java.io.*;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.charset.StandardCharsets;
import java.nio.file.*;
import java.time.Duration;
import java.time.LocalDateTime;
import java.time.ZoneOffset;
import java.util.*;
import java.util.concurrent.*;

@Service
public class PreviewAssetService {
    @org.springframework.beans.factory.annotation.Autowired
    private com.wanyue.cloud.modules.ops.DiskCacheQuota quota;
    private static final Set<String> BROWSER_DIRECT_VIDEO_CODECS = Set.of("h264", "avc1", "vp8", "vp9", "av1");
    private static final Set<String> BROWSER_DIRECT_AUDIO_CODECS = Set.of("aac", "mp3", "opus", "vorbis", "flac", "");
    private static final Set<String> BROWSER_DIRECT_CONTAINERS = Set.of("mp4", "mov,mp4,m4a,3gp,3g2,mj2", "webm", "matroska,webm");

    private final JdbcTemplate db;
    private final Path previewRoot;
    private final String gotenbergUrl;
    private final String ffmpegBin;
    private final String ffprobeBin;
    private final int timeoutSeconds;
    private final long maxSourceBytes;
    @Value("${cloud.preview.video-probe-timeout-seconds:60}")
    private int videoProbeTimeoutSeconds = 60;
    @Value("${cloud.preview.video-transcode-timeout-seconds:1800}")
    private int videoTranscodeTimeoutSeconds = 1800;
    @Value("${cloud.preview.video-max-source-bytes:209715200}")
    private long videoMaxSourceBytes = 209715200L;
    private final Semaphore concurrencyGuard;
    private final Set<String> scheduledAssets = ConcurrentHashMap.newKeySet();
    private final ExecutorService executor;
    private final HttpClient httpClient;

    public PreviewAssetService(
            JdbcTemplate db,
            @Value("${cloud.storage.preview-root:data/previews}") String previewRoot,
            @Value("${cloud.preview.gotenberg-url:http://127.0.0.1:3002}") String gotenbergUrl,
            @Value("${cloud.preview.ffmpeg-bin:ffmpeg}") String ffmpegBin,
            @Value("${cloud.preview.ffprobe-bin:ffprobe}") String ffprobeBin,
            @Value("${cloud.preview.timeout-seconds:60}") int timeoutSeconds,
            @Value("${cloud.preview.max-concurrency:2}") int maxConcurrency,
            @Value("${cloud.preview.max-source-bytes:209715200}") long maxSourceBytes) throws IOException {
        this.db = db;
        this.previewRoot = Path.of(previewRoot).toAbsolutePath().normalize();
        Files.createDirectories(this.previewRoot);
        this.gotenbergUrl = gotenbergUrl.replaceAll("/+$", "");
        this.ffmpegBin = ffmpegBin;
        this.ffprobeBin = ffprobeBin;
        this.timeoutSeconds = Math.max(5, timeoutSeconds);
        this.maxSourceBytes = Math.max(1024L * 1024, maxSourceBytes);
        int pool = Math.max(1, maxConcurrency);
        this.concurrencyGuard = new Semaphore(pool);
        this.executor = new ThreadPoolExecutor(pool, pool, 0, TimeUnit.SECONDS, new ArrayBlockingQueue<>(16), r -> {
            Thread t = new Thread(r, "preview-worker");
            t.setDaemon(true);
            return t;
        });
        this.httpClient = HttpClient.newBuilder()
                .connectTimeout(Duration.ofSeconds(10))
                .build();
    }

    @PreDestroy
    public void shutdown() {
        executor.shutdownNow();
    }

    public PreviewAsset getOrTriggerAsset(long fileId, long versionId, String assetType, DriveModels.Content source) {
        return getOrTriggerAsset(fileId, versionId, assetType, source.size(), () -> source);
    }

    public PreviewAsset getOrTriggerAsset(long fileId, long versionId, String assetType, long sourceSize,
                                          java.util.function.Supplier<DriveModels.Content> source) {
        String normalizedType = normalizeAssetType(assetType);
        if (sourceSize > ("VIDEO_MP4".equals(normalizedType) ? videoMaxSourceBytes : maxSourceBytes)) {
            throw new BizException(HttpStatus.PAYLOAD_TOO_LARGE, 413, "文件体积超出在线转换上限，请下载后查看");
        }
        Optional<PreviewAsset> existing = findAsset(versionId, normalizedType);
        if (existing.isPresent()) {
            var asset = existing.get();
            if ("READY".equals(asset.status())) {
                if ("VIDEO_MP4".equals(normalizedType) && findReadyRemoteVideo(versionId).isPresent()) {
                    return asset;
                }
                try {
                    resolveReadyAssetPath(versionId, normalizedType);
                    return asset;
                } catch (BizException missing) {
                    db.update("UPDATE preview_asset SET status='PENDING',error_message=NULL,attempt_count=attempt_count+1,updated_at=UTC_TIMESTAMP(3) WHERE id=? AND status='READY'",
                            Long.parseLong(asset.id()));
                }
            }
            if ("PROCESSING".equals(asset.status())) {
                long staleSec = "OFFICE_PDF".equals(normalizedType) ? Math.max(timeoutSeconds + 60L, 300L) : (videoTranscodeTimeoutSeconds + 60L);
                db.update("UPDATE preview_asset SET status='PENDING',error_message=NULL,updated_at=UTC_TIMESTAMP(3) WHERE id=? AND status='PROCESSING' AND updated_at<TIMESTAMPADD(SECOND,-?,UTC_TIMESTAMP(3))",
                        Long.parseLong(asset.id()), staleSec);
            }
            PreviewAsset refreshed = findAsset(versionId, normalizedType).orElse(asset);
            if ("PENDING".equals(refreshed.status())) {
                submitAsync(refreshed.id(), versionId, normalizedType, source);
            }
            return refreshed;
        }
        long id = IdWorker.getId();
        db.update(
                "INSERT IGNORE INTO preview_asset(id, file_id, version_id, asset_type, status, attempt_count) VALUES (?, ?, ?, ?, 'PENDING', 1)",
                id, fileId, versionId, normalizedType);
        PreviewAsset current = findAsset(versionId, normalizedType)
                .orElseThrow(() -> BizException.notFound("预览派生记录创建失败"));
        if ("PENDING".equals(current.status())) {
            submitAsync(current.id(), versionId, normalizedType, source);
        }
        return current;
    }

    public PreviewAsset retryAsset(long fileId, long versionId, String assetType, DriveModels.Content source) {
        return retryAsset(fileId, versionId, assetType, source.size(), () -> source);
    }

    public PreviewAsset retryAsset(long fileId, long versionId, String assetType, long sourceSize,
                                   java.util.function.Supplier<DriveModels.Content> source) {
        String normalizedType = normalizeAssetType(assetType);
        Optional<PreviewAsset> existing = findAsset(versionId, normalizedType);
        if (existing.isEmpty()) {
            return getOrTriggerAsset(fileId, versionId, normalizedType, sourceSize, source);
        }
        PreviewAsset asset = existing.get();
        if (sourceSize > ("VIDEO_MP4".equals(normalizedType) ? videoMaxSourceBytes : maxSourceBytes)) throw new BizException(HttpStatus.PAYLOAD_TOO_LARGE, 413, "文件体积超出在线转换上限，请下载后查看");
        if ("LIVE_PHOTO_MP4".equals(normalizedType) && "READY".equals(asset.status()))
            return getOrTriggerAsset(fileId, versionId, normalizedType, sourceSize, source);
        if ("READY".equals(asset.status()) || "PROCESSING".equals(asset.status())) {
            return asset;
        }
        db.update(
                "UPDATE preview_asset SET status='PENDING', error_message=NULL, attempt_count=attempt_count+1, updated_at=UTC_TIMESTAMP(3) WHERE id=?",
                Long.parseLong(asset.id()));
        submitAsync(asset.id(), versionId, normalizedType, source);
        return findAsset(versionId, normalizedType).orElse(asset);
    }

    public Path resolveReadyAssetPath(long versionId, String assetType) {
        String normalizedType = normalizeAssetType(assetType);
        var rows = db.queryForList(
                "SELECT status, storage_key FROM preview_asset WHERE version_id=? AND asset_type=?",
                versionId, normalizedType);
        if (rows.isEmpty() || !"READY".equals(rows.get(0).get("status"))) {
            throw BizException.notFound("预览派生资源尚未就绪");
        }
        String key = String.valueOf(rows.get(0).get("storage_key"));
        Path resolved = previewRoot.resolve(key).normalize();
        if (!resolved.startsWith(previewRoot) || !Files.isRegularFile(resolved)) {
            throw BizException.notFound("预览派生文件不存在");
        }
        return resolved;
    }

    public record RemotePreviewRef(long profileId, String storageKey, long sizeBytes) {}

    public Optional<RemotePreviewRef> findReadyRemoteVideo(long versionId) {
        var rows = db.queryForList(
                "SELECT storage_profile_id, storage_key, size_bytes FROM preview_asset "
                        + "WHERE version_id=? AND asset_type='VIDEO_MP4' AND status='READY' "
                        + "AND storage_profile_id IS NOT NULL AND storage_key IS NOT NULL",
                versionId);
        if (rows.isEmpty()) return Optional.empty();
        var row = rows.get(0);
        return Optional.of(new RemotePreviewRef(
                ((Number) row.get("storage_profile_id")).longValue(),
                String.valueOf(row.get("storage_key")),
                row.get("size_bytes") == null ? 0L : ((Number) row.get("size_bytes")).longValue()));
    }

    public void registerClientRemoteVideo(long fileId, long versionId, long profileId, String storageKey, long sizeBytes) {
        long id = IdWorker.getId();
        db.update(
                "INSERT INTO preview_asset(id, file_id, version_id, asset_type, status, mime_type, storage_key, storage_profile_id, size_bytes, error_message, attempt_count, updated_at) "
                        + "VALUES (?, ?, ?, 'VIDEO_MP4', 'READY', 'video/mp4', ?, ?, ?, NULL, 1, UTC_TIMESTAMP(3)) "
                        + "ON DUPLICATE KEY UPDATE status='READY', mime_type='video/mp4', storage_key=VALUES(storage_key), "
                        + "storage_profile_id=VALUES(storage_profile_id), size_bytes=VALUES(size_bytes), error_message=NULL, updated_at=UTC_TIMESTAMP(3)",
                id, fileId, versionId, storageKey, profileId, sizeBytes);
    }

    public boolean hasReadyVideo(long versionId) {
        var asset = findAsset(versionId, "VIDEO_MP4");
        if (asset.isEmpty() || !"READY".equals(asset.get().status())) return false;
        try { resolveReadyAssetPath(versionId, "VIDEO_MP4"); return true; }
        catch (BizException missing) { return false; }
    }

    public VideoProbe probeVideo(DriveModels.Content source) {
        return probeInput(source.path().toAbsolutePath().toString(), source.name());
    }

    public VideoProbe probeInput(String input, String fileName) {
        return probeInput(input, fileName, true, videoProbeTimeoutSeconds);
    }

    public VideoProbe probeStreamingInput(String input, String fileName, boolean fragmented) {
        return probeInput(input, fileName, !fragmented, 15);
    }

    private VideoProbe probeInput(String input, String fileName, boolean seekable, int timeout) {
        String ext = extensionOf(fileName);
        boolean remote = input.startsWith("https://") || input.startsWith("http://");
        Process process = null;
        try {
            var command = new ArrayList<>(List.of(
                    ffprobeBin,
                    "-v", "error",
                    "-protocol_whitelist", remote ? "http,https,tcp,tls,httpproxy" : "file",
                    "-format_whitelist", "mov,matroska,webm,avi,mpegts,mpeg,mpegvideo,flv,ogg,asf,mxf,rm,dv,h264,hevc,av1,m4v,nut,h263,mjpeg,mp3,aac,wav,flac",
                    "-rw_timeout", "30000000",
                    "-probesize", "5242880",
                    "-analyzeduration", "5000000",
                    "-print_format", "json",
                    "-show_format",
                    "-show_streams"));
            if (remote) command.addAll(List.of("-seekable", seekable ? "1" : "0", "-multiple_requests", "0"));
            command.add(input);
            try {
                process = new ProcessBuilder(command).start();
            } catch (IOException e) {
                return probeFailure(ext, "FFprobe 未安装或后端进程无法执行，请检查 FFprobe 路径");
            }
            Process running = process;
            ByteArrayOutputStream stdout = new ByteArrayOutputStream();
            Thread reader = new Thread(() -> {
                try (InputStream in = running.getInputStream()) {
                    in.transferTo(stdout);
                } catch (IOException ignored) {}
            });
            var stderr = new ByteArrayOutputStream();
            Thread errorReader = new Thread(() -> {
                try (InputStream in = running.getErrorStream()) {
                    stderr.write(in.readNBytes(16 * 1024));
                    in.transferTo(OutputStream.nullOutputStream());
                } catch (IOException ignored) {}
            });
            reader.start();
            errorReader.start();
            boolean finished = process.waitFor(Math.max(5, timeout), TimeUnit.SECONDS);
            if (!finished) {
                process.destroyForcibly();
                return probeFailure(ext, "FFprobe 视频探测超时，请检查存储网络或使用兼容播放");
            }
            reader.join(2000);
            errorReader.join(2000);
            if (process.exitValue() != 0) {
                return probeFailure(ext, probeErrorReason(stderr.toString(StandardCharsets.UTF_8), remote));
            }
            return parseFfprobeJson(stdout.toString(StandardCharsets.UTF_8), ext);
        } catch (Exception e) {
            if (e instanceof InterruptedException) Thread.currentThread().interrupt();
            return probeFailure(ext, "视频探测未完成，请使用兼容播放或检查原文件");
        } finally {
            if (process != null && process.isAlive()) process.destroyForcibly();
        }
    }

    private static VideoProbe probeFailure(String ext, String reason) {
        return new VideoProbe(ext, "", "", 0, 0, 0, 0, "UNKNOWN", reason, "FAILED");
    }

    // Do not expose stderr verbatim: FFprobe may include the signed object URL.
    static String probeErrorReason(String stderr, boolean remote) {
        String error = stderr.toLowerCase(Locale.ROOT);
        if (error.contains("403") || error.contains("401") || error.contains("access denied"))
            return "远程视频访问被拒绝，请检查存储签名和权限";
        if (error.contains("timed out") || error.contains("timeout"))
            return "FFprobe 读取视频超时，请检查存储网络";
        if (error.contains("moov atom not found") || error.contains("invalid data"))
            return "视频容器无法解析，请检查原文件完整性或使用兼容播放";
        if (error.contains("not on whitelist"))
            return "FFprobe 视频格式或网络协议不受当前预览配置支持";
        return remote ? "FFprobe 无法读取远程视频，请检查后端网络、TLS 或视频格式"
                : "FFprobe 无法解析本地视频，请检查视频格式和完整性";
    }

    public static VideoProbe decideVideoStrategy(
            String container, String videoCodec, String audioCodec,
            double durationSeconds, int width, int height, long bitrate) {
        String c = container == null ? "" : container.toLowerCase(Locale.ROOT);
        String vc = videoCodec == null ? "" : videoCodec.toLowerCase(Locale.ROOT);
        String ac = audioCodec == null ? "" : audioCodec.toLowerCase(Locale.ROOT);

        boolean webContainer = BROWSER_DIRECT_CONTAINERS.contains(c) || c.contains("mp4") || c.contains("webm");
        boolean webVideo = BROWSER_DIRECT_VIDEO_CODECS.contains(vc);
        boolean webAudio = BROWSER_DIRECT_AUDIO_CODECS.contains(ac);

        if (webContainer && webVideo && webAudio) {
            return new VideoProbe(c, vc, ac, durationSeconds, width, height, bitrate,
                    "DIRECT_PLAY", "编码与容器原生兼容浏览器，直接流式播放");
        }
        if ("h264".equals(vc) && ("aac".equals(ac) || ac.isEmpty())) {
            return new VideoProbe(c, vc, ac, durationSeconds, width, height, bitrate,
                    "REMUX", "视频/音频编码兼容，仅需快速转封装为 MP4");
        }
        return new VideoProbe(c, vc, ac, durationSeconds, width, height, bitrate,
                "TRANSCODE", "编码格式不兼容浏览器，需转码为 H.264/AAC MP4");
    }

    private static VideoProbe parseFfprobeJson(String json, String fallbackExt) {
        var mapper = new tools.jackson.databind.json.JsonMapper();
        var root = mapper.readTree(json);
        String container = fallbackExt;
        double duration = 0;
        long bitrate = 0;
        var format = root.get("format");
        if (format != null) {
            if (format.has("format_name")) container = format.get("format_name").asString();
            if (format.has("duration")) duration = parseDouble(format.get("duration").asString());
            if (format.has("bit_rate")) bitrate = parseLong(format.get("bit_rate").asString());
        }
        String videoCodec = "";
        String audioCodec = "";
        boolean compatiblePixels = true;
        int width = 0;
        int height = 0;
        var streams = root.get("streams");
        if (streams != null && streams.isArray()) {
            for (var s : streams) {
                String type = s.has("codec_type") ? s.get("codec_type").asString() : "";
                if ("video".equals(type) && videoCodec.isEmpty()) {
                    if (s.path("disposition").path("attached_pic").asInt(0) == 1) continue;
                    videoCodec = s.has("codec_name") ? s.get("codec_name").asString() : "";
                    String pixels = s.path("pix_fmt").asString("");
                    compatiblePixels = !"h264".equals(videoCodec) || Set.of("yuv420p", "yuvj420p").contains(pixels);
                    width = s.has("width") ? s.get("width").asInt() : 0;
                    height = s.has("height") ? s.get("height").asInt() : 0;
                } else if ("audio".equals(type) && audioCodec.isEmpty()) {
                    audioCodec = s.has("codec_name") ? s.get("codec_name").asString() : "";
                }
            }
        }
        if (!compatiblePixels) return new VideoProbe(container, videoCodec, audioCodec, duration, width, height,
                bitrate, "TRANSCODE", "视频像素格式需要转换为浏览器兼容格式", "READY", true);
        return decideVideoStrategy(container, videoCodec, audioCodec, duration, width, height, bitrate);
    }

    private void submitAsync(String assetId, long versionId, String assetType, java.util.function.Supplier<DriveModels.Content> loader) {
        if (!scheduledAssets.add(assetId)) return;
        try {
            executor.submit(() -> {
                boolean acquired = false;
                try {
                    acquired = concurrencyGuard.tryAcquire(timeoutSeconds, TimeUnit.SECONDS);
                    if (!acquired) {
                        markFailed(assetId, "转换队列繁忙，等待资源超时，请稍后重试");
                        return;
                    }
                    if (db.update("UPDATE preview_asset SET status='PROCESSING', updated_at=UTC_TIMESTAMP(3) WHERE id=? AND status='PENDING'",
                            Long.parseLong(assetId)) == 0) return;
                    DriveModels.Content source = loader.get();
                    if ("OFFICE_PDF".equals(assetType)) {
                        convertOfficeViaGotenberg(assetId, versionId, source);
                    } else if ("VIDEO_MP4".equals(assetType) || "LIVE_PHOTO_MP4".equals(assetType)) {
                        Path extracted = null;
                        try {
                            if ("LIVE_PHOTO_MP4".equals(assetType) && "IMAGE".equals(MediaTimelineService.detectMediaType(source.name(), source.mimeType()))) {
                                var segment = MotionPhotoReader.find(source.path())
                                        .orElseThrow(() -> BizException.notFound("未检测到支持的动态照片视频"));
                                extracted = Files.createTempFile(previewRoot, "motion-", ".mp4");
                                MotionPhotoReader.extract(source.path(), segment, extracted);
                                source = new DriveModels.Content(extracted, Files.size(extracted), "motion.mp4", "video/mp4");
                            }
                            transcodeVideoViaFfmpeg(assetId, versionId, source, assetType);
                        } finally {
                            if (extracted != null) Files.deleteIfExists(extracted);
                        }
                    }
                } catch (InterruptedException ie) {
                    Thread.currentThread().interrupt();
                    markFailed(assetId, "转换任务被中断");
                } catch (Exception e) {
                    markFailed(assetId, e.getMessage() == null ? "预览转换失败" : e.getMessage());
                } finally {
                    if (acquired) concurrencyGuard.release();
                    scheduledAssets.remove(assetId);
                }
            });
        } catch (RejectedExecutionException busy) {
            db.update("UPDATE preview_asset SET status='FAILED', error_message=?, updated_at=UTC_TIMESTAMP(3) WHERE id=? AND status='PENDING'",
                    "预览转换队列繁忙，请稍后重试", Long.parseLong(assetId));
            scheduledAssets.remove(assetId);
        }
    }

    private void convertOfficeViaGotenberg(String assetId, long versionId, DriveModels.Content source) throws Exception {
        String boundary = "----CloudlaneGotenberg" + UUID.randomUUID().toString().replace("-", "");
        Files.createDirectories(previewRoot);
        Path reqTemp = Files.createTempFile(previewRoot, "gotenberg-req-", ".tmp");
        Path respTemp = Files.createTempFile(previewRoot, "gotenberg-resp-", ".tmp");
        try {
            try (OutputStream out = new BufferedOutputStream(Files.newOutputStream(reqTemp))) {
                out.write(("--" + boundary + "\r\n").getBytes(StandardCharsets.UTF_8));
                out.write(("Content-Disposition: form-data; name=\"files\"; filename=\"" + source.name().replace("\"", "_") + "\"\r\n").getBytes(StandardCharsets.UTF_8));
                out.write("Content-Type: application/octet-stream\r\n\r\n".getBytes(StandardCharsets.UTF_8));
                Files.copy(source.path(), out);
                out.write(("\r\n--" + boundary + "--\r\n").getBytes(StandardCharsets.UTF_8));
            }

            HttpRequest req = HttpRequest.newBuilder()
                    .uri(URI.create(gotenbergUrl + "/forms/libreoffice/convert"))
                    .timeout(Duration.ofSeconds(timeoutSeconds))
                    .header("Content-Type", "multipart/form-data; boundary=" + boundary)
                    .POST(HttpRequest.BodyPublishers.ofFile(reqTemp))
                    .build();
            HttpResponse<Path> resp;
            try {
                resp = httpClient.send(req, HttpResponse.BodyHandlers.ofFile(respTemp));
            } catch (IOException e) {
                throw new IOException("文档在线预览服务暂不可用，请稍后重试或下载原件查看");
            }
            long respSize = Files.exists(respTemp) ? Files.size(respTemp) : 0L;
            if (resp.statusCode() != 200 || respSize == 0L) {
                throw new IOException("文档在线转换失败，请稍后重试或下载原件查看");
            }
            String key = "office/" + versionId + ".pdf";
            Path target = previewRoot.resolve(key).normalize();
            Files.createDirectories(target.getParent());
            if (quota != null) quota.publish(com.wanyue.cloud.modules.ops.DiskCacheQuota.Kind.PREVIEWS, respTemp, target);
            else Files.move(respTemp, target, StandardCopyOption.REPLACE_EXISTING);
            markReady(assetId, key, "application/pdf", respSize);
        } finally {
            Files.deleteIfExists(reqTemp);
            Files.deleteIfExists(respTemp);
        }
    }

    private void transcodeVideoViaFfmpeg(String assetId, long versionId, DriveModels.Content source, String assetType) throws Exception {
        String key = ("LIVE_PHOTO_MP4".equals(assetType) ? "live/" : "video/") + versionId + ".mp4";
        Path target = previewRoot.resolve(key).normalize();
        Files.createDirectories(target.getParent());
        Path temp = target.resolveSibling(versionId + ".tmp.mp4");

        List<String> cmd = new ArrayList<>();
        cmd.add(ffmpegBin);
        cmd.addAll(List.of("-y", "-nostdin", "-hide_banner", "-loglevel", "error"));
        cmd.addAll(List.of("-protocol_whitelist", "file",
                "-format_whitelist", "mov,matroska,webm,avi,mpegts,mpeg,mpegvideo,flv,ogg,asf,mxf,rm,dv,h264,hevc,av1,m4v,nut,h263,mjpeg"));
        cmd.add("-i");
        cmd.add(source.path().toAbsolutePath().toString());
        VideoProbe probe = probeVideo(source);
        cmd.addAll(compatibilityArguments(probe));
        cmd.add(temp.toAbsolutePath().toString());

        Process process;
        try {
            process = new ProcessBuilder(cmd).redirectErrorStream(true).start();
        } catch (IOException e) {
            throw new IOException("FFmpeg 未安装或不可执行 (" + ffmpegBin + ")，请安装 FFmpeg 后重试");
        }
        boolean moved = false;
        try {
            ByteArrayOutputStream output = new ByteArrayOutputStream();
            Thread drainer = new Thread(() -> {
                try (InputStream in = process.getInputStream()) {
                    output.write(in.readNBytes(16 * 1024));
                    in.transferTo(OutputStream.nullOutputStream());
                } catch (IOException ignored) {}
            });
            drainer.start();
            boolean finished = process.waitFor(Math.max(5, videoTranscodeTimeoutSeconds), TimeUnit.SECONDS);
            if (!finished) {
                process.destroyForcibly();
                throw new IOException("FFmpeg 视频转码超时（超过 " + videoTranscodeTimeoutSeconds + " 秒）");
            }
            drainer.join(2000);
            if (process.exitValue() != 0 || !Files.isRegularFile(temp)) {
                org.slf4j.LoggerFactory.getLogger(PreviewAssetService.class).warn("FFmpeg failed for version {} ({}): {}", versionId, assetType, output.toString(StandardCharsets.UTF_8));
                throw new IOException("FFmpeg 转码失败，退出码: " + process.exitValue());
            }
            if (quota != null) quota.publish(com.wanyue.cloud.modules.ops.DiskCacheQuota.Kind.PREVIEWS, temp, target);
            else Files.move(temp, target, StandardCopyOption.REPLACE_EXISTING);
            moved = true;
            markReady(assetId, key, "video/mp4", Files.size(target));
        } finally {
            if (process.isAlive()) {
                process.destroyForcibly();
            }
            if (!moved) {
                try { Files.deleteIfExists(temp); } catch (IOException ignored) {}
            }
        }
    }

    static List<String> compatibilityArguments(VideoProbe probe) {
        var args = new ArrayList<>(List.of("-map", "0:V:0", "-map", "0:a:0?"));
        // Preserve each compatible track independently: container fixes never re-encode
        // H.264, and an incompatible audio track does not force a video transcode.
        boolean copyVideo = "h264".equals(probe.videoCodec()) && !probe.videoTranscodeRequired();
        if (copyVideo) args.addAll(List.of("-c:v", "copy"));
        else args.addAll(List.of("-c:v", "libx264", "-profile:v", "high", "-level", "4.1",
                "-preset", "veryfast", "-crf", "23",
                "-pix_fmt", "yuv420p", "-vf", "scale=trunc(iw/2)*2:trunc(ih/2)*2"));
        boolean copyAudio = "aac".equals(probe.audioCodec())
                || (probe.audioCodec().isEmpty() && "READY".equals(probe.status()));
        if (copyAudio) args.addAll(List.of("-c:a", "copy"));
        else args.addAll(List.of("-c:a", "aac", "-ac", "2", "-b:a", "128k"));
        args.addAll(List.of("-movflags", "+faststart"));
        return args;
    }

    public Optional<PreviewAsset> findAsset(long versionId, String assetType) {
        var rows = db.query(
                "SELECT id, file_id, version_id, asset_type, status, mime_type, size_bytes, error_message, attempt_count, updated_at "
                        + "FROM preview_asset WHERE version_id=? AND asset_type=?",
                (r, i) -> new PreviewAsset(
                        r.getString("id"),
                        r.getString("file_id"),
                        r.getString("version_id"),
                        r.getString("asset_type"),
                        r.getString("status"),
                        r.getString("mime_type"),
                        r.getLong("size_bytes"),
                        r.getString("error_message"),
                        r.getInt("attempt_count"),
                        r.getObject("updated_at", LocalDateTime.class).toInstant(ZoneOffset.UTC).toString()),
                versionId, assetType);
        return rows.stream().findFirst();
    }

    private void markReady(String assetId, String storageKey, String mimeType, long sizeBytes) {
        db.update(
                "UPDATE preview_asset SET status='READY', storage_profile_id=NULL, storage_key=?, mime_type=?, size_bytes=?, error_message=NULL, updated_at=UTC_TIMESTAMP(3) WHERE id=?",
                storageKey, mimeType, sizeBytes, Long.parseLong(assetId));
    }

    private void markFailed(String assetId, String message) {
        String truncated = message.length() > 950 ? message.substring(0, 950) : message;
        db.update(
                "UPDATE preview_asset SET status='FAILED', error_message=?, updated_at=UTC_TIMESTAMP(3) WHERE id=?",
                truncated, Long.parseLong(assetId));
    }

    private static String normalizeAssetType(String raw) {
        if (raw == null) throw new BizException(HttpStatus.BAD_REQUEST, 400, "不支持的派生资源类型");
        String upper = raw.trim().toUpperCase(Locale.ROOT);
        if (!"OFFICE_PDF".equals(upper) && !"VIDEO_MP4".equals(upper) && !"LIVE_PHOTO_MP4".equals(upper)) {
            throw new BizException(HttpStatus.BAD_REQUEST, 400, "不支持的派生资源类型: " + raw);
        }
        return upper;
    }

    private static String extensionOf(String name) {
        if (name == null || !name.contains(".")) return "";
        return name.substring(name.lastIndexOf('.') + 1).toLowerCase(Locale.ROOT);
    }

    private static double parseDouble(String s) {
        try { return Double.parseDouble(s); } catch (Exception e) { return 0; }
    }

    private static long parseLong(String s) {
        try { return Long.parseLong(s); } catch (Exception e) { return 0; }
    }
}
