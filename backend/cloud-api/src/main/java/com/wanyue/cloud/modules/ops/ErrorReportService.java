package com.wanyue.cloud.modules.ops;

import com.baomidou.mybatisplus.core.toolkit.IdWorker;
import com.wanyue.cloud.common.exception.BizException;
import com.wanyue.cloud.common.security.UserIdPrincipal;
import jakarta.servlet.http.HttpServletRequest;
import org.slf4j.MDC;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.scheduling.annotation.Scheduled;
import org.springframework.security.core.Authentication;
import org.springframework.security.core.context.SecurityContextHolder;
import org.springframework.stereotype.Service;

import java.io.PrintWriter;
import java.io.StringWriter;
import java.sql.Timestamp;
import java.time.LocalDateTime;
import java.time.ZoneOffset;
import java.util.*;
import java.util.concurrent.*;

/**
 * 后台全局错误上报与持久记录服务：
 * 任何接口抛错均通过独立事务记录至 sys_error_report，供管理端实时查看与闭环处理。
 */
@Service
public class ErrorReportService {
    private static final int MAX_STACK_CHARS = 65536;
    private final JdbcTemplate db;
    private final ExecutorService asyncWriter = new ThreadPoolExecutor(
            1, 2, 60L, TimeUnit.SECONDS,
            new ArrayBlockingQueue<>(512),
            r -> {
                Thread t = new Thread(r, "error-report-writer");
                t.setDaemon(true);
                return t;
            },
            new ThreadPoolExecutor.DiscardPolicy());

    public ErrorReportService(JdbcTemplate db) {
        this.db = db;
    }

    public void record(HttpServletRequest req, int httpStatus, int errorCode, String message, Throwable ex) {
        try {
            final String traceId = MDC.get("traceId") != null ? MDC.get("traceId") : "";
            final String method = req != null && req.getMethod() != null ? req.getMethod() : "";
            final String path = req != null && req.getRequestURI() != null ? req.getRequestURI() : "";
            final Long userId = resolveCurrentUserId();
            final String level = httpStatus >= 500 ? "ERROR" : "WARN";
            final String exClass = ex != null ? ex.getClass().getName() : "";
            String rawMsg = message == null ? (ex != null && ex.getMessage() != null ? ex.getMessage() : "未知异常") : message;
            final String safeMsg = rawMsg.length() > 980 ? rawMsg.substring(0, 980) : rawMsg;
            final String stack = formatStack(ex);
            asyncWriter.execute(() -> {
                try {
                    db.update(
                            "INSERT INTO sys_error_report(id, trace_id, level, http_status, error_code, method, path, user_id, exception_class, message, stack_trace, resolved, created_at) "
                                    + "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0, UTC_TIMESTAMP(3))",
                            IdWorker.getId(), traceId, level, httpStatus, errorCode, method, path, userId, exClass, safeMsg, stack);
                } catch (Exception ignored) {
                    // 错误上报自身绝不能影响主链路
                }
            });
        } catch (Exception ignored) {
            // 错误上报自身绝不能影响主链路响应
        }
    }

    @Scheduled(fixedDelay = 86_400_000L, initialDelay = 600_000L)
    public void pruneExpiredReports() {
        try {
            db.update("DELETE FROM sys_error_report WHERE created_at < DATE_SUB(UTC_TIMESTAMP(3), INTERVAL 30 DAY)");
        } catch (Exception ignored) {
        }
    }

    public Map<String, Object> list(Boolean resolved, String level, int limit) {
        return list(resolved, level, null, null, null, 1, limit);
    }

    public Map<String, Object> list(Boolean resolved, String level, String errorType, String traceId, String keyword, int page, int pageSize) {
        int safePage = Math.max(1, page);
        int safeSize = Math.max(1, Math.min(200, pageSize));
        Long totalAll = db.queryForObject("SELECT COUNT(*) FROM sys_error_report", Long.class);
        Long unresolved = db.queryForObject("SELECT COUNT(*) FROM sys_error_report WHERE resolved=0", Long.class);
        Long serverErrors = db.queryForObject("SELECT COUNT(*) FROM sys_error_report WHERE resolved=0 AND http_status>=500", Long.class);

        StringBuilder where = new StringBuilder(" WHERE 1=1");
        List<Object> args = new ArrayList<>();
        if (resolved != null) {
            where.append(" AND resolved=?");
            args.add(resolved ? 1 : 0);
        }
        if (level != null && !level.isBlank() && !"ALL".equalsIgnoreCase(level)) {
            where.append(" AND level=?");
            args.add(level.trim().toUpperCase(Locale.ROOT));
        }
        if (errorType != null && !errorType.isBlank() && !"ALL".equalsIgnoreCase(errorType)) {
            switch (errorType.trim().toUpperCase(Locale.ROOT)) {
                case "SERVER_5XX" -> where.append(" AND http_status >= 500");
                case "AUTH" -> where.append(" AND http_status IN (401, 403)");
                case "NOT_FOUND" -> where.append(" AND http_status = 404");
                case "CLIENT_4XX" -> where.append(" AND http_status >= 400 AND http_status < 500 AND http_status NOT IN (401, 403, 404)");
                case "BIZ" -> where.append(" AND exception_class LIKE '%BizException'");
                case "SYSTEM" -> where.append(" AND (exception_class IS NULL OR exception_class NOT LIKE '%BizException')");
                default -> {
                    where.append(" AND LOWER(exception_class) LIKE ?");
                    args.add("%" + errorType.trim().toLowerCase(Locale.ROOT) + "%");
                }
            }
        }
        if (traceId != null && !traceId.isBlank()) {
            where.append(" AND trace_id LIKE ?");
            args.add("%" + traceId.trim() + "%");
        }
        if (keyword != null && !keyword.isBlank()) {
            String like = "%" + keyword.trim().toLowerCase(Locale.ROOT) + "%";
            where.append(" AND (LOWER(path) LIKE ? OR LOWER(message) LIKE ? OR LOWER(exception_class) LIKE ? OR LOWER(trace_id) LIKE ?)");
            args.add(like);
            args.add(like);
            args.add(like);
            args.add(like);
        }

        Long filteredTotal = db.queryForObject("SELECT COUNT(*) FROM sys_error_report" + where, Long.class, args.toArray());

        String sql = "SELECT CAST(id AS CHAR) id, trace_id traceId, level, http_status httpStatus, error_code errorCode, "
                + "method, path, CAST(user_id AS CHAR) userId, exception_class exceptionClass, message, "
                + "stack_trace stackTrace, resolved, resolved_at resolvedAt, created_at createdAt "
                + "FROM sys_error_report" + where + " ORDER BY created_at DESC, id DESC LIMIT ? OFFSET ?";
        List<Object> pageArgs = new ArrayList<>(args);
        pageArgs.add(safeSize);
        pageArgs.add((long) (safePage - 1) * safeSize);

        var items = db.queryForList(sql, pageArgs.toArray());
        for (var row : items) {
            enrichRow(row);
        }

        Map<String, Object> summary = new LinkedHashMap<>();
        summary.put("total", totalAll == null ? 0L : totalAll);
        summary.put("unresolved", unresolved == null ? 0L : unresolved);
        summary.put("serverErrors", serverErrors == null ? 0L : serverErrors);

        Map<String, Object> out = new LinkedHashMap<>();
        out.put("summary", summary);
        out.put("total", filteredTotal == null ? 0L : filteredTotal);
        out.put("page", safePage);
        out.put("pageSize", safeSize);
        out.put("items", items);
        return out;
    }

    public List<Map<String, Object>> findByTraceId(String traceId) {
        if (traceId == null || traceId.isBlank()) return List.of();
        var items = db.queryForList(
                "SELECT CAST(id AS CHAR) id, trace_id traceId, level, http_status httpStatus, error_code errorCode, "
                        + "method, path, CAST(user_id AS CHAR) userId, exception_class exceptionClass, message, "
                        + "stack_trace stackTrace, resolved, resolved_at resolvedAt, created_at createdAt "
                        + "FROM sys_error_report WHERE trace_id=? ORDER BY created_at ASC, id ASC LIMIT 50",
                traceId.trim());
        for (var row : items) {
            enrichRow(row);
        }
        return items;
    }

    private static void enrichRow(Map<String, Object> row) {
        Object res = row.get("resolved");
        boolean isResolved = (res instanceof Boolean b) ? b : (res instanceof Number n && n.intValue() != 0);
        row.put("resolved", isResolved);
        row.put("createdAt", toUtcIso(row.get("createdAt")));
        row.put("resolvedAt", toUtcIso(row.get("resolvedAt")));
        int httpStatus = row.get("httpStatus") instanceof Number n ? n.intValue() : 500;
        String exClass = row.get("exceptionClass") == null ? "" : String.valueOf(row.get("exceptionClass"));
        row.put("errorType", classifyError(httpStatus, exClass));
    }

    public static String classifyError(int httpStatus, String exceptionClass) {
        if (httpStatus >= 500) return "SERVER_5XX";
        if (httpStatus == 401 || httpStatus == 403) return "AUTH";
        if (httpStatus == 404) return "NOT_FOUND";
        if (exceptionClass != null && exceptionClass.endsWith("BizException")) return "BIZ";
        return "CLIENT_4XX";
    }

    public void resolve(long id) {
        int updated = db.update("UPDATE sys_error_report SET resolved=1, resolved_at=UTC_TIMESTAMP(3) WHERE id=?", id);
        if (updated != 1) throw BizException.notFound("错误记录不存在");
    }

    public int clearResolved() {
        return db.update("DELETE FROM sys_error_report WHERE resolved=1");
    }

    private static Long resolveCurrentUserId() {
        Authentication auth = SecurityContextHolder.getContext().getAuthentication();
        if (auth != null && auth.getPrincipal() instanceof UserIdPrincipal principal) {
            return principal.userId();
        }
        return null;
    }

    private static String toUtcIso(Object value) {
        if (value == null) return null;
        if (value instanceof LocalDateTime ldt) {
            return ldt.toInstant(ZoneOffset.UTC).toString();
        }
        if (value instanceof Timestamp ts) {
            return ts.toLocalDateTime().toInstant(ZoneOffset.UTC).toString();
        }
        return value.toString();
    }

    private static String formatStack(Throwable ex) {
        if (ex == null) return null;
        StringWriter sw = new StringWriter();
        ex.printStackTrace(new PrintWriter(sw));
        String full = sw.toString();
        return full.length() > MAX_STACK_CHARS ? full.substring(0, MAX_STACK_CHARS) : full;
    }
}
