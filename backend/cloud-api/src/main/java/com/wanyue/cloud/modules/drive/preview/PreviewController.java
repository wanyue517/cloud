package com.wanyue.cloud.modules.drive.preview;

import com.wanyue.cloud.common.result.R;
import com.wanyue.cloud.common.security.UserIdPrincipal;
import com.wanyue.cloud.modules.auth.support.JwtTokenProvider;
import com.wanyue.cloud.modules.drive.DriveModels;
import com.wanyue.cloud.modules.drive.DriveService;
import com.wanyue.cloud.modules.drive.storage.StorageRouterService;
import com.wanyue.cloud.modules.drive.preview.PreviewModels.*;
import org.springframework.core.io.ByteArrayResource;
import org.springframework.core.io.FileSystemResource;
import org.springframework.http.*;
import org.springframework.security.core.Authentication;
import org.springframework.web.bind.annotation.*;
import org.springframework.web.context.request.WebRequest;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;

@RestController
@RequestMapping("/api/v1/spaces/{space}/nodes/{id}/preview")
public class PreviewController {
    private final DriveService drive;
    private final PreviewAssetService assetService;
    private final ExcelPreviewService excelService;
    private final ArchivePreviewService archiveService;
    private final ThumbnailService thumbnailService;
    private final JwtTokenProvider jwtTokenProvider;
    private final StorageRouterService storage;
    private final VideoProbeService probes;
    private final VideoStreamingService streaming;
    private final LivePhotoService livePhotos;
    @org.springframework.beans.factory.annotation.Value("${cloud.preview.progressive-enabled:false}")
    private boolean progressiveEnabled;

    public PreviewController(
            DriveService drive,
            PreviewAssetService assetService,
            ExcelPreviewService excelService,
            ArchivePreviewService archiveService,
            ThumbnailService thumbnailService,
            JwtTokenProvider jwtTokenProvider, StorageRouterService storage, VideoProbeService probes,
            VideoStreamingService streaming, LivePhotoService livePhotos) {
        this.drive = drive;
        this.assetService = assetService;
        this.excelService = excelService;
        this.archiveService = archiveService;
        this.thumbnailService = thumbnailService;
        this.jwtTokenProvider = jwtTokenProvider;
        this.storage = storage;
        this.probes = probes;
        this.streaming = streaming;
        this.livePhotos = livePhotos;
    }

    private static long user(Authentication auth) {
        return ((UserIdPrincipal) auth.getPrincipal()).userId();
    }

    private long resolveVersionId(long userId, long space, long id, Long versionId) {
        if (versionId != null) return versionId;
        var versions = drive.versions(userId, space, id);
        return versions.isEmpty() ? id : Long.parseLong(versions.get(0).id());
    }

    @GetMapping("/assets/{assetType}")
    public R<PreviewAsset> getOrTriggerAsset(
            Authentication auth,
            @PathVariable long space,
            @PathVariable long id,
            @PathVariable String assetType,
            @RequestParam(required = false) Long versionId) {
        long uid = user(auth);
        if ("LIVE_PHOTO_MP4".equalsIgnoreCase(assetType)) throw com.wanyue.cloud.common.exception.BizException.conflict("请使用实况图接口");
        if ("VIDEO_MP4".equalsIgnoreCase(assetType)) {
            var source = drive.mediaSource(uid, space, id, versionId);
            return R.ok(assetService.getOrTriggerAsset(id, source.versionId(), assetType, source.size(), () -> drive.materializeMediaSource(source)));
        }
        DriveModels.Content content = drive.content(uid, space, id, versionId);
        long resolvedVersion = resolveVersionId(uid, space, id, versionId);
        return R.ok(assetService.getOrTriggerAsset(id, resolvedVersion, assetType, content));
    }

    @PostMapping("/assets/{assetType}/retry")
    public R<PreviewAsset> retryAsset(
            Authentication auth,
            @PathVariable long space,
            @PathVariable long id,
            @PathVariable String assetType,
            @RequestParam(required = false) Long versionId) {
        long uid = user(auth);
        if ("LIVE_PHOTO_MP4".equalsIgnoreCase(assetType)) throw com.wanyue.cloud.common.exception.BizException.conflict("请使用实况图接口");
        if ("VIDEO_MP4".equalsIgnoreCase(assetType)) {
            var source = drive.mediaSource(uid, space, id, versionId);
            return R.ok(assetService.retryAsset(id, source.versionId(), assetType, source.size(), () -> drive.materializeMediaSource(source)));
        }
        DriveModels.Content content = drive.content(uid, space, id, versionId);
        long resolvedVersion = resolveVersionId(uid, space, id, versionId);
        return R.ok(assetService.retryAsset(id, resolvedVersion, assetType, content));
    }

    @GetMapping("/assets/{assetType}/content")
    public ResponseEntity<FileSystemResource> assetContent(
            Authentication auth,
            @PathVariable long space,
            @PathVariable long id,
            @PathVariable String assetType,
            @RequestParam(required = false) Long versionId,
            WebRequest webRequest) {
        long uid = user(auth);
        drive.mediaSource(uid, space, id, versionId);
        long resolvedVersion = resolveVersionId(uid, space, id, versionId);
        if ("LIVE_PHOTO_MP4".equalsIgnoreCase(assetType)) livePhotos.authorizePair(uid, space, id, resolvedVersion);
        Path assetPath = assetService.resolveReadyAssetPath(resolvedVersion, assetType);
        String etag = "\"asset-" + resolvedVersion + "-" + assetType.toUpperCase() + "\"";
        CacheControl cc = drive.isProtectedMedia(space, id) ? CacheControl.noStore() : CacheControl.noCache().cachePrivate();
        if (webRequest.checkNotModified(etag)) {
            return ResponseEntity.status(HttpStatus.NOT_MODIFIED).eTag(etag).cacheControl(cc).build();
        }
        String mime = "OFFICE_PDF".equalsIgnoreCase(assetType) ? "application/pdf" : "video/mp4";
        return ResponseEntity.ok()
                .header(HttpHeaders.CONTENT_DISPOSITION, ContentDisposition.inline().filename(assetPath.getFileName().toString(), StandardCharsets.UTF_8).build().toString())
                .header("X-Content-Type-Options", "nosniff")
                .header("Content-Security-Policy", "sandbox; default-src 'none'")
                .eTag(etag)
                .cacheControl(cc)
                .contentType(MediaType.parseMediaType(mime))
                .body(new FileSystemResource(assetPath));
    }

    @GetMapping("/excel/sheets")
    public R<ExcelMetadata> excelSheets(
            Authentication auth,
            @PathVariable long space,
            @PathVariable long id,
            @RequestParam(required = false) Long versionId) throws IOException {
        DriveModels.Content content = drive.content(user(auth), space, id, versionId);
        return R.ok(excelService.readMetadata(content.path(), content.name()));
    }

    @GetMapping("/excel/rows")
    public R<ExcelRowsPage> excelRows(
            Authentication auth,
            @PathVariable long space,
            @PathVariable long id,
            @RequestParam(required = false) Long versionId,
            @RequestParam(defaultValue = "0") int sheetIndex,
            @RequestParam(defaultValue = "0") int rowOffset,
            @RequestParam(defaultValue = "100") int rowLimit) throws IOException {
        DriveModels.Content content = drive.content(user(auth), space, id, versionId);
        return R.ok(excelService.readRows(content.path(), content.name(), sheetIndex, rowOffset, rowLimit));
    }

    @GetMapping("/video/probe")
    public R<VideoProbe> videoProbe(
            Authentication auth,
            @PathVariable long space,
            @PathVariable long id,
            @RequestParam(required = false) Long versionId) {
        return R.ok(probes.getOrRequest(drive.mediaSource(user(auth), space, id, versionId)));
    }

    @PostMapping("/video/session")
    public R<VideoStreamingService.State> videoSession(Authentication auth, @PathVariable long space,
            @PathVariable long id, @RequestParam(required = false) Long versionId,
            @RequestParam(defaultValue = "false") boolean retry) {
        if (!progressiveEnabled) throw com.wanyue.cloud.common.exception.BizException.conflict("流式预览尚未启用");
        return R.ok(streaming.getOrStart(drive.mediaSource(user(auth), space, id, versionId), retry));
    }

    public record StreamTicketResponse(String ticket, String streamUrl, long expiresInSeconds, String mode, long expiresAt, boolean proxyFallbackAllowed, String assetType) {
        public StreamTicketResponse(String ticket, String streamUrl, long expiresInSeconds, String mode, long expiresAt, boolean proxyFallbackAllowed) {
            this(ticket, streamUrl, expiresInSeconds, mode, expiresAt, proxyFallbackAllowed, "ORIGINAL");
        }
    }

    public record DownloadUrlResponse(String mode, String url, String filename, long size, long expiresInSeconds) {}

    public record ClientPreviewUploadResponse(String uploadUrl, String storageKey, String versionId, long profileId) {}

    public record ClientPreviewCompleteRequest(Long versionId, String storageKey) {}

    @PostMapping("/download-url")
    public R<DownloadUrlResponse> createDownloadUrl(
            Authentication auth,
            @PathVariable long space,
            @PathVariable long id,
            @RequestParam(required = false) Long versionId) {
        long uid = user(auth);
        var source = drive.mediaSource(uid, space, id, versionId);
        Long privateSessionId = drive.mediaTicketSession(uid, space, id);
        long ttlSeconds = 600L;
        if (privateSessionId == null && storage.isRemote(source.profileId())) {
            String mime = MediaStreamController.resolveMediaType(source.mimeType(), source.name()).toString();
            String url = storage.signedDownloadUrl(source.profileId(), source.storageKey(), (int) ttlSeconds, source.name(), mime);
            return R.ok(new DownloadUrlResponse("DIRECT", url, source.name(), source.size(), ttlSeconds));
        }
        String ticket = privateSessionId == null
                ? jwtTokenProvider.createMediaStreamTicket(uid, space, id, source.versionId(), "ORIGINAL", ttlSeconds)
                : jwtTokenProvider.createMediaStreamTicket(uid, space, id, source.versionId(), "ORIGINAL", ttlSeconds, privateSessionId);
        String url = "/api/v1/media/download?ticket=" + java.net.URLEncoder.encode(ticket, StandardCharsets.UTF_8);
        return R.ok(new DownloadUrlResponse("PROXY", url, source.name(), source.size(), ttlSeconds));
    }

    @PostMapping("/video/client-upload")
    public R<ClientPreviewUploadResponse> createClientPreviewUpload(
            Authentication auth,
            @PathVariable long space,
            @PathVariable long id,
            @RequestParam(required = false) Long versionId) {
        long uid = user(auth);
        drive.resolveNodeAccess(uid, space, id, true, false);
        var source = drive.mediaSource(uid, space, id, versionId);
        if (!isVideo(source)) throw com.wanyue.cloud.common.exception.BizException.conflict("仅支持视频文件上传预览副本");
        if (drive.mediaTicketSession(uid, space, id) != null) throw com.wanyue.cloud.common.exception.BizException.conflict("私密文件不生成远程预览副本");
        if (!storage.isRemote(source.profileId())) throw com.wanyue.cloud.common.exception.BizException.conflict("当前存储不支持直传预览副本");
        String storageKey = "previews/video/" + source.versionId() + ".mp4";
        String uploadUrl = storage.signedPutUrl(source.profileId(), storageKey, 900);
        return R.ok(new ClientPreviewUploadResponse(uploadUrl, storageKey, String.valueOf(source.versionId()), source.profileId()));
    }

    @PostMapping("/video/client-complete")
    public R<Void> completeClientPreviewUpload(
            Authentication auth,
            @PathVariable long space,
            @PathVariable long id,
            @RequestBody ClientPreviewCompleteRequest body) throws IOException {
        long uid = user(auth);
        drive.resolveNodeAccess(uid, space, id, true, false);
        var source = drive.mediaSource(uid, space, id, body == null ? null : body.versionId());
        if (!isVideo(source) || drive.mediaTicketSession(uid, space, id) != null || !storage.isRemote(source.profileId())) {
            throw com.wanyue.cloud.common.exception.BizException.conflict("当前文件不支持登记远程预览副本");
        }
        String expectedKey = "previews/video/" + source.versionId() + ".mp4";
        if (body == null || !expectedKey.equals(body.storageKey())) {
            throw com.wanyue.cloud.common.exception.BizException.conflict("预览副本对象路径无效");
        }
        long sizeBytes = storage.headRemoteObjectSize(source.profileId(), expectedKey);
        if (sizeBytes <= 0 || sizeBytes > 128L * 1024 * 1024) {
            throw com.wanyue.cloud.common.exception.BizException.conflict("远程预览副本不存在或体积异常");
        }
        assetService.registerClientRemoteVideo(id, source.versionId(), source.profileId(), expectedKey, sizeBytes);
        return R.ok();
    }

    public R<StreamTicketResponse> createStreamTicket(
            Authentication auth, long space, long id, Long versionId, String assetType, boolean forceProxy) {
        return createStreamTicket(auth, space, id, versionId, assetType, forceProxy, "AUTO");
    }

    @PostMapping("/stream-ticket")
    public R<StreamTicketResponse> createStreamTicket(
            Authentication auth,
            @PathVariable long space,
            @PathVariable long id,
            @RequestParam(required = false) Long versionId,
            @RequestParam(defaultValue = "ORIGINAL") String assetType,
            @RequestParam(defaultValue = "false") boolean forceProxy,
            @RequestParam(defaultValue = "AUTO") String quality) {
        long uid = user(auth);
        var source = drive.mediaSource(uid, space, id, versionId);
        long resolvedVersion = source.versionId();
        boolean preferOriginal = "ORIGINAL".equalsIgnoreCase(quality);
        String normalizedAsset = "VIDEO_HLS".equalsIgnoreCase(assetType) ? "VIDEO_HLS"
                : "LIVE_PHOTO_MP4".equalsIgnoreCase(assetType) ? "LIVE_PHOTO_MP4"
                : "VIDEO_MP4".equalsIgnoreCase(assetType) ? "VIDEO_MP4" : "ORIGINAL";
        if ("LIVE_PHOTO_MP4".equals(normalizedAsset)) {
            livePhotos.authorizePair(uid, space, id, resolvedVersion);
            assetService.resolveReadyAssetPath(resolvedVersion, normalizedAsset);
        }
        if (!preferOriginal && "ORIGINAL".equals(normalizedAsset) && assetService.hasReadyVideo(resolvedVersion)) normalizedAsset = "VIDEO_MP4";
        if (!preferOriginal && progressiveEnabled && "ORIGINAL".equals(normalizedAsset) && streaming.hasPlayable(resolvedVersion)) normalizedAsset = "VIDEO_HLS";
        if (!progressiveEnabled && "VIDEO_HLS".equals(normalizedAsset))
            throw com.wanyue.cloud.common.exception.BizException.conflict("流式预览尚未启用");
        if ("VIDEO_HLS".equals(normalizedAsset) && !streaming.hasPlayable(resolvedVersion))
            throw com.wanyue.cloud.common.exception.BizException.conflict("视频分段尚未就绪");
        if ("VIDEO_MP4".equals(normalizedAsset) && assetService.findReadyRemoteVideo(resolvedVersion).isEmpty()) {
            assetService.resolveReadyAssetPath(resolvedVersion, "VIDEO_MP4");
        }
        Long privateSessionId = drive.mediaTicketSession(uid, space, id);
        // Session binding limits actual validity. Keep compatible with long audio playback without repeated ticket renewals.
        long ttlSeconds = 1800L;
        long expiresAt = java.time.Instant.now().plusSeconds(ttlSeconds).toEpochMilli();
        boolean video = (source.mimeType() != null && source.mimeType().startsWith("video/"))
                || source.name().toLowerCase(java.util.Locale.ROOT).matches(".*\\.(mp4|m4v|mov|mkv|avi|webm|ogv)$");
        var playbackPolicy = storage.isRemote(source.profileId())
                ? storage.playbackPolicy(source.profileId())
                : new StorageRouterService.PlaybackPolicy("PROXY", "");
        String policy = playbackPolicy.mode();
        boolean directAllowed = "DIRECT".equals(policy) || "AUTO".equals(policy);
        // 优先返回 R2/S3 上的轻量 faststart 预览副本（零服务器带宽、秒开），除非用户显式选择「原画」
        // 远程对象存储（R2/OSS/COS/S3）始终直连源站，禁止前端超时后自动回退到应用服务器 PROXY 拖垮带宽。
        if (privateSessionId == null && video && !preferOriginal && !forceProxy && directAllowed
                && ("ORIGINAL".equals(normalizedAsset) || "VIDEO_MP4".equals(normalizedAsset))) {
            var remotePreview = assetService.findReadyRemoteVideo(resolvedVersion);
            if (remotePreview.isPresent()) {
                try {
                    var ref = remotePreview.get();
                    String url = storage.signedReadUrl(ref.profileId(), ref.storageKey(), (int) ttlSeconds, true, "video/mp4");
                    return R.ok(new StreamTicketResponse(null, url, ttlSeconds, "DIRECT", expiresAt, false, "VIDEO_MP4"));
                } catch (RuntimeException ignored) {
                    // Fall through to original stream
                }
            }
        }
        if (privateSessionId == null && video && "ORIGINAL".equals(normalizedAsset) && !forceProxy && directAllowed) {
            try {
                // Always sign response-content-type so iOS AVPlayer/WebKit accepts small
                // single-PUT S3 objects whose key has no file extension.
                String contentType = MediaStreamController.resolveMediaType(source.mimeType(), source.name()).toString();
                String url = storage.signedReadUrl(source.profileId(), source.storageKey(), (int) ttlSeconds, true, contentType);
                if (url == null) url = storage.signedReadUrl(source.profileId(), source.storageKey(), (int) ttlSeconds, true);
                return R.ok(new StreamTicketResponse(null, url, ttlSeconds, "DIRECT", expiresAt, false));
            } catch (RuntimeException e) {
                if (!"AUTO".equals(policy)) throw e;
            }
        }
        String ticket = privateSessionId == null
                ? jwtTokenProvider.createMediaStreamTicket(uid, space, id, resolvedVersion, normalizedAsset, ttlSeconds)
                : jwtTokenProvider.createMediaStreamTicket(uid, space, id, resolvedVersion, normalizedAsset, ttlSeconds, privateSessionId);
        String streamUrl = ("VIDEO_HLS".equals(normalizedAsset) ? "/api/v1/media/hls?file=index.m3u8&ticket=" : "/api/v1/media/stream?ticket=")
                + java.net.URLEncoder.encode(ticket, StandardCharsets.UTF_8);
        return R.ok(new StreamTicketResponse(ticket, streamUrl, ttlSeconds, "PROXY", expiresAt, false, normalizedAsset));
    }

    @GetMapping("/archive/entries")
    public R<ArchiveListing> archiveEntries(
            Authentication auth,
            @PathVariable long space,
            @PathVariable long id,
            @RequestParam(required = false) Long versionId) throws IOException {
        DriveModels.Content content = drive.content(user(auth), space, id, versionId);
        return R.ok(archiveService.listEntries(content.path(), content.name()));
    }

    @GetMapping("/archive/extract")
    public ResponseEntity<ByteArrayResource> archiveExtract(
            Authentication auth,
            @PathVariable long space,
            @PathVariable long id,
            @RequestParam(required = false) Long versionId,
            @RequestParam String entryPath) throws IOException {
        DriveModels.Content content = drive.content(user(auth), space, id, versionId);
        ArchivePreviewService.ExtractedEntry extracted = archiveService.extractEntry(content.path(), content.name(), entryPath);
        return ResponseEntity.ok()
                .header(HttpHeaders.CONTENT_DISPOSITION, ContentDisposition.attachment().filename(extracted.fileName(), StandardCharsets.UTF_8).build().toString())
                .header("X-Content-Type-Options", "nosniff")
                .header("Content-Security-Policy", "sandbox; default-src 'none'")
                .cacheControl(CacheControl.noStore())
                .contentType(MediaType.APPLICATION_OCTET_STREAM)
                .body(new ByteArrayResource(extracted.data()));
    }

    @GetMapping("/thumbnail")
    public ResponseEntity<FileSystemResource> thumbnail(
            Authentication auth,
            @PathVariable long space,
            @PathVariable long id,
            @RequestParam(required = false) Long versionId,
            @RequestParam(defaultValue = "320") int width,
            WebRequest webRequest) throws IOException {
        long uid = user(auth);
        var source = drive.mediaSource(uid, space, id, versionId);
        long resolvedVersion = source.versionId();
        var poster = "IMAGE".equals(MediaTimelineService.detectMediaType(source.name(), source.mimeType()))
                ? livePhotos.thumbnailPosterSource(uid, space, id, resolvedVersion)
                : java.util.Optional.<DriveModels.MediaSource>empty();
        long derivativeVersion = poster.map(DriveModels.MediaSource::versionId).orElse(resolvedVersion);
        String etag = "\"thumb-" + resolvedVersion + "-" + derivativeVersion + "-" + width + "-"
                + ThumbnailService.IMAGE_CACHE_REVISION + "\"";
        CacheControl cc = drive.isProtectedMedia(space, id) ? CacheControl.noStore() : CacheControl.noCache().cachePrivate();
        if (webRequest.checkNotModified(etag)) {
            return ResponseEntity.status(HttpStatus.NOT_MODIFIED).eTag(etag).cacheControl(cc).build();
        }
        java.util.Optional<java.nio.file.Path> thumb;
        if (isVideo(source) && assetService.hasReadyVideo(resolvedVersion)) {
            var path = assetService.resolveReadyAssetPath(resolvedVersion, "VIDEO_MP4");
            thumb = thumbnailService.getOrRequestVideo(resolvedVersion, source.name(), path.toString(), width);
        } else if (isVideo(source) && streaming.thumbnailInput(resolvedVersion).isPresent()) {
            var path = streaming.thumbnailInput(resolvedVersion).orElseThrow();
            thumb = thumbnailService.getOrRequestVideo(resolvedVersion, source.name(), path.toString(), width);
        } else if (storage.isRemote(source.profileId()) && isVideo(source)) {
            String input = storage.signedReadUrl(source.profileId(), source.storageKey(), 300, false);
            thumb = thumbnailService.getOrRequestVideo(resolvedVersion, source.name(), input, width);
        } else {
            var still = poster.orElse(source);
            thumb = thumbnailService.getOrGenerateLazy(derivativeVersion, () -> drive.materializeMediaSource(still), width);
        }
        if (thumb.isEmpty()) {
            if (isVideo(source)) return ResponseEntity.accepted().cacheControl(CacheControl.noStore())
                    .header(HttpHeaders.RETRY_AFTER, "3").build();
            return ResponseEntity.notFound().build();
        }
        return ResponseEntity.ok()
                .header("X-Content-Type-Options", "nosniff")
                .eTag(etag)
                .cacheControl(cc)
                .contentType(MediaType.IMAGE_JPEG)
                .body(new FileSystemResource(thumb.get()));
    }

    private static boolean isVideo(DriveModels.MediaSource source) {
        return (source.mimeType() != null && source.mimeType().startsWith("video/"))
                || source.name().toLowerCase(java.util.Locale.ROOT).matches(".*\\.(mp4|m4v|mov|mkv|avi|webm|ogv|flv|wmv)$");
    }
}
