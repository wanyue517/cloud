package com.wanyue.cloud.modules.drive.preview;

import com.wanyue.cloud.common.exception.BizException;
import com.wanyue.cloud.modules.drive.DriveService;
import jakarta.validation.Valid;
import jakarta.validation.constraints.*;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;
import tools.jackson.databind.json.JsonMapper;
import java.time.*;
import java.util.List;

@Service
public class MediaSourceMetadataService {
    private final JdbcTemplate db;
    private final DriveService drive;
    private final JsonMapper json = new JsonMapper();
    public MediaSourceMetadataService(JdbcTemplate db, DriveService drive) { this.db = db; this.drive = drive; }

    public record Album(@NotBlank @Size(max=128) String id, @NotBlank @Size(max=255) String title) {}
    public record SourceInput(@Positive long spaceId, @Positive long nodeId, @Positive Long versionId,
            @NotBlank @Pattern(regexp="[0-9a-fA-F]{64}") String sha256,
            @NotBlank @Pattern(regexp="IOS|ANDROID|WEB|DESKTOP") String platform,
            @NotBlank @Pattern(regexp="[a-zA-Z0-9_-]{1,64}") String deviceId,
            @NotBlank @Pattern(regexp="[a-zA-Z0-9_-]{1,64}") String assetId,
            @Size(max=255) String originalFilename,
            @Min(-2208988800000L) @Max(7258118400000L) Long takenAtMs,
            @Min(-2208988800000L) @Max(7258118400000L) Long modifiedAtMs,
            @Min(1) @Max(200000) Integer width, @Min(1) @Max(200000) Integer height,
            @PositiveOrZero @Max(31536000000L) Long durationMs,
            @DecimalMin("-90") @DecimalMax("90") Double latitude,
            @DecimalMin("-180") @DecimalMax("180") Double longitude,
            @DecimalMin("-20000") @DecimalMax("100000") Double altitude,
            Boolean favorite, @Pattern(regexp="PHOTO|VIDEO|LIVE|SCREENSHOT|PANORAMA|OTHER") String mediaSubtype,
            @PositiveOrZero Long nativeFlags, @Size(max=200) List<@Valid Album> albums) {}

    @Transactional
    public void save(long user, SourceInput input) {
        drive.resolveNodeAccess(user, input.spaceId(), input.nodeId(), true, true);
        var source = drive.mediaSource(user, input.spaceId(), input.nodeId(), input.versionId());
        if (MediaTimelineService.detectMediaType(source.name(), source.mimeType()) == null)
            throw BizException.conflict("仅支持媒体文件");
        // Metadata is bound to actual verified bytes, not the latest arbitrary file version.
        if (source.etag() == null || !source.etag().equalsIgnoreCase(input.sha256()))
            throw BizException.conflict("媒体内容版本已变化，无法关联来源信息");
        if ((input.latitude() == null) != (input.longitude() == null)
                || input.latitude() != null && (!Double.isFinite(input.latitude()) || !Double.isFinite(input.longitude()))
                || input.altitude() != null && (!Double.isFinite(input.altitude()) || input.latitude() == null))
            throw BizException.conflict("媒体地理位置无效");
        db.update("INSERT INTO media_asset_source(version_id,user_id,platform,device_id,asset_id,original_filename,taken_at,modified_at,width,height,duration_ms,latitude,longitude,altitude,favorite,media_subtype,native_flags,albums,updated_at) "
                + "VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,UTC_TIMESTAMP(3)) ON DUPLICATE KEY UPDATE "
                + "original_filename=VALUES(original_filename),taken_at=VALUES(taken_at),modified_at=VALUES(modified_at),width=VALUES(width),height=VALUES(height),duration_ms=VALUES(duration_ms),"
                + "latitude=VALUES(latitude),longitude=VALUES(longitude),altitude=VALUES(altitude),favorite=VALUES(favorite),media_subtype=VALUES(media_subtype),native_flags=VALUES(native_flags),albums=VALUES(albums),updated_at=UTC_TIMESTAMP(3)",
                source.versionId(), user, input.platform(), input.deviceId(), input.assetId(), input.originalFilename(),
                utc(input.takenAtMs()), utc(input.modifiedAtMs()), input.width(), input.height(), input.durationMs(),
                input.latitude(), input.longitude(), input.altitude(), input.favorite(), input.mediaSubtype(), input.nativeFlags(),
                json.writeValueAsString(input.albums() == null ? List.of() : input.albums()));
    }
    public record BackupSnapshotItem(String nodeId, String sourceId, String assetId, String platform,
            String originalFilename, String filename, long size, String sha256, Long modifiedAtMs,
            Long takenAtMs, Integer width, Integer height, String mediaType, boolean livePhoto,
            boolean livePhotoComplete, String videoSha256, Long videoSize) {}
    public record BackupSnapshotPage(int snapshotVersion, List<BackupSnapshotItem> items,
            String nextNodeId, String nextSourceId) {}

    // Read-only, destination-local snapshot. Return every source identity, not just the latest device.
    @Transactional(readOnly = true)
    public BackupSnapshotPage backupSnapshot(long user, long space, long parent, long afterNode, long afterSource, int limit) {
        if (space <= 0 || parent < 0 || afterNode < 0 || afterSource < 0) throw BizException.conflict("备份目录或游标无效");
        if (db.queryForList("SELECT id FROM space WHERE id=? AND kind IN ('PERSONAL','SHARED') AND deleted=0 AND status='ACTIVE'", space).isEmpty())
            throw BizException.notFound("备份空间不存在");
        drive.access(user, space, false, true);
        if (parent > 0) {
            if (drive.isProtectedMedia(space, parent) || !"FOLDER".equals(drive.getNode(space, parent, false).nodeType()))
                throw BizException.notFound("备份目录不可用");
            drive.ancestors(space, parent);
            drive.resolveNodeAccess(user, space, parent, true, false);
        }
        int size = Math.max(1, Math.min(2000, limit));
        var rows = db.query("""
                SELECT n.id node_id, COALESCE(src.id,0) source_id, src.asset_id,src.platform,src.original_filename,
                       n.name,b.size_bytes,b.sha256,src.modified_at,COALESCE(src.taken_at,m.taken_at) taken_at,
                       COALESCE(src.width,m.width) width,COALESCE(src.height,m.height) height,v.mime_type,
                       (lp.photo_version_id IS NOT NULL OR COALESCE(src.media_subtype,'')='LIVE') is_live,
                       (lp.photo_version_id IS NOT NULL AND vb.id IS NOT NULL
                          AND (lp.poster_node_id IS NULL OR pb.id IS NOT NULL)) live_complete,
                       vb.sha256 video_sha256,vb.size_bytes video_size
                FROM file_node n
                JOIN file_version v ON v.id=n.current_version_id AND v.file_id=n.id
                JOIN blob_object b ON b.id=v.blob_id
                LEFT JOIN media_asset_source src ON src.version_id=v.id AND src.user_id=?
                LEFT JOIN media_metadata m ON m.version_id=v.id
                LEFT JOIN live_photo_pair lp ON lp.photo_version_id=v.id
                LEFT JOIN file_node vn ON vn.id=lp.video_node_id AND vn.space_id=n.space_id AND vn.deleted_at IS NULL AND vn.live_photo_owner_id=n.id
                LEFT JOIN file_version vv ON vv.id=lp.video_version_id AND vv.file_id=vn.id
                LEFT JOIN blob_object vb ON vb.id=vv.blob_id
                LEFT JOIN file_node pn ON pn.id=lp.poster_node_id AND pn.space_id=n.space_id AND pn.deleted_at IS NULL AND pn.live_photo_owner_id=n.id
                LEFT JOIN file_version pv ON pv.id=lp.poster_version_id AND pv.file_id=pn.id
                LEFT JOIN blob_object pb ON pb.id=pv.blob_id
                WHERE n.space_id=? AND n.parent_id=? AND n.node_type='FILE' AND n.deleted_at IS NULL
                  AND n.hidden=FALSE AND n.live_photo_owner_id IS NULL
                  AND NOT EXISTS (SELECT 1 FROM file_node_closure c JOIN file_node a ON a.id=c.ancestor_id AND a.space_id=c.space_id
                    WHERE c.space_id=n.space_id AND c.descendant_id=n.id AND (a.hidden=TRUE OR a.deleted_at IS NOT NULL))
                  AND (v.mime_type LIKE 'image/%' OR v.mime_type LIKE 'video/%'
                    OR LOWER(SUBSTRING_INDEX(n.name,'.',-1)) IN ('jpg','jpeg','png','webp','gif','bmp','heic','heif','avif','mp4','mov','mkv','webm','avi','m4v','3gp'))
                  AND (n.id>? OR (n.id=? AND COALESCE(src.id,0)>?))
                ORDER BY n.id,COALESCE(src.id,0) LIMIT ?
                """, (rs, index) -> new BackupSnapshotItem(rs.getString("node_id"),rs.getString("source_id"),
                rs.getString("asset_id"),rs.getString("platform"),rs.getString("original_filename"),rs.getString("name"),
                rs.getLong("size_bytes"),rs.getString("sha256"),epochMs(rs.getObject("modified_at",LocalDateTime.class)),
                epochMs(rs.getObject("taken_at",LocalDateTime.class)),rs.getObject("width",Integer.class),rs.getObject("height",Integer.class),
                MediaTimelineService.detectMediaType(rs.getString("name"),rs.getString("mime_type")),
                rs.getBoolean("is_live"),rs.getBoolean("live_complete"),rs.getString("video_sha256"),rs.getObject("video_size",Long.class)),
                user,space,parent,afterNode,afterNode,afterSource,size+1);
        boolean more = rows.size() > size;
        var page = List.copyOf(rows.subList(0, Math.min(size, rows.size())));
        var last = more ? page.get(page.size()-1) : null;
        return new BackupSnapshotPage(1,page,last == null ? null : last.nodeId(),last == null ? null : last.sourceId());
    }
    private static Long epochMs(LocalDateTime time) {
        return time == null ? null : time.toInstant(ZoneOffset.UTC).toEpochMilli();
    }

    private static LocalDateTime utc(Long ms) {
        return ms == null ? null : LocalDateTime.ofInstant(Instant.ofEpochMilli(ms), ZoneOffset.UTC);
    }
}
