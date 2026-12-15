package com.wanyue.cloud.modules.ops;

import com.baomidou.mybatisplus.core.toolkit.IdWorker;
import com.wanyue.cloud.common.util.TimeUtils;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.slf4j.MDC;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;

import java.util.*;

/**
 * 持久化管理后台操作审计服务：记录管理员关键变更，支持按动作、关键词与分页检索。
 */
@Service
public class AdminAuditService {
    private static final Logger log = LoggerFactory.getLogger(AdminAuditService.class);
    private final JdbcTemplate db;

    public AdminAuditService(JdbcTemplate db) {
        this.db = db;
    }

    public void record(long actorUserId, String action, String targetType, String targetId, String summary) {
        try {
            String actorName = "";
            var rows = db.queryForList("SELECT display_name FROM sys_user WHERE id=? LIMIT 1", actorUserId);
            if (!rows.isEmpty() && rows.get(0).get("display_name") != null) {
                actorName = String.valueOf(rows.get(0).get("display_name"));
            }
            String traceId = MDC.get("traceId");
            String safeSummary = summary == null ? "" : (summary.length() > 500 ? summary.substring(0, 500) : summary);
            db.update(
                    "INSERT INTO sys_admin_audit_log(id, actor_user_id, actor_name, action, target_type, target_id, summary, trace_id, created_at) "
                            + "VALUES (?, ?, ?, ?, ?, ?, ?, ?, UTC_TIMESTAMP(3))",
                    IdWorker.getId(), actorUserId, actorName,
                    action == null ? "" : action,
                    targetType == null ? "" : targetType,
                    targetId == null ? "" : targetId,
                    safeSummary,
                    traceId);
        } catch (Exception e) {
            log.warn("Failed to record admin audit log: action={}, target={}:{}", action, targetType, targetId, e);
        }
    }

    public Map<String, Object> query(String action, String keyword, int page, int pageSize) {
        int safePage = Math.max(1, page);
        int safeSize = Math.max(1, Math.min(100, pageSize));
        StringBuilder where = new StringBuilder("WHERE 1=1");
        List<Object> params = new ArrayList<>();
        if (action != null && !action.isBlank() && !"ALL".equalsIgnoreCase(action.trim())) {
            where.append(" AND action=?");
            params.add(action.trim());
        }
        if (keyword != null && !keyword.isBlank()) {
            String like = "%" + keyword.trim() + "%";
            where.append(" AND (actor_name LIKE ? OR action LIKE ? OR target_type LIKE ? OR target_id LIKE ? OR summary LIKE ? OR trace_id LIKE ?)");
            for (int i = 0; i < 6; i++) params.add(like);
        }

        Long totalObj = db.queryForObject("SELECT COUNT(*) FROM sys_admin_audit_log " + where, Long.class, params.toArray());
        long total = totalObj == null ? 0L : totalObj;

        List<Object> queryParams = new ArrayList<>(params);
        queryParams.add(safeSize);
        queryParams.add((safePage - 1) * safeSize);
        var rows = db.queryForList(
                "SELECT CAST(id AS CHAR) id, CAST(actor_user_id AS CHAR) actorUserId, actor_name actorName, "
                        + "action, target_type targetType, target_id targetId, summary, trace_id traceId, created_at createdAt "
                        + "FROM sys_admin_audit_log " + where + " ORDER BY created_at DESC, id DESC LIMIT ? OFFSET ?",
                queryParams.toArray());

        List<Map<String, Object>> items = new ArrayList<>(rows.size());
        for (var r : rows) {
            Map<String, Object> item = new LinkedHashMap<>(r);
            item.put("createdAt", TimeUtils.toIsoUtc(r.get("createdAt")));
            items.add(item);
        }

        Map<String, Object> out = new LinkedHashMap<>();
        out.put("total", total);
        out.put("page", safePage);
        out.put("pageSize", safeSize);
        out.put("items", items);
        return out;
    }
}
