package com.wanyue.cloud.modules.ops;

import com.wanyue.cloud.common.result.R;
import com.wanyue.cloud.common.security.SecurityContextUtil;
import org.springframework.security.access.prepost.PreAuthorize;
import org.springframework.security.core.Authentication;
import org.springframework.web.bind.annotation.*;

import java.util.Map;

/**
 * 运维、审计与可观测性后台接口。
 */
@RestController
@RequestMapping("/api/v1/admin")
@PreAuthorize("hasRole('SUPER_ADMIN')")
public class AdminOpsController {
    private final AsyncJobWorkerService jobs;
    private final StorageGcService gc;
    private final RequestObservabilityFilter observability;
    private final ErrorReportService errorReports;
    private final AdminOpsService opsService;
    private final AdminAuditService auditService;

    public AdminOpsController(
            AsyncJobWorkerService jobs,
            StorageGcService gc,
            RequestObservabilityFilter observability,
            ErrorReportService errorReports,
            AdminOpsService opsService,
            AdminAuditService auditService) {
        this.jobs = jobs;
        this.gc = gc;
        this.observability = observability;
        this.errorReports = errorReports;
        this.opsService = opsService;
        this.auditService = auditService;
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
    public R<Void> retryJob(Authentication auth, @PathVariable long id) {
        jobs.retryDeadLetter(id);
        auditService.record(SecurityContextUtil.currentUserId(auth), "RETRY_ASYNC_JOB", "ASYNC_JOB", String.valueOf(id), "重试异步任务 #" + id);
        return R.ok();
    }

    @PostMapping("/jobs/retry-dead-letter")
    public R<Map<String, Object>> retryAllDeadLetter(Authentication auth) {
        int count = jobs.retryAllDeadLetter();
        auditService.record(SecurityContextUtil.currentUserId(auth), "RETRY_ALL_DEAD_LETTER", "ASYNC_JOB", "DEAD_LETTER", "批量重试死信任务 " + count + " 条");
        return R.ok(Map.of("retried", count));
    }

    @DeleteMapping("/jobs/{id}")
    public R<Void> discardJob(Authentication auth, @PathVariable long id) {
        jobs.discardDeadLetter(id);
        auditService.record(SecurityContextUtil.currentUserId(auth), "DISCARD_ASYNC_JOB", "ASYNC_JOB", String.valueOf(id), "丢弃死信任务 #" + id);
        return R.ok();
    }

    @PostMapping("/storage/gc")
    public R<Map<String, Object>> runStorageGc(
            Authentication auth,
            @RequestParam(defaultValue = "true") boolean dryRun,
            @RequestParam(defaultValue = "60") int graceMinutes) {
        var res = gc.scanAndCollect(dryRun, graceMinutes);
        if (!dryRun) {
            auditService.record(SecurityContextUtil.currentUserId(auth), "STORAGE_GC", "STORAGE", "ALL",
                    "执行孤儿存储回收（宽限 " + graceMinutes + " 分钟），删除 " + res.get("deletedCount") + " 个对象");
        }
        return R.ok(res);
    }

    @PostMapping("/storage/purge-trash")
    public R<Map<String, Object>> purgeExpiredTrash(Authentication auth) {
        var res = gc.purgeExpiredTrash();
        auditService.record(SecurityContextUtil.currentUserId(auth), "PURGE_EXPIRED_TRASH", "TRASH", "ALL",
                "手动清理过期回收站，清理 " + res.get("purgedNodes") + " 个节点");
        return R.ok(res);
    }

    @GetMapping("/search/consistency")
    public R<Map<String, Object>> searchConsistency() {
        return R.ok(opsService.searchConsistency());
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

    @GetMapping("/audit-logs")
    public R<Map<String, Object>> listAuditLogs(
            @RequestParam(required = false) String action,
            @RequestParam(required = false) String keyword,
            @RequestParam(defaultValue = "1") int page,
            @RequestParam(defaultValue = "20") int pageSize) {
        return R.ok(auditService.query(action, keyword, page, pageSize));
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
        return R.ok(opsService.traceTimeline(traceId));
    }

    @PutMapping("/error-reports/{id}/resolve")
    public R<Void> resolveErrorReport(Authentication auth, @PathVariable long id) {
        errorReports.resolve(id);
        auditService.record(SecurityContextUtil.currentUserId(auth), "RESOLVE_ERROR", "ERROR_REPORT", String.valueOf(id), "标记异常 #" + id + " 已处理");
        return R.ok();
    }

    @DeleteMapping("/error-reports/resolved")
    public R<Map<String, Object>> clearResolvedErrorReports(Authentication auth) {
        int deleted = errorReports.clearResolved();
        auditService.record(SecurityContextUtil.currentUserId(auth), "CLEAR_RESOLVED_ERRORS", "ERROR_REPORT", "RESOLVED", "清空已处理异常 " + deleted + " 条");
        return R.ok(Map.of("deleted", deleted));
    }
}
