package com.wanyue.cloud.modules.ops;

import com.baomidou.mybatisplus.core.toolkit.IdWorker;
import com.wanyue.cloud.common.exception.BizException;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

import java.util.*;
import java.util.function.Consumer;

/**
 * 独立 Worker 消费者组调度与指数退避重试 / 死信队列服务（T165 / T166）。
 */
@Service
public class AsyncJobWorkerService {
    private final JdbcTemplate db;

    public AsyncJobWorkerService(JdbcTemplate db) {
        this.db = db;
    }

    public long enqueue(String consumerGroup, String jobType, String payload, int maxRetries) {
        long id = IdWorker.getId();
        int safeRetries = Math.max(1, Math.min(10, maxRetries));
        db.update(
                "INSERT INTO async_job(id, consumer_group, job_type, payload, status, retry_count, max_retries, next_retry_at) "
                        + "VALUES (?, ?, ?, ?, 'PENDING', 0, ?, UTC_TIMESTAMP(3))",
                id, consumerGroup, jobType, payload, safeRetries);
        return id;
    }

    /**
     * 按消费者组拉取一条到期任务并执行；失败按指数退避重入队，超过最大重试次数自动转入 DEAD_LETTER。
     */
    public boolean pollAndExecuteOne(String consumerGroup, Consumer<Map<String, Object>> handler) {
        // 回收服务重启遗留的卡死 RUNNING 任务（超过 30 分钟无更新自动重置为 PENDING）
        db.update("UPDATE async_job SET status='PENDING', updated_at=UTC_TIMESTAMP(3) "
                + "WHERE consumer_group=? AND status='RUNNING' AND updated_at < TIMESTAMPADD(MINUTE, -30, UTC_TIMESTAMP(3))",
                consumerGroup);
        var rows = db.queryForList(
                "SELECT id, consumer_group, job_type, payload, retry_count, max_retries "
                        + "FROM async_job WHERE consumer_group=? AND status='PENDING' AND next_retry_at <= UTC_TIMESTAMP(3) "
                        + "ORDER BY next_retry_at ASC, id ASC LIMIT 1",
                consumerGroup);
        if (rows.isEmpty()) return false;
        var job = rows.get(0);
        long id = ((Number) job.get("id")).longValue();
        int claimed = db.update(
                "UPDATE async_job SET status='RUNNING', updated_at=UTC_TIMESTAMP(3) WHERE id=? AND status='PENDING'",
                id);
        if (claimed != 1) return false;

        try {
            handler.accept(job);
            db.update("UPDATE async_job SET status='SUCCEEDED', last_error=NULL, updated_at=UTC_TIMESTAMP(3) WHERE id=?", id);
        } catch (Exception ex) {
            int retries = ((Number) job.get("retry_count")).intValue() + 1;
            int maxRetries = ((Number) job.get("max_retries")).intValue();
            String msg = ex.getMessage() == null ? ex.getClass().getSimpleName() : ex.getMessage();
            if (msg.length() > 950) msg = msg.substring(0, 950);
            if (retries >= maxRetries) {
                db.update(
                        "UPDATE async_job SET status='DEAD_LETTER', retry_count=?, last_error=?, updated_at=UTC_TIMESTAMP(3) WHERE id=?",
                        retries, msg, id);
            } else {
                int backoffSeconds = Math.min(300, (int) Math.pow(2, retries));
                db.update(
                        "UPDATE async_job SET status='PENDING', retry_count=?, last_error=?, "
                                + "next_retry_at=TIMESTAMPADD(SECOND, ?, UTC_TIMESTAMP(3)), updated_at=UTC_TIMESTAMP(3) WHERE id=?",
                        retries, msg, backoffSeconds, id);
            }
        }
        return true;
    }

    /** 立即强制执行指定任务（测试与手动补偿使用，忽略 next_retry_at 延迟） */
    public String executeImmediate(long jobId, Consumer<Map<String, Object>> handler) {
        var rows = db.queryForList(
                "SELECT id, consumer_group, job_type, payload, retry_count, max_retries FROM async_job WHERE id=?",
                jobId);
        if (rows.isEmpty()) throw BizException.notFound("异步任务不存在");
        var job = rows.get(0);
        db.update("UPDATE async_job SET status='RUNNING', updated_at=UTC_TIMESTAMP(3) WHERE id=?", jobId);
        try {
            handler.accept(job);
            db.update("UPDATE async_job SET status='SUCCEEDED', last_error=NULL, updated_at=UTC_TIMESTAMP(3) WHERE id=?", jobId);
            return "SUCCEEDED";
        } catch (Exception ex) {
            int retries = ((Number) job.get("retry_count")).intValue() + 1;
            int maxRetries = ((Number) job.get("max_retries")).intValue();
            String msg = ex.getMessage() == null ? ex.getClass().getSimpleName() : ex.getMessage();
            if (msg.length() > 950) msg = msg.substring(0, 950);
            if (retries >= maxRetries) {
                db.update(
                        "UPDATE async_job SET status='DEAD_LETTER', retry_count=?, last_error=?, updated_at=UTC_TIMESTAMP(3) WHERE id=?",
                        retries, msg, jobId);
                return "DEAD_LETTER";
            }
            db.update(
                    "UPDATE async_job SET status='PENDING', retry_count=?, last_error=?, next_retry_at=UTC_TIMESTAMP(3), updated_at=UTC_TIMESTAMP(3) WHERE id=?",
                    retries, msg, jobId);
            return "PENDING";
        }
    }

    @Transactional
    public void retryDeadLetter(long jobId) {
        int updated = db.update(
                "UPDATE async_job SET status='PENDING', retry_count=0, last_error=NULL, "
                        + "next_retry_at=UTC_TIMESTAMP(3), updated_at=UTC_TIMESTAMP(3) "
                        + "WHERE id=? AND status IN ('DEAD_LETTER', 'PENDING')",
                jobId);
        if (updated != 1) throw BizException.notFound("任务不存在或当前状态不可重试");
    }

    @Transactional
    public int retryAllDeadLetter() {
        return db.update(
                "UPDATE async_job SET status='PENDING', retry_count=0, last_error=NULL, "
                        + "next_retry_at=UTC_TIMESTAMP(3), updated_at=UTC_TIMESTAMP(3) "
                        + "WHERE status='DEAD_LETTER'");
    }

    @Transactional
    public void discardDeadLetter(long jobId) {
        int deleted = db.update("DELETE FROM async_job WHERE id=? AND status IN ('DEAD_LETTER', 'FAILED')", jobId);
        if (deleted != 1) throw BizException.notFound("仅允许丢弃死信状态的任务");
    }

    public Map<String, Object> listJobs(String status, String consumerGroup) {
        return listJobs(status, consumerGroup, null, 1, 100);
    }

    public Map<String, Object> listJobs(String status, String consumerGroup, String keyword, int page, int pageSize) {
        int safePage = Math.max(1, page);
        int safeSize = Math.max(1, Math.min(100, pageSize));
        Map<String, Long> summary = new LinkedHashMap<>();
        summary.put("PENDING", 0L);
        summary.put("RUNNING", 0L);
        summary.put("SUCCEEDED", 0L);
        summary.put("DEAD_LETTER", 0L);
        for (var row : db.queryForList("SELECT status, COUNT(*) cnt FROM async_job GROUP BY status")) {
            summary.put(String.valueOf(row.get("status")), ((Number) row.get("cnt")).longValue());
        }
        StringBuilder where = new StringBuilder(" WHERE 1=1");
        List<Object> params = new ArrayList<>();
        if (status != null && !status.isBlank() && !"ALL".equalsIgnoreCase(status)) {
            where.append(" AND status=?");
            params.add(status.trim().toUpperCase(Locale.ROOT));
        }
        if (consumerGroup != null && !consumerGroup.isBlank()) {
            where.append(" AND consumer_group=?");
            params.add(consumerGroup.trim());
        }
        if (keyword != null && !keyword.isBlank()) {
            String like = "%" + keyword.trim().toLowerCase(Locale.ROOT) + "%";
            where.append(" AND (LOWER(consumer_group) LIKE ? OR LOWER(job_type) LIKE ? OR LOWER(COALESCE(last_error,'')) LIKE ? OR CAST(id AS CHAR)=?)");
            params.add(like);
            params.add(like);
            params.add(like);
            params.add(keyword.trim());
        }
        Long total = db.queryForObject("SELECT COUNT(*) FROM async_job" + where, Long.class, params.toArray());
        String sql = "SELECT CAST(id AS CHAR) id, consumer_group consumerGroup, job_type jobType, payload, status, "
                + "retry_count retryCount, max_retries maxRetries, next_retry_at nextRetryAt, last_error lastError, "
                + "created_at createdAt, updated_at updatedAt FROM async_job" + where
                + " ORDER BY created_at DESC, id DESC LIMIT ? OFFSET ?";
        List<Object> pageParams = new ArrayList<>(params);
        pageParams.add(safeSize);
        pageParams.add((long) (safePage - 1) * safeSize);

        Map<String, Object> out = new LinkedHashMap<>();
        out.put("summary", summary);
        out.put("total", total == null ? 0L : total);
        out.put("page", safePage);
        out.put("pageSize", safeSize);
        out.put("items", db.queryForList(sql, pageParams.toArray()));
        return out;
    }
}
