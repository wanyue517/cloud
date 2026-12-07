package com.wanyue.cloud.modules.ops;

import com.wanyue.cloud.common.result.R;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.security.access.prepost.PreAuthorize;
import org.springframework.web.bind.annotation.*;

import java.util.*;

/**
 * 运维与可观测性后台接口（阶段 14: T165 / T166 / T167 / T172 / T173）。
 */
@RestController
@RequestMapping("/api/v1/admin")
@PreAuthorize("hasRole('SUPER_ADMIN')")
public class AdminOpsController {
    private final AsyncJobWorkerService jobs;
    private final StorageGcService gc;
    private final RequestObservabilityFilter observability;
    private final ErrorReportService errorReports;
    private final JdbcTemplate db;

    public AdminOpsController(
            AsyncJobWorkerService jobs,
            StorageGcService gc,
            RequestObservabilityFilter observability,
            ErrorReportService errorReports,
            JdbcTemplate db) {
        this.jobs = jobs;
        this.gc = gc;
        this.observability = observability;
        this.errorReports = errorReports;
        this.db = db;
    }

    @GetMapping("/jobs")
    public R<Map<String, Object>> listJobs(
            @RequestParam(required = false) String status,
            @RequestParam(required = false) String consumerGroup,
            @RequestParam(required = false) String keyword,
            @RequestParam(defaultValue = "1") int page,
            @RequestParam(defaultValue = "20") int pageSize) {
        return R.ok(jobs.listJobs(status, consumerGroup, keyword, page, pageSize));
    }

    @PostMapping("/jobs/{id}/retry")
    public R<Void> retryJob(@PathVariable long id) {
        jobs.retryDeadLetter(id);
        return R.ok();
    }

    @PostMapping("/storage/gc")
    public R<Map<String, Object>> runStorageGc(
            @RequestParam(defaultValue = "true") boolean dryRun,
            @RequestParam(defaultValue = "60") int graceMinutes) {
        return R.ok(gc.scanAndCollect(dryRun, graceMinutes));
    }

    @PostMapping("/storage/purge-trash")
    public R<Map<String, Object>> purgeExpiredTrash() {
        return R.ok(gc.purgeExpiredTrash());
    }

    @GetMapping("/search/consistency")
    public R<Map<String, Object>> searchConsistency() {
        Long totalFiles = db.queryForObject(
                "SELECT COUNT(*) FROM file_node WHERE node_type='FILE' AND deleted_at IS NULL", Long.class);
        Long indexedFiles = db.queryForObject(
                "SELECT COUNT(DISTINCT node_id) FROM search_text_chunk", Long.class);
        Long pendingOutbox = db.queryForObject(
                "SELECT COUNT(*) FROM search_outbox WHERE status='PENDING'", Long.class);
        Long orphanChunks = db.queryForObject(
                "SELECT COUNT(*) FROM search_text_chunk c LEFT JOIN file_node n ON n.id=c.node_id WHERE n.id IS NULL OR n.deleted_at IS NOT NULL",
                Long.class);
        Map<String, Object> report = new LinkedHashMap<>();
        report.put("totalFiles", totalFiles == null ? 0L : totalFiles);
        report.put("indexedFiles", indexedFiles == null ? 0L : indexedFiles);
        report.put("pendingOutbox", pendingOutbox == null ? 0L : pendingOutbox);
        report.put("orphanChunks", orphanChunks == null ? 0L : orphanChunks);
        report.put("consistent", (orphanChunks == null || orphanChunks == 0L) && (pendingOutbox == null || pendingOutbox == 0L));
        return R.ok(report);
    }

    @GetMapping("/logs")
    public R<Map<String, Object>> logs(
            @RequestParam(required = false) String errorType,
            @RequestParam(required = false) String traceId,
            @RequestParam(required = false) String keyword,
            @RequestParam(defaultValue = "1") int page,
            @RequestParam(defaultValue = "20") int pageSize) {
        return R.ok(observability.snapshot(errorType, traceId, keyword, page, pageSize));
    }

    @GetMapping("/error-reports")
    public R<Map<String, Object>> listErrorReports(
            @RequestParam(required = false) Boolean resolved,
            @RequestParam(required = false) String level,
            @RequestParam(required = false) String errorType,
            @RequestParam(required = false) String traceId,
            @RequestParam(required = false) String keyword,
            @RequestParam(defaultValue = "1") int page,
            @RequestParam(required = false) Integer pageSize,
            @RequestParam(required = false) Integer limit) {
        int size = pageSize != null ? pageSize : (limit != null ? limit : 20);
        return R.ok(errorReports.list(resolved, level, errorType, traceId, keyword, page, size));
    }

    @GetMapping("/traces/{traceId}")
    public R<Map<String, Object>> traceTimeline(@PathVariable String traceId) {
        String clean = traceId == null ? "" : traceId.trim();
        var reqs = observability.findByTraceId(clean);
        var errs = errorReports.findByTraceId(clean);
        List<Map<String, Object>> timeline = new ArrayList<>();
        for (var r : reqs) {
            Map<String, Object> node = new LinkedHashMap<>();
            node.put("kind", "REQUEST");
            node.put("at", r.getOrDefault("startedAt", r.get("at")));
            node.put("finishedAt", r.get("at"));
            node.put("method", r.get("method"));
            node.put("path", r.get("path"));
            node.put("status", r.get("status"));
            node.put("errorType", r.get("errorType"));
            node.put("durationMs", r.get("durationMs"));
            node.put("userId", r.get("userId"));
            timeline.add(node);
        }
        for (var e : errs) {
            Map<String, Object> node = new LinkedHashMap<>();
            node.put("kind", "ERROR");
            node.put("id", e.get("id"));
            node.put("at", e.get("createdAt"));
            node.put("method", e.get("method"));
            node.put("path", e.get("path"));
            node.put("status", e.get("httpStatus"));
            node.put("errorCode", e.get("errorCode"));
            node.put("errorType", e.get("errorType"));
            node.put("level", e.get("level"));
            node.put("exceptionClass", e.get("exceptionClass"));
            node.put("message", e.get("message"));
            node.put("stackTrace", e.get("stackTrace"));
            node.put("userId", e.get("userId"));
            node.put("resolved", e.get("resolved"));
            timeline.add(node);
        }
        timeline.sort(Comparator.comparing(m -> String.valueOf(m.getOrDefault("at", ""))));
        Map<String, Object> out = new LinkedHashMap<>();
        out.put("traceId", clean);
        out.put("requestCount", reqs.size());
        out.put("errorCount", errs.size());
        out.put("timeline", timeline);
        return R.ok(out);
    }

    @PutMapping("/error-reports/{id}/resolve")
    public R<Void> resolveErrorReport(@PathVariable long id) {
        errorReports.resolve(id);
        return R.ok();
    }

    @DeleteMapping("/error-reports/resolved")
    public R<Map<String, Object>> clearResolvedErrorReports() {
        return R.ok(Map.of("deleted", errorReports.clearResolved()));
    }
}
