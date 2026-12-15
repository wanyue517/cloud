package com.wanyue.cloud.modules.drive.preview;

import com.wanyue.cloud.common.result.R;
import com.wanyue.cloud.common.security.UserIdPrincipal;
import org.springframework.security.core.Authentication;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;

@RestController
@RequestMapping("/api/v1/media")
public class MediaTimelineController {
    private final MediaTimelineService timelineService;

    private final MediaSourceMetadataService sources;
    @GetMapping("/backup/changes")
    public R<MediaSourceMetadataService.Delta> changes(Authentication auth,@RequestParam long spaceId,
            @RequestParam(defaultValue="0") long parentId,@RequestParam(defaultValue="0") long afterNodeId,
            @RequestParam(defaultValue="0") long afterSourceId,@RequestParam(defaultValue="2000") int limit,
            @RequestParam(required=false) String revision) {
        return R.ok(sources.changes(((UserIdPrincipal)auth.getPrincipal()).userId(),spaceId,parentId,afterNodeId,afterSourceId,limit,revision));
    }

    @GetMapping("/backup/duplicates")
    public R<java.util.List<MediaSourceMetadataService.Group>> duplicates(Authentication auth,@RequestParam long spaceId,
            @RequestParam(defaultValue="0") long parentId) {
        return R.ok(sources.duplicates(((UserIdPrincipal)auth.getPrincipal()).userId(),spaceId,parentId));
    }

    @org.springframework.web.bind.annotation.PostMapping("/backup/reconcile")
    public R<MediaSourceMetadataService.Decision> reconcile(Authentication auth,
            @jakarta.validation.Valid @org.springframework.web.bind.annotation.RequestBody MediaSourceMetadataService.Proof proof) {
        return R.ok(sources.reconcile(((UserIdPrincipal)auth.getPrincipal()).userId(),proof));
    }
    public MediaTimelineController(MediaTimelineService timelineService, MediaSourceMetadataService sources) {
        this.timelineService = timelineService;
        this.sources = sources;
    }

    @org.springframework.web.bind.annotation.PostMapping("/source")
    public R<Void> saveSource(Authentication auth, @jakarta.validation.Valid @org.springframework.web.bind.annotation.RequestBody MediaSourceMetadataService.SourceInput input) {
        sources.save(((UserIdPrincipal) auth.getPrincipal()).userId(), input);
        return R.ok();
    }

    @GetMapping("/backup/snapshot")
    public R<MediaSourceMetadataService.BackupSnapshotPage> backupSnapshot(
            Authentication auth, @RequestParam long spaceId,
            @RequestParam(defaultValue = "0") long parentId,
            @RequestParam(defaultValue = "0") long afterNodeId,
            @RequestParam(defaultValue = "0") long afterSourceId,
            @RequestParam(defaultValue = "2000") int limit) {
        return R.ok(sources.backupSnapshot(((UserIdPrincipal) auth.getPrincipal()).userId(),
                spaceId, parentId, afterNodeId, afterSourceId, limit));
    }

    @GetMapping("/timeline")
    public R<MediaTimelineService.TimelinePage> timeline(
            Authentication auth,
            @RequestParam(required = false) Long spaceId,
            @RequestParam(defaultValue = "ALL") String mediaType,
            @RequestParam(defaultValue = "1") int page,
            @RequestParam(defaultValue = "60") int pageSize,
            @RequestParam(defaultValue = "TAKEN") String sortBy) {
        long userId = ((UserIdPrincipal) auth.getPrincipal()).userId();
        return R.ok(timelineService.listTimeline(userId, spaceId, mediaType, page, pageSize, sortBy));
    }
}
