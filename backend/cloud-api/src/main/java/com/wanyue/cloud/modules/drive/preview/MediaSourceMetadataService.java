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
    private static final JsonMapper json = new JsonMapper();
    public MediaSourceMetadataService(JdbcTemplate db, DriveService drive) { this.db = db; this.drive = drive; }
    private static String digest(Object value) {
        try {
            return java.util.HexFormat.of().formatHex(java.security.MessageDigest.getInstance("SHA-256")
                    .digest(json.writeValueAsBytes(value)));
        } catch (java.security.NoSuchAlgorithmException e) { throw new IllegalStateException(e); }
    }

    public record Delta(int snapshotVersion, String revision, boolean unchanged,
                        List<BackupSnapshotItem> items, String nextNodeId, String nextSourceId) {}

    @Transactional(readOnly=true)
    public Delta changes(long user,long space,long parent,long node,long source,int limit,String known) {
        var page = backupSnapshot(user,space,parent,node,source,limit);
        String revision = digest(List.of(2,user,space,parent,node,source,limit,page));
        boolean same = revision.equals(known);
        return new Delta(2,revision,same,same ? List.of() : page.items(),page.nextNodeId(),page.nextSourceId());
    }

    public record Duplicate(String nodeId,String filename) {}
    public record Group(String kind,List<Duplicate> files) {}

    @Transactional(readOnly=true)
    public List<Group> duplicates(long user,long space,long parent) {
        var groups = new java.util.LinkedHashMap<String,java.util.Map<String,Duplicate>>();
        long node=0, source=0;
        while (true) {
            var page = backupSnapshot(user,space,parent,node,source,2000);
            for (var row : page.items()) {
                if (row.mediaType()==null || row.sha256()==null || row.sha256().length()!=64 || row.size()<=0) continue;
                String kind = row.livePhoto() ? "LIVE" : row.mediaType();
                if (row.livePhoto() && (!row.livePhotoComplete() || row.videoSha256()==null
                        || row.videoSha256().length()!=64 || row.videoSize()==null || row.videoSize()<=0)) continue;
                String key = kind+":"+row.size()+":"+row.sha256().toLowerCase(java.util.Locale.ROOT)
                        +":"+row.videoSize()+":"+String.valueOf(row.videoSha256()).toLowerCase(java.util.Locale.ROOT);
                groups.computeIfAbsent(key,k -> new java.util.LinkedHashMap<>())
                        .putIfAbsent(row.nodeId(),new Duplicate(row.nodeId(),row.filename()));
            }
            if (page.nextNodeId()==null) break;
            node=Long.parseLong(page.nextNodeId());
            source=Long.parseLong(page.nextSourceId());
        }
        return groups.entrySet().stream().filter(e -> e.getValue().size()>1)
                .map(e -> new Group(e.getKey().split(":",2)[0],List.copyOf(e.getValue().values()))).toList();
    }

    public record Proof(@Positive long spaceId,@PositiveOrZero long parentId,
            @NotNull @Pattern(regexp="IMAGE|VIDEO|LIVE") String kind,
            @NotNull @Pattern(regexp="[0-9a-f]{64}") String sha256,@Positive long size,
            @Pattern(regexp="[0-9a-f]{64}") String videoSha256,@Positive Long videoSize,
            @NotNull @Pattern(regexp="[a-zA-Z0-9_-]{1,64}") String deviceId,
            @NotNull @Pattern(regexp="[0-9a-f]{64}") String assetId,
            @Min(-2208988800000L) @Max(7258118400000L) Long modifiedAtMs,
            @Size(max=255) String originalFilename,@Pattern(regexp="[0-9a-fA-F-]{36}") String ticket) {}
    static String pairKey(String photo,long size,String video,long videoSize) {
        return digest(List.of(photo.toLowerCase(java.util.Locale.ROOT),size,video.toLowerCase(java.util.Locale.ROOT),videoSize));
    }

    public record Decision(String outcome,String nodeId) {}

    @Transactional
    public Decision reconcile(long user,Proof p) {
        boolean live = "LIVE".equals(p.kind());
        if (live && (p.videoSha256()==null || p.videoSize()==null || p.ticket()==null))
            throw BizException.conflict("缺少实况视频信息");
        drive.lockBackupDirectory(user,p.spaceId(),p.parentId());
        var hit = drive.matchBackup(p.spaceId(),p.parentId(),p.sha256(),p.size(),p.kind(),p.videoSha256(),p.videoSize());
        if (hit!=null) {
            drive.resolveNodeAccess(user,p.spaceId(),hit.node(),true,true);
            db.update("""
                    INSERT INTO media_asset_source(version_id,user_id,platform,device_id,asset_id,
                        original_filename,modified_at,media_subtype,updated_at)
                    VALUES (?,?,'IOS',?,?,?,?,?,UTC_TIMESTAMP(3)) ON DUPLICATE KEY UPDATE id=id
                    """,hit.version(),user,p.deviceId(),p.assetId(),p.originalFilename(),utc(p.modifiedAtMs()),
                    "IMAGE".equals(p.kind()) ? "PHOTO" : p.kind());
            return new Decision("REUSED",Long.toString(hit.node()));
        }
        if (!live) return new Decision("MISSING",null);
        String key = pairKey(p.sha256(),p.size(),p.videoSha256(),p.videoSize());
        var active = db.queryForList("""
                SELECT ticket,user_id FROM photo_backup_live_claim WHERE space_id=? AND parent_id=?
                  AND pair_key=UNHEX(?) AND expires_at>UTC_TIMESTAMP(3) FOR UPDATE
                """,p.spaceId(),p.parentId(),key);
        if (!active.isEmpty() && (!p.ticket().equals(active.get(0).get("ticket"))
                || ((Number)active.get(0).get("user_id")).longValue()!=user)) return new Decision("BUSY",null);
        db.update("""
                INSERT INTO photo_backup_live_claim(space_id,parent_id,pair_key,user_id,ticket,expires_at)
                VALUES (?,?,UNHEX(?),?,?,DATE_ADD(UTC_TIMESTAMP(3),INTERVAL 2 HOUR))
                ON DUPLICATE KEY UPDATE user_id=VALUES(user_id),ticket=VALUES(ticket),expires_at=VALUES(expires_at)
                """,p.spaceId(),p.parentId(),key,user,p.ticket());
        return new Decision("RESERVED",null);
    }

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
                       (lp.photo_version_id IS NOT NULL OR EXISTS (SELECT 1 FROM media_asset_source ls
                           WHERE ls.version_id=v.id AND ls.media_subtype='LIVE')
                           OR EXISTS (SELECT 1 FROM upload_session us WHERE us.file_id=n.id AND us.backup_conflict='LIVE'
                               AND us.completion_sha256=b.sha256)) is_live,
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
