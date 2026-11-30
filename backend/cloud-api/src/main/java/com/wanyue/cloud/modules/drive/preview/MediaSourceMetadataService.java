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
    private static LocalDateTime utc(Long ms) {
        return ms == null ? null : LocalDateTime.ofInstant(Instant.ofEpochMilli(ms), ZoneOffset.UTC);
    }
}
