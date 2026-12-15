package com.wanyue.cloud.modules.drive.preview;

import com.wanyue.cloud.modules.drive.DriveService;
import jakarta.annotation.PostConstruct;
import jakarta.annotation.PreDestroy;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Component;
import java.util.concurrent.*;

@Component
public class MediaMetadataWorker {
    private final JdbcTemplate db;
    private final DriveService drive;
    private final boolean enabled;
    private final long maxBytes;
    private final String ffprobe;
    private final ScheduledExecutorService executor = Executors.newSingleThreadScheduledExecutor(r -> {
        Thread t=new Thread(r,"media-metadata"); t.setDaemon(true); return t;
    });
    public MediaMetadataWorker(JdbcTemplate db, DriveService drive,
            @Value("${cloud.media.metadata-worker-enabled:true}") boolean enabled,
            @Value("${cloud.media.metadata-max-source-bytes:268435456}") long maxBytes,
            @Value("${cloud.preview.ffprobe-bin:ffprobe}") String ffprobe) {
        this.db=db;this.drive=drive;this.enabled=enabled;this.maxBytes=maxBytes;this.ffprobe=ffprobe;
    }
    @PostConstruct public void start() { if(enabled) executor.scheduleWithFixedDelay(this::tick,10,5,TimeUnit.SECONDS); }
    @PreDestroy public void stop() { executor.shutdownNow(); }
    private void tick() {
        try {
            for (int i = 0; i < 20 && !Thread.currentThread().isInterrupted(); i++) {
                if (!processNext()) break;
            }
        }
        catch(Exception e) { if(!Thread.currentThread().isInterrupted()) org.slf4j.LoggerFactory.getLogger(getClass()).warn("Media metadata queue unavailable: {}",e.getClass().getSimpleName()); }
    }
    public boolean processNext() throws Exception {
        try(var conn=db.getDataSource().getConnection()) {
            String key="cloudlane:metadata:"+conn.getCatalog();
            try(var st=conn.prepareStatement("SELECT GET_LOCK(?,0)")) {
                st.setString(1,key);try(var rs=st.executeQuery()){if(!rs.next()||rs.getInt(1)!=1)return false;}
            }
            try {
                // Durable discovery covers every upload path, seconds transfers, copies and historic current versions.
                var rows=db.queryForList("SELECT n.id,n.space_id,n.name,v.id version_id,v.mime_type,b.size_bytes,COALESCE(m.attempts,0) attempts "
                        +"FROM file_node n JOIN space s ON s.id=n.space_id AND s.deleted=0 AND s.status='ACTIVE' AND s.kind IN ('PERSONAL','SHARED') "
                        +"JOIN file_version v ON v.id=n.current_version_id JOIN blob_object b ON b.id=v.blob_id LEFT JOIN media_metadata m ON m.version_id=v.id "
                        +"WHERE n.node_type='FILE' AND n.deleted_at IS NULL AND n.hidden=FALSE AND n.live_photo_owner_id IS NULL "
                        +"AND NOT EXISTS (SELECT 1 FROM file_node_closure c JOIN file_node a ON a.id=c.ancestor_id AND a.space_id=c.space_id WHERE c.space_id=n.space_id AND c.descendant_id=n.id AND (a.hidden=TRUE OR a.deleted_at IS NOT NULL)) "
                        +"AND (v.mime_type LIKE 'image/%' OR v.mime_type LIKE 'video/%' OR (n.name LIKE '%.%' AND LOWER(SUBSTRING_INDEX(n.name,'.',-1)) IN ('jpg','jpeg','jpe','png','webp','gif','bmp','heic','heif','hif','heics','avif','dng','raw','cr2','cr3','nef','arw','orf','rw2','raf','tif','tiff','jp2','mp4','mov','qt','mkv','webm','avi','m4v','3gp','3g2','mts','m2ts','flv','wmv','ogv'))) "
                        +"AND (m.version_id IS NULL OR (m.metadata_status='PENDING' AND (m.next_retry_at IS NULL OR m.next_retry_at<=UTC_TIMESTAMP(3)))) ORDER BY v.id LIMIT 1");
                if(rows.isEmpty())return false;
                var row=rows.get(0);
                long node=((Number)row.get("id")).longValue(), space=((Number)row.get("space_id")).longValue(), version=((Number)row.get("version_id")).longValue();
                String type=MediaTimelineService.detectMediaType((String)row.get("name"),(String)row.get("mime_type"));
                if(type==null)return false;
                db.update("INSERT IGNORE INTO media_metadata(version_id,node_id,space_id,media_type) VALUES (?,?,?,?)",version,node,space,type);
                try {
                    if(((Number)row.get("size_bytes")).longValue()>("IMAGE".equals(type)?Math.min(maxBytes,150L*1024*1024):maxBytes)) {
                        db.update("UPDATE media_metadata SET metadata_status='TOO_LARGE' WHERE version_id=?",version);return true;
                    }
                    if(drive.isProtectedMedia(space,node))return true;
                    var source=drive.mediaSourceByVerifiedTicket(space,node,version);
                    var content=drive.materializeMediaSource(source);
                    var d="IMAGE".equals(type)?MediaMetadataExtractor.image(content.path()):new MediaMetadataExtractor.Data();
                    if("VIDEO".equals(type)||!d.parsed||d.width==null||d.height==null) d=MediaMetadataExtractor.probe(content.path(),ffprobe,d);
                    if(drive.isProtectedMedia(space,node))return true;
                    if(d.width!=null&&(d.width<1||d.width>200000))d.width=null;
                    if(d.height!=null&&(d.height<1||d.height>200000))d.height=null;
                    if(d.altitude!=null&&Math.abs(d.altitude)>1000000)d.altitude=null;
                    if(d.orientation!=null&&(d.orientation<1||d.orientation>8))d.orientation=null;
                    db.update("UPDATE media_metadata SET taken_at=COALESCE(?,taken_at),taken_local=COALESCE(?,taken_local),timezone_offset=COALESCE(?,timezone_offset),time_source=COALESCE(?,time_source),width=COALESCE(?,width),height=COALESCE(?,height),duration_ms=COALESCE(?,duration_ms),duration_seconds=COALESCE(?,duration_seconds),latitude=?,longitude=?,altitude=?,location_source=?,orientation=?,camera_make=?,camera_model=?,lens_model=?,aperture=?,iso=?,exposure_time=?,focal_length=?,metadata_status=?,next_retry_at=NULL WHERE version_id=?",
                            d.taken,d.local,d.offset,d.timeSource,d.width,d.height,d.duration,d.duration==null?null:d.duration/1000,
                            d.lat,d.lon,d.altitude,d.locationSource,d.orientation,d.make,d.model,d.lens,d.aperture,d.iso,d.exposure,d.focal,d.parsed?"READY":"UNSUPPORTED",version);
                } catch(Exception e) {
                    if(Thread.currentThread().isInterrupted())throw e;
                    int attempts=((Number)row.get("attempts")).intValue()+1;
                    db.update("UPDATE media_metadata SET attempts=?,metadata_status=?,next_retry_at=TIMESTAMPADD(MINUTE,?,UTC_TIMESTAMP(3)) WHERE version_id=?",attempts,attempts>=5?"FAILED":"PENDING",Math.min(60,1<<attempts),version);
                }
                return true;
            } finally {
                try(var st=conn.prepareStatement("SELECT RELEASE_LOCK(?)")){st.setString(1,key);st.execute();}
            }
        }
    }
}
