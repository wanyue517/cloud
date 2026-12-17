package com.wanyue.cloud.modules.drive.preview;

import com.wanyue.cloud.common.exception.BizException;
import com.wanyue.cloud.modules.drive.DriveService;
import com.wanyue.cloud.modules.drive.DriveModels;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;
import java.io.IOException;

@Service
public class LivePhotoService {
    @org.springframework.beans.factory.annotation.Autowired
    private com.wanyue.cloud.modules.ops.DiskCacheQuota quota;
    private final DriveService drive;
    private final JdbcTemplate db;
    private final PreviewAssetService assets;
    private final ThumbnailService thumbnails;
    private final com.wanyue.cloud.modules.drive.storage.StorageRouterService storage;
    private final java.util.Map<Long, java.util.Optional<MotionPhotoReader.Segment>> remoteMotionCache = java.util.Collections.synchronizedMap(new java.util.LinkedHashMap<>(64, .75f, true) {
        @Override protected boolean removeEldestEntry(java.util.Map.Entry<Long, java.util.Optional<MotionPhotoReader.Segment>> entry) { return size() > 512; }
    });
    public record State(boolean livePhoto, String status, String errorMessage) {}

    public LivePhotoService(DriveService drive, JdbcTemplate db, PreviewAssetService assets) {
        this(drive, db, assets, null);
    }

    public LivePhotoService(DriveService drive, JdbcTemplate db, PreviewAssetService assets, ThumbnailService thumbnails) {
        this(drive, db, assets, thumbnails, null);
    }

    @org.springframework.beans.factory.annotation.Autowired
    public LivePhotoService(DriveService drive, JdbcTemplate db, PreviewAssetService assets, ThumbnailService thumbnails,
                            com.wanyue.cloud.modules.drive.storage.StorageRouterService storage) {
        this.drive = drive;
        this.db = db;
        this.assets = assets;
        this.thumbnails = thumbnails;
        this.storage = storage;
    }

    private java.util.Optional<MotionPhotoReader.Segment> motionSegment(DriveModels.MediaSource source) throws IOException {
        if (storage == null || !storage.isRemote(source.profileId()))
            return MotionPhotoReader.find(drive.materializeMediaSource(source).path());
        var cached = remoteMotionCache.get(source.versionId());
        if (cached != null) return cached;
        var result = MotionPhotoReader.find(source.size(), (start, end) -> storage.openRange(source, start, end));
        remoteMotionCache.put(source.versionId(), result);
        return result;
    }

    public record StreamImage(DriveModels.MediaSource source, long length) {}

    /** Ordinary remote images need no disk materialization. Linked posters retain their independent authorization. */
    public java.util.Optional<StreamImage> streamImage(long user, long space, long node, Long version) throws IOException {
        if (storage == null) return java.util.Optional.empty();
        var source = drive.mediaSource(user, space, node, version);
        if (source.size() <= 0 || source.size() > 64L * 1024 * 1024 || !storage.isRemote(source.profileId()))
            return java.util.Optional.empty();
        String mime = java.util.Objects.toString(source.mimeType(), "").toLowerCase(java.util.Locale.ROOT);
        if (!java.util.Set.of("image/jpeg", "image/png", "image/gif", "image/webp", "image/bmp", "image/avif").contains(mime)
                || !"IMAGE".equals(MediaTimelineService.detectMediaType(source.name(), source.mimeType())))
            return java.util.Optional.empty();
        var pairs = db.queryForList("SELECT poster_node_id FROM live_photo_pair WHERE photo_version_id=?", source.versionId());
        if (!pairs.isEmpty() && pairs.get(0).get("poster_node_id") != null) return java.util.Optional.empty();
        long length = "image/jpeg".equals(mime) ? motionSegment(source).map(MotionPhotoReader.Segment::offset).orElse(source.size()) : source.size();
        return java.util.Optional.of(new StreamImage(source, length));
    }

    public java.io.InputStream openStreamImage(StreamImage image) throws IOException {
        return storage.openRange(image.source(), 0, image.length() - 1);
    }

    public State inspect(long user, long space, long node, Long version, boolean retry) throws IOException {
        var photo = drive.mediaSource(user, space, node, version);
        if (!"IMAGE".equals(MediaTimelineService.detectMediaType(photo.name(), photo.mimeType()))) return new State(false, "NONE", null);
        var pairs = db.queryForList("SELECT video_node_id, video_version_id FROM live_photo_pair WHERE photo_version_id=?", photo.versionId());
        var source = photo;
        if (!pairs.isEmpty()) {
            var pair = pairs.get(0);
            // A linked video has its own permissions and lifecycle. Never authorize it through the photo alone.
            source = drive.mediaSource(user, space, ((Number) pair.get("video_node_id")).longValue(), ((Number) pair.get("video_version_id")).longValue());
        }
        var existing = assets.findAsset(photo.versionId(), "LIVE_PHOTO_MP4");
        if (pairs.isEmpty() && existing.isEmpty()) {
            if (photo.size() > 64L * 1024 * 1024 || !photo.name().toLowerCase(java.util.Locale.ROOT).matches(".*\\.jpe?g$")) return new State(false, "NONE", null);
            if (motionSegment(photo).isEmpty()) return new State(false, "NONE", null);
        }
        var input = source;
        var asset = retry
                ? assets.retryAsset(node, photo.versionId(), "LIVE_PHOTO_MP4", input.size(), () -> drive.materializeMediaSource(input))
                : assets.getOrTriggerAsset(node, photo.versionId(), "LIVE_PHOTO_MP4", input.size(), () -> drive.materializeMediaSource(input));
        return new State(true, asset.status(), asset.errorMessage());
    }

    // 上传可能跨越租约有效期。绑定前根据当前原件重新计算键，过期任务不得覆盖后来的预约。
    @org.springframework.transaction.annotation.Transactional(rollbackFor = Exception.class)
    public State pairBackup(long user,long space,long node,long version,long videoNode,Long posterNode,String ticket) throws IOException {
        drive.access(user,space,true,true);
        long parent = Long.parseLong(drive.getNode(space,node,false).parentId());
        drive.lockBackupDirectory(user,space,parent);
        var photo = drive.mediaSource(user,space,node,null);
        var video = drive.mediaSource(user,space,videoNode,null);
        if (photo.versionId()!=version || photo.etag()==null || video.etag()==null
                || drive.isProtectedMedia(space,node) || drive.isProtectedMedia(space,videoNode)
                || Long.parseLong(drive.getNode(space,videoNode,false).parentId())!=parent
                || posterNode!=null && (drive.isProtectedMedia(space,posterNode)
                    || Long.parseLong(drive.getNode(space,posterNode,false).parentId())!=parent))
            throw BizException.conflict("实况原件或所在目录已变化");
        String key = MediaSourceMetadataService.pairKey(photo.etag(),photo.size(),video.etag(),video.size());
        int removed = db.update("""
                DELETE FROM photo_backup_live_claim WHERE space_id=? AND parent_id=? AND pair_key=UNHEX(?)
                  AND user_id=? AND ticket=? AND expires_at>UTC_TIMESTAMP(3)
                """,space,parent,key,user,ticket);
        if (removed!=1) throw BizException.conflict("实况预约已变化，请重新核验");
        var prior = drive.matchBackup(space,parent,photo.etag(),photo.size(),"LIVE",video.etag(),video.size());
        if (prior!=null && prior.node()!=node) throw BizException.conflict("已存在相同实况，请重新核验");
        return pair(user,space,node,version,videoNode,posterNode);
    }

    @org.springframework.transaction.annotation.Transactional(rollbackFor = Exception.class)
    public State pair(long user, long space, long node, long version, long videoNode) throws IOException {
        return pair(user, space, node, version, videoNode, null);
    }

    @org.springframework.transaction.annotation.Transactional(rollbackFor = Exception.class)
    public State pair(long user, long space, long node, long version, long videoNode, Long posterNode) throws IOException {
        if (node == videoNode || (posterNode != null && (posterNode == node || posterNode == videoNode))) throw BizException.conflict("实况照片的原件必须互不相同");
        drive.resolveNodeAccess(user, space, node, true, false);
        drive.requireIndependentNode(node);
        var photo = drive.mediaSource(user, space, node, version);
        var video = drive.mediaSource(user, space, videoNode, null);
        drive.resolveNodeAccess(user, space, videoNode, true, false);
        if (!"IMAGE".equals(MediaTimelineService.detectMediaType(photo.name(), photo.mimeType()))
                || !"VIDEO".equals(MediaTimelineService.detectMediaType(video.name(), video.mimeType()))) throw BizException.conflict("请选择图片和配套视频");
        if (video.size() <= 0 || video.size() > 64L * 1024 * 1024) throw BizException.conflict("配套视频须小于 64 MB");
        DriveModels.MediaSource poster = null;
        if (posterNode != null) {
            drive.resolveNodeAccess(user, space, posterNode, true, false);
            poster = drive.mediaSource(user, space, posterNode, null);
            if (!"image/jpeg".equalsIgnoreCase(poster.mimeType()) || poster.size() > 16L * 1024 * 1024) throw BizException.conflict("实况预览图须为小于 16 MB 的 JPEG");
        }
        if (assets.findAsset(photo.versionId(), "LIVE_PHOTO_MP4").isPresent()
                && db.queryForList("SELECT photo_version_id FROM live_photo_pair WHERE photo_version_id=?", photo.versionId()).isEmpty()) {
            throw BizException.conflict("此照片已有内嵌实况视频");
        }
        // Immutable binding prevents a late conversion from overwriting a newer pairing.
        int inserted = db.update("INSERT IGNORE INTO live_photo_pair(photo_version_id, video_node_id, video_version_id, poster_node_id, poster_version_id) VALUES (?, ?, ?, ?, ?)",
                photo.versionId(), videoNode, video.versionId(), posterNode, poster == null ? null : poster.versionId());
        if (inserted == 0) {
            var rows = db.queryForList("SELECT video_node_id, video_version_id, poster_node_id FROM live_photo_pair WHERE photo_version_id=?", photo.versionId());
            var row = rows.get(0);
            if (((Number) row.get("video_node_id")).longValue() != videoNode || ((Number) row.get("video_version_id")).longValue() != video.versionId()) throw BizException.conflict("此照片版本已绑定实况视频");
            Long existingPoster = row.get("poster_node_id") == null ? null : ((Number) row.get("poster_node_id")).longValue();
            if (!java.util.Objects.equals(existingPoster, posterNode)) throw BizException.conflict("此照片版本的实况预览图已固定");
        }
        drive.adoptLivePhotoComponent(user, space, node, videoNode);
        if (posterNode != null) drive.adoptLivePhotoComponent(user, space, node, posterNode);
        // Workers must not race the transaction which publishes the pair and its ownership.
        if (org.springframework.transaction.support.TransactionSynchronizationManager.isSynchronizationActive()) {
            org.springframework.transaction.support.TransactionSynchronizationManager.registerSynchronization(new org.springframework.transaction.support.TransactionSynchronization() {
                @Override public void afterCommit() {
                    // Leave the transaction-bound connection before inserting a preview job.
                    // The immutable source was authorized above; the loader needs no vault headers.
                    java.util.concurrent.CompletableFuture.runAsync(() -> {
                        try { assets.getOrTriggerAsset(node, photo.versionId(), "LIVE_PHOTO_MP4", video.size(), () -> drive.materializeMediaSource(video)); }
                        catch (Exception error) { org.slf4j.LoggerFactory.getLogger(LivePhotoService.class).warn("Live photo preparation failed for version {}", version, error); }
                    });
                }
            });
            return new State(true, "PENDING", null);
        }
        return inspect(user, space, node, version, false);
    }

    public record Part(DriveModels.Content content, long offset, long length, String name, String mimeType) {}

    /** Revalidate ordinary image access before reusing a client-side session cache.
     * Linked posters have separate permissions and are deliberately not cacheable here. */
    public boolean cacheAllowed(long user, long space, long node, Long version) {
        var source = drive.mediaSource(user, space, node, version);
        return !drive.isProtectedMedia(space, node)
                && db.queryForList("SELECT photo_version_id FROM live_photo_pair WHERE photo_version_id=?", source.versionId()).isEmpty();
    }

    /** A bounded JPEG derivative for the mobile viewport. Preserve originals for animated,
     * transparent or special formats, and leave linked-poster authorization to imagePreview. */
    public java.util.Optional<Part> screenImage(long user, long space, long node, Long version) throws IOException {
        var source = drive.mediaSource(user, space, node, version);
        if (thumbnails == null || source.size() <= 512L * 1024 || source.size() > 64L * 1024 * 1024
                || !"image/jpeg".equalsIgnoreCase(source.mimeType())
                || !source.name().toLowerCase(java.util.Locale.ROOT).matches(".*\\.jpe?g$")
                || !db.queryForList("SELECT photo_version_id FROM live_photo_pair WHERE photo_version_id=?",
                    source.versionId()).isEmpty()) return java.util.Optional.empty();
        var path = thumbnails.getOrGenerateLazy(source.versionId(), () -> drive.materializeMediaSource(source), 2048);
        if (path.isEmpty()) return java.util.Optional.empty();
        var preview = new DriveModels.Content(path.get(), java.nio.file.Files.size(path.get()), "preview.jpg", "image/jpeg");
        return java.util.Optional.of(new Part(preview, 0, preview.size(), preview.name(), preview.mimeType()));
    }

    private static final long MAX_PREVIEW_IMAGE_BYTES = 150L * 1024 * 1024;

    private static boolean requiresServerImageTranscode(String name, String mimeType) {
        String lowerName = name == null ? "" : name.toLowerCase(java.util.Locale.ROOT);
        String lowerMime = mimeType == null ? "" : mimeType.toLowerCase(java.util.Locale.ROOT);
        if (lowerName.matches(".*\\.(hei[cf]|hif|heics|dng|raw|cr2|cr3|nef|arw|orf|rw2|raf|tiff?|jp2)$")) {
            return true;
        }
        return lowerMime.startsWith("image/hei")
                || lowerMime.equals("image/x-adobe-dng")
                || lowerMime.equals("image/dng")
                || lowerMime.equals("image/tiff")
                || lowerMime.equals("image/jp2")
                || lowerMime.startsWith("image/x-canon-")
                || lowerMime.startsWith("image/x-nikon-")
                || lowerMime.startsWith("image/x-sony-")
                || lowerMime.equals("image/raw");
    }

    /** A preview never transfers the video trailer of a Motion JPEG to the image decoder. */
    public Part imagePreview(long user, long space, long node, Long version) throws IOException {
        var source = drive.mediaSource(user, space, node, version);
        if (!"IMAGE".equals(MediaTimelineService.detectMediaType(source.name(), source.mimeType()))
                && !source.name().toLowerCase(java.util.Locale.ROOT).matches(".*\\.(svg|ico)$")) throw BizException.notFound("文件不是照片");
        if (source.size() > MAX_PREVIEW_IMAGE_BYTES) throw BizException.conflict("图片超过 150 MB，请下载后查看");
        var poster = posterSource(user, space, node, source.versionId());
        if (poster.isPresent()) {
            var content = poster.get();
            return new Part(content, 0, content.size(), content.name(), content.mimeType());
        }
        var content = drive.materializeMediaSource(source);
        if (requiresServerImageTranscode(source.name(), source.mimeType())) {
            var path = thumbnails.getOrGenerate(source.versionId(), content, 2048).orElseThrow(() -> BizException.conflict("此照片暂时无法生成兼容预览，请检查后端图像解码支持"));
            var preview = new DriveModels.Content(path, java.nio.file.Files.size(path), "preview.jpg", "image/jpeg");
            return new Part(preview, 0, preview.size(), preview.name(), preview.mimeType());
        }
        var segment = source.name().toLowerCase(java.util.Locale.ROOT).matches(".*\\.jpe?g$") ? MotionPhotoReader.find(content.path()) : java.util.Optional.<MotionPhotoReader.Segment>empty();
        return new Part(content, 0, segment.map(MotionPhotoReader.Segment::offset).orElse(content.size()), content.name(), content.mimeType());
    }

    /** Return original tracks, never the lossy browser derivative, for native Photos import. */
    public Part part(long user, long space, long node, Long version, String kind) throws IOException {
        var photo = drive.mediaSource(user, space, node, version);
        if (!java.util.Set.of("photo", "video", "poster").contains(kind)) throw BizException.notFound("实况资源不存在");
        if (!"IMAGE".equals(MediaTimelineService.detectMediaType(photo.name(), photo.mimeType()))) throw BizException.notFound("文件不是照片");
        var rows = db.queryForList("SELECT video_node_id, video_version_id, poster_node_id, poster_version_id FROM live_photo_pair WHERE photo_version_id=?", photo.versionId());
        if (!rows.isEmpty()) {
            var row = rows.get(0);
            var video = drive.mediaSource(user, space, ((Number) row.get("video_node_id")).longValue(), ((Number) row.get("video_version_id")).longValue());
            var source = "video".equals(kind) ? video : photo;
            if ("poster".equals(kind) && row.get("poster_node_id") != null) {
                source = drive.mediaSource(user, space, ((Number) row.get("poster_node_id")).longValue(), ((Number) row.get("poster_version_id")).longValue());
            }
            var content = drive.materializeMediaSource(source);
            return new Part(content, 0, content.size(), content.name(), content.mimeType());
        }
        if (photo.size() > 64L * 1024 * 1024) throw BizException.conflict("动态照片超出解析上限");
        var content = drive.materializeMediaSource(photo);
        var segment = MotionPhotoReader.find(content.path()).orElseThrow(() -> BizException.notFound("未找到实况视频"));
        return "video".equals(kind)
                ? new Part(content, segment.offset(), segment.length(), "motion.mp4", "video/mp4")
                : new Part(content, 0, segment.offset(), "photo.jpg", "image/jpeg");
    }

    public java.util.Optional<DriveModels.MediaSource> thumbnailPosterSource(long user, long space, long node, long version) {
        var rows = db.queryForList("SELECT video_node_id,video_version_id,poster_node_id,poster_version_id FROM live_photo_pair WHERE photo_version_id=?", version);
        if (rows.isEmpty() || rows.get(0).get("poster_node_id") == null) return java.util.Optional.empty();
        var row = rows.get(0);
        // The caller has already authorized the photo version; match part()'s independent track checks.
        drive.mediaSource(user, space, ((Number) row.get("video_node_id")).longValue(), ((Number) row.get("video_version_id")).longValue());
        return java.util.Optional.of(drive.mediaSource(user, space, ((Number) row.get("poster_node_id")).longValue(), ((Number) row.get("poster_version_id")).longValue()));
    }

    public java.util.Optional<DriveModels.Content> posterSource(long user, long space, long node, long version) throws IOException {
        var rows = db.queryForList("SELECT poster_node_id FROM live_photo_pair WHERE photo_version_id=?", version);
        if (rows.isEmpty() || rows.get(0).get("poster_node_id") == null) return java.util.Optional.empty();
        return java.util.Optional.of(part(user, space, node, version, "poster").content());
    }

    public record MotionExport(Part photo, java.nio.file.Path video) {}

    public DriveModels.Content motionDownload(long user, long space, long node, Long version) throws IOException {
        var source = drive.mediaSource(user, space, node, version);
        var export = motionExport(user, space, node, source.versionId());
        var target = export.video().resolveSibling(source.versionId() + "MP.jpg");
        if (!java.nio.file.Files.isRegularFile(target)) {
            var temporary = java.nio.file.Files.createTempFile(target.getParent(), "motion-export-", ".tmp");
            try {
                try (var output = java.nio.file.Files.newOutputStream(temporary)) { MotionPhotoWriter.write(export.photo(), export.video(), output); }
                if (quota != null) quota.publish(com.wanyue.cloud.modules.ops.DiskCacheQuota.Kind.PREVIEWS, temporary, target);
                else java.nio.file.Files.move(temporary, target, java.nio.file.StandardCopyOption.REPLACE_EXISTING);
            } finally { java.nio.file.Files.deleteIfExists(temporary); }
        }
        return new DriveModels.Content(target, java.nio.file.Files.size(target), source.name().replaceFirst("\\.[^.]+$", "") + "MP.jpg", "image/jpeg");
    }

    public MotionExport motionExport(long user, long space, long node, Long version) throws IOException {
        var source = drive.mediaSource(user, space, node, version);
        // Same authorization for both originals as playback and native iOS import.
        var photo = part(user, space, node, source.versionId(), "poster");
        if (!"image/jpeg".equalsIgnoreCase(photo.mimeType())) throw BizException.conflict("此照片暂无 JPEG 预览图，无法导出安卓动态照片");
        var state = inspect(user, space, node, source.versionId(), false);
        if (!"READY".equals(state.status())) throw BizException.conflict("实况视频尚未就绪，请待处理完成后下载");
        return new MotionExport(photo, assets.resolveReadyAssetPath(source.versionId(), "LIVE_PHOTO_MP4"));
    }

    public void authorizePair(long user, long space, long node, long version) {
        drive.mediaSource(user, space, node, version);
        var pairs = db.queryForList("SELECT video_node_id, video_version_id FROM live_photo_pair WHERE photo_version_id=?", version);
        if (!pairs.isEmpty()) {
            var pair = pairs.get(0);
            drive.mediaSource(user, space, ((Number) pair.get("video_node_id")).longValue(), ((Number) pair.get("video_version_id")).longValue());
        }
    }

    /** The short-lived ticket was issued after checking both nodes, including the vault header.
     * Native video requests cannot resend that header; preserve the ticket's grant until expiry.
     * Still check that neither original has been trashed or purged. */
    public void validateTicketSources(long space, long node, long version) {
        drive.mediaSourceByVerifiedTicket(space, node, version);
        var pairs = db.queryForList("SELECT video_node_id, video_version_id FROM live_photo_pair WHERE photo_version_id=?", version);
        if (!pairs.isEmpty()) {
            var pair = pairs.get(0);
            drive.mediaSourceByVerifiedTicket(space, ((Number) pair.get("video_node_id")).longValue(), ((Number) pair.get("video_version_id")).longValue());
        }
    }
}
