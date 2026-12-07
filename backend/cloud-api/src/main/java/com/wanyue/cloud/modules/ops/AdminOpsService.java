package com.wanyue.cloud.modules.ops;

import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;

import java.util.*;

@Service
public class AdminOpsService {
    private final JdbcTemplate db;
    private final RequestObservabilityFilter observability;
    private final ErrorReportService errorReports;

    public AdminOpsService(
            JdbcTemplate db,
            RequestObservabilityFilter observability,
            ErrorReportService errorReports) {
        this.db = db;
        this.observability = observability;
        this.errorReports = errorReports;
    }

    public Map<String, Object> searchConsistency() {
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
        return report;
    }

    public Map<String, Object> traceTimeline(String traceId) {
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
        return out;
    }
}
