package com.wanyue.cloud.modules.ops;

import com.wanyue.cloud.common.result.R;
import jakarta.validation.Valid;
import jakarta.validation.constraints.Max;
import jakarta.validation.constraints.Min;
import org.springframework.security.access.prepost.PreAuthorize;
import org.springframework.web.bind.annotation.*;

import java.util.Map;

/**
 * 服务器资源监控与缓存治理后台接口（仅超级管理员可访问）。
 */
@RestController
@RequestMapping("/api/v1/admin/monitor")
@PreAuthorize("hasRole('SUPER_ADMIN')")
public class AdminMonitorController {
    private final ServerMonitorService monitor;
    private final CacheMaintenanceService caches;

    public AdminMonitorController(ServerMonitorService monitor, CacheMaintenanceService caches) {
        this.monitor = monitor;
        this.caches = caches;
    }

    @GetMapping("/overview")
    public R<Map<String, Object>> overview() {
        return R.ok(monitor.overview());
    }

    @GetMapping("/mysql")
    public R<Map<String, Object>> mysql(
            @RequestParam(defaultValue = "1") int page,
            @RequestParam(defaultValue = "10") int pageSize) {
        return R.ok(monitor.mysql(page, pageSize));
    }

    @GetMapping("/redis")
    public R<Map<String, Object>> redis(
            @RequestParam(required = false) String pattern,
            @RequestParam(defaultValue = "50") int limit) {
        return R.ok(monitor.redis(pattern, limit));
    }

    @DeleteMapping("/redis/key")
    public R<Map<String, Object>> deleteRedisKey(@RequestParam String key) {
        return R.ok(Map.of("deleted", monitor.deleteRedisKey(key)));
    }

    @GetMapping("/caches")
    public R<Map<String, Object>> caches() {
        return R.ok(caches.inspectCaches());
    }

    @PostMapping("/caches/cleanup")
    public R<Map<String, Object>> cleanupCache(@RequestParam(defaultValue = "all") String category) {
        return R.ok(caches.cleanupCategory(category));
    }

    public record CachePolicyInput(
            boolean enabled,
            @Min(128) @Max(51200) int thumbsMaxMb,
            @Min(128) @Max(102400) int previewsMaxMb,
            @Min(128) @Max(51200) int storageCacheMaxMb,
            @Min(1) @Max(365) int maxAgeDays,
            boolean autoGcOrphans) {}

    @PutMapping("/caches/policy")
    public R<Map<String, Object>> updateCachePolicy(@Valid @RequestBody CachePolicyInput input) {
        return R.ok(caches.updatePolicy(
                input.enabled(),
                input.thumbsMaxMb(),
                input.previewsMaxMb(),
                input.storageCacheMaxMb(),
                input.maxAgeDays(),
                input.autoGcOrphans()));
    }
}
