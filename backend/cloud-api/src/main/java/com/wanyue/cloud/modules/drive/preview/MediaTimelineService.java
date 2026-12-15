package com.wanyue.cloud.modules.drive.preview;

import com.wanyue.cloud.modules.drive.DriveService;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;

import java.time.LocalDateTime;
import java.time.ZoneOffset;
import java.util.*;

@Service
public class MediaTimelineService {
    private static final Set<String> IMAGE_EXTS = Set.of(
            "jpg", "jpeg", "jpe", "png", "webp", "gif", "bmp", "avif",
            "heic", "heif", "hif", "heics",
            "dng", "raw", "cr2", "cr3", "nef", "arw", "orf", "rw2", "raf",
            "tif", "tiff", "jp2"
    );
    private static final Set<String> VIDEO_EXTS = Set.of(
            "mp4", "mov", "qt", "mkv", "webm", "avi", "m4v", "3gp", "3g2", "mts", "m2ts", "flv", "wmv", "ogv"
    );

    private final JdbcTemplate db;
    public MediaTimelineService(JdbcTemplate db, DriveService drive) {
        this.db = db;
    }

    public record TimelineItem(
            String id,
            String spaceId,
            String spaceName,
            String parentId,
            String name,
            long size,
            String mimeType,
            String mediaType,
            String takenAt,
            String dateGroup,
            Integer width,
            Integer height,
            Integer durationSeconds,
            String currentVersionId,
            long revision,
            String captureTimeSource,
            String captureLocalTime,
            Integer timezoneOffset,
            String uploadedAt,
            boolean livePhoto) {}

    public record TimelinePage(
            List<TimelineItem> items,
            long total,
            int page,
            int pageSize,
            boolean hasMore) {}

    public static String detectMediaType(String name, String mimeType) {
        String mime = mimeType == null ? "" : mimeType.toLowerCase(Locale.ROOT);
        if (mime.startsWith("image/")) return "IMAGE";
        if (mime.startsWith("video/")) return "VIDEO";
        String ext = extractExt(name);
        if (IMAGE_EXTS.contains(ext)) return "IMAGE";
        if (VIDEO_EXTS.contains(ext)) return "VIDEO";
        return null;
    }

    private static String extractExt(String name) {
        if (name == null) return "";
        int dot = name.lastIndexOf('.');
        return dot >= 0 && dot < name.length() - 1 ? name.substring(dot + 1).toLowerCase(Locale.ROOT) : "";
    }

    /**
     * 云端相册时光轴分页查询：
     * - sortBy=TAKEN（默认）：按原相册时间 / EXIF 拍摄时间 / 原相册修改时间 / 上传时间 倒序排列
     * - sortBy=UPLOADED：按云端上传时间倒序排列
     * - 严格排除 PRIVATE 私密空间、隐藏文件（hidden=TRUE）、回收站文件及无权/失权共享项
     */
    public TimelinePage listTimeline(long user, Long spaceId, String mediaTypeFilter, int page, int pageSize) {
        return listTimeline(user, spaceId, mediaTypeFilter, page, pageSize, "TAKEN");
    }

    public TimelinePage listTimeline(long user, Long spaceId, String mediaTypeFilter, int page, int pageSize, String sortBy) {
        int safePage = Math.max(1, page);
        int safeSize = Math.max(1, Math.min(200, pageSize));
        String typeFilter = mediaTypeFilter == null ? "ALL" : mediaTypeFilter.strip().toUpperCase(Locale.ROOT);
        boolean byUpload = "UPLOADED".equalsIgnoreCase(sortBy == null ? "" : sortBy.strip());

        // Space-level visibility is equivalent to resolveSpaceRole for ordinary
        // personal/shared spaces; explicitly exclude hidden ancestors even when vault is unlocked.
        String from = " FROM file_node n JOIN space s ON s.id=n.space_id AND s.deleted=0 AND s.status='ACTIVE' AND s.kind IN ('PERSONAL','SHARED') "
                + "JOIN file_version v ON v.id=n.current_version_id JOIN blob_object b ON b.id=v.blob_id "
                + "LEFT JOIN media_metadata m ON m.version_id=v.id "
                + "WHERE n.live_photo_owner_id IS NULL AND n.node_type='FILE' AND n.deleted_at IS NULL AND n.hidden=FALSE "
                + "AND NOT EXISTS (SELECT 1 FROM file_node_closure c JOIN file_node a ON a.id=c.ancestor_id AND a.space_id=c.space_id "
                + "WHERE c.space_id=n.space_id AND c.descendant_id=n.id AND (a.hidden=TRUE OR a.deleted_at IS NOT NULL)) "
                + "AND (s.owner_user_id=? OR (s.kind='SHARED' AND EXISTS (SELECT 1 FROM space_member sm WHERE sm.space_id=s.id AND sm.user_id=? AND sm.deleted=0 AND sm.role IS NOT NULL AND (sm.expires_at IS NULL OR sm.expires_at>UTC_TIMESTAMP(3))))) ";
        List<Object> args = new ArrayList<>(List.of(user,user));
        if (spaceId != null && spaceId > 0) { from += "AND n.space_id=? "; args.add(spaceId); }
        String detected = "COALESCE(m.media_type,CASE WHEN v.mime_type LIKE 'image/%' THEN 'IMAGE' WHEN v.mime_type LIKE 'video/%' THEN 'VIDEO' "
                + "WHEN n.name LIKE '%.%' AND LOWER(SUBSTRING_INDEX(n.name,'.',-1)) IN ('jpg','jpeg','jpe','png','webp','gif','bmp','heic','heif','hif','heics','avif','dng','raw','cr2','cr3','nef','arw','orf','rw2','raf','tif','tiff','jp2') THEN 'IMAGE' "
                + "WHEN n.name LIKE '%.%' AND LOWER(SUBSTRING_INDEX(n.name,'.',-1)) IN ('mp4','mov','qt','mkv','webm','avi','m4v','3gp','3g2','mts','m2ts','flv','wmv','ogv') THEN 'VIDEO' END)";
        String image = detected + "='IMAGE'";
        String video = detected + "='VIDEO'";
        from += "AND " + ("IMAGE".equals(typeFilter) ? image : "VIDEO".equals(typeFilter) ? video : "(" + image + " OR " + video + ")") + " ";
        long total = db.queryForObject("SELECT COUNT(*)" + from, Long.class, args.toArray());
        long offset = (long)(safePage - 1) * safeSize;
        // Native source belongs to the requesting account only. Other members see file-derived metadata.
        String sourceJoin = "LEFT JOIN media_asset_source src ON src.id=(SELECT ms.id FROM media_asset_source ms WHERE ms.version_id=v.id AND ms.user_id=? ORDER BY ms.updated_at DESC, ms.id DESC LIMIT 1) ";
        String timeCols = byUpload
                ? "n.created_at sort_time, NULL local_time, 'UPLOAD' time_source, NULL timezone_offset,"
                : "COALESCE(src.taken_at,m.taken_at,src.modified_at,n.created_at) sort_time, "
                        + "CASE WHEN src.taken_at IS NULL AND m.taken_at IS NOT NULL THEN m.taken_local ELSE NULL END local_time,"
                        + "CASE WHEN src.taken_at IS NOT NULL THEN 'NATIVE' WHEN m.taken_at IS NOT NULL THEN COALESCE(m.time_source,'LEGACY') WHEN src.modified_at IS NOT NULL THEN 'NATIVE' ELSE 'UPLOAD' END time_source,"
                        + "CASE WHEN src.taken_at IS NULL AND m.taken_at IS NOT NULL THEN m.timezone_offset ELSE NULL END timezone_offset,";
        String select = "SELECT n.id,n.space_id,s.name space_name,n.parent_id,n.name,n.current_version_id,n.revision,b.size_bytes,v.mime_type,"
                + timeCols
                + "n.created_at uploaded_at,"
                + "COALESCE(src.width,m.width) width,COALESCE(src.height,m.height) height,"
                + "COALESCE(FLOOR(src.duration_ms/1000),m.duration_seconds) duration_seconds,m.media_type,"
                + "(EXISTS (SELECT 1 FROM live_photo_pair lp WHERE lp.photo_version_id=v.id) "
                + "OR src.media_subtype='LIVE' "
                + "OR EXISTS (SELECT 1 FROM preview_asset pa WHERE pa.version_id=v.id AND pa.asset_type='LIVE_PHOTO_MP4' AND pa.status='READY')) is_live_photo ";
        String pageFrom = from.replace("WHERE n.live_photo_owner_id", sourceJoin + "WHERE n.live_photo_owner_id");
        List<Object> params = new ArrayList<>(); params.add(user); params.addAll(args); params.add(safeSize); params.add(offset);
        List<TimelineItem> items = db.query(select + pageFrom + "ORDER BY sort_time DESC,n.id DESC LIMIT ? OFFSET ?", (rs, rowNum) -> {
            LocalDateTime time = rs.getObject("sort_time", LocalDateTime.class);
            LocalDateTime local = rs.getObject("local_time", LocalDateTime.class);
            String iso = time.toInstant(ZoneOffset.UTC).toString();
            String dateGroup = (local == null ? time : local).toLocalDate().toString();
            String type = rs.getString("media_type");
            if (type == null) type = detectMediaType(rs.getString("name"), rs.getString("mime_type"));
            return new TimelineItem(rs.getString("id"),rs.getString("space_id"),rs.getString("space_name"),rs.getString("parent_id"),
                    rs.getString("name"),rs.getLong("size_bytes"),rs.getString("mime_type"),type,iso,dateGroup,
                    rs.getObject("width",Integer.class),rs.getObject("height",Integer.class),rs.getObject("duration_seconds",Integer.class),
                    rs.getString("current_version_id"),rs.getLong("revision"),rs.getString("time_source"),
                    local == null ? null : local.toString(),rs.getObject("timezone_offset",Integer.class),
                    rs.getObject("uploaded_at",LocalDateTime.class).toInstant(ZoneOffset.UTC).toString(),
                    rs.getBoolean("is_live_photo"));
        }, params.toArray());
        return new TimelinePage(items, total, safePage, safeSize, offset + items.size() < total);
    }
}
