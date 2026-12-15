package com.wanyue.cloud.modules.ops;

import com.wanyue.cloud.common.security.UserIdPrincipal;
import jakarta.servlet.FilterChain;
import jakarta.servlet.ServletException;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpServletResponse;
import org.slf4j.MDC;
import org.springframework.core.Ordered;
import org.springframework.core.annotation.Order;
import org.springframework.security.core.Authentication;
import org.springframework.security.core.context.SecurityContextHolder;
import org.springframework.stereotype.Component;
import org.springframework.web.filter.OncePerRequestFilter;

import java.io.IOException;
import java.time.Instant;
import java.util.*;
import java.util.concurrent.ConcurrentLinkedDeque;
import java.util.concurrent.atomic.AtomicLong;

/**
 * 全链路请求观测与基础指标采集过滤器（T173）。
 * 采集 /api/** 请求耗时、错误率、P95 延迟与最近 500 条链路日志供管理后台实时观测与 Trace 追踪。
 */
@Component
@Order(Ordered.HIGHEST_PRECEDENCE + 20)
public class RequestObservabilityFilter extends OncePerRequestFilter {
    private static final int MAX_RECENT = 500;
    private static final int MAX_LATENCY_SAMPLES = 500;

    private final AtomicLong totalRequests = new AtomicLong();
    private final AtomicLong errorRequests = new AtomicLong();
    private final ConcurrentLinkedDeque<Map<String, Object>> recent = new ConcurrentLinkedDeque<>();
    private final ConcurrentLinkedDeque<Long> latencies = new ConcurrentLinkedDeque<>();

    @Override
    protected void doFilterInternal(HttpServletRequest req, HttpServletResponse res, FilterChain chain)
            throws ServletException, IOException {
        String uri = req.getRequestURI();
        if (uri == null || !uri.startsWith("/api/")) {
            chain.doFilter(req, res);
            return;
        }
        long startNs = System.nanoTime();
        String startedAt = Instant.now().toString();
        try {
            chain.doFilter(req, res);
        } finally {
            long durationMs = Math.max(0L, (System.nanoTime() - startNs) / 1_000_000L);
            int status = res.getStatus();
            totalRequests.incrementAndGet();
            if (status >= 400) {
                errorRequests.incrementAndGet();
            }
            latencies.addLast(durationMs);
            while (latencies.size() > MAX_LATENCY_SAMPLES) {
                latencies.pollFirst();
            }
            String traceId = res.getHeader("X-Trace-Id");
            if (traceId == null || traceId.isBlank()) {
                traceId = MDC.get("traceId");
            }
            if (traceId == null || traceId.isBlank()) {
                traceId = req.getHeader("X-Trace-Id");
            }
            Object attrUid = req.getAttribute("cloud.uid");
            String userId = attrUid != null ? String.valueOf(attrUid) : null;
            if (userId == null) {
                Authentication auth = SecurityContextHolder.getContext().getAuthentication();
                if (auth != null && auth.getPrincipal() instanceof UserIdPrincipal principal) {
                    userId = String.valueOf(principal.userId());
                }
            }
            Map<String, Object> entry = new LinkedHashMap<>();
            entry.put("traceId", traceId == null ? "" : traceId);
            entry.put("method", req.getMethod());
            entry.put("path", uri);
            entry.put("status", status);
            entry.put("errorType", classifyStatus(status));
            entry.put("durationMs", durationMs);
            entry.put("userId", userId);
            entry.put("startedAt", startedAt);
            entry.put("at", Instant.now().toString());
            recent.addFirst(entry);
            while (recent.size() > MAX_RECENT) {
                recent.pollLast();
            }
        }
    }

    public static String classifyStatus(int status) {
        if (status >= 500) return "SERVER_5XX";
        if (status == 401 || status == 403) return "AUTH";
        if (status == 404) return "NOT_FOUND";
        if (status >= 400) return "CLIENT_4XX";
        return "OK";
    }

    public Map<String, Object> snapshot() {
        return snapshot(null, null, null, 1, 100);
    }

    public Map<String, Object> snapshot(String errorType, String traceId, String keyword, int page, int pageSize) {
        long total = totalRequests.get();
        long errors = errorRequests.get();
        List<Long> sorted = new ArrayList<>(latencies);
        Collections.sort(sorted);
        long p95 = sorted.isEmpty() ? 0L : sorted.get(Math.min(sorted.size() - 1, (int) Math.floor(sorted.size() * 0.95)));
        long avg = sorted.isEmpty() ? 0L : Math.round(sorted.stream().mapToLong(Long::longValue).average().orElse(0));

        Map<String, Object> metrics = new LinkedHashMap<>();
        metrics.put("totalRequests", total);
        metrics.put("errorRequests", errors);
        metrics.put("errorRate", total == 0 ? 0.0 : Math.round((errors * 10000.0) / total) / 100.0);
        metrics.put("avgLatencyMs", avg);
        metrics.put("p95LatencyMs", p95);

        String typeFilter = errorType == null ? "" : errorType.trim().toUpperCase(Locale.ROOT);
        String traceFilter = traceId == null ? "" : traceId.trim().toLowerCase(Locale.ROOT);
        String kwFilter = keyword == null ? "" : keyword.trim().toLowerCase(Locale.ROOT);

        List<Map<String, Object>> filtered = new ArrayList<>();
        for (var item : recent) {
            if (!typeFilter.isEmpty() && !"ALL".equals(typeFilter)) {
                String et = String.valueOf(item.getOrDefault("errorType", "OK"));
                if ("ERRORS".equals(typeFilter)) {
                    if ("OK".equals(et)) continue;
                } else if (!typeFilter.equals(et)) {
                    continue;
                }
            }
            if (!traceFilter.isEmpty()) {
                String tid = String.valueOf(item.getOrDefault("traceId", "")).toLowerCase(Locale.ROOT);
                if (!tid.contains(traceFilter)) continue;
            }
            if (!kwFilter.isEmpty()) {
                String path = String.valueOf(item.getOrDefault("path", "")).toLowerCase(Locale.ROOT);
                String method = String.valueOf(item.getOrDefault("method", "")).toLowerCase(Locale.ROOT);
                String tid = String.valueOf(item.getOrDefault("traceId", "")).toLowerCase(Locale.ROOT);
                if (!path.contains(kwFilter) && !method.contains(kwFilter) && !tid.contains(kwFilter)) continue;
            }
            filtered.add(item);
        }

        int safePage = Math.max(1, page);
        int safeSize = Math.max(1, Math.min(100, pageSize));
        int from = Math.min(filtered.size(), (safePage - 1) * safeSize);
        int to = Math.min(filtered.size(), from + safeSize);

        Map<String, Object> out = new LinkedHashMap<>();
        out.put("metrics", metrics);
        out.put("total", filtered.size());
        out.put("page", safePage);
        out.put("pageSize", safeSize);
        out.put("recentRequests", filtered.subList(from, to));
        return out;
    }

    public List<Map<String, Object>> findByTraceId(String traceId) {
        if (traceId == null || traceId.isBlank()) return List.of();
        String target = traceId.trim();
        List<Map<String, Object>> matches = new ArrayList<>();
        for (var item : recent) {
            if (target.equals(String.valueOf(item.getOrDefault("traceId", "")))) {
                matches.add(item);
            }
        }
        Collections.reverse(matches);
        return matches;
    }
}
