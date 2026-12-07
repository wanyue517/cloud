package com.wanyue.cloud.common.security;

import com.wanyue.cloud.common.exception.BizException;
import org.springframework.data.redis.core.StringRedisTemplate;
import org.springframework.http.HttpStatus;
import org.springframework.stereotype.Component;

import java.time.Duration;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;

/**
 * 通用敏感接口防暴破限流器（优先 Redis 固定窗口计数，Redis 异常时自动降级本地内存窗口）。
 */
@Component
public class SensitiveRateLimiter {
    private record LocalWindow(int count, long resetAtMs) {}

    private final StringRedisTemplate redis;
    private final Map<String, LocalWindow> localWindows = new ConcurrentHashMap<>();

    public SensitiveRateLimiter(StringRedisTemplate redis) {
        this.redis = redis;
    }

    public void checkBlocked(String scope, String subjectKey, int maxAttempts, String errorMessage) {
        String key = "cloud:rl:" + scope + ":" + subjectKey;
        long current = currentCount(key);
        if (current >= maxAttempts) {
            throw new BizException(HttpStatus.TOO_MANY_REQUESTS, 429, errorMessage);
        }
    }

    public void checkAndRecord(String scope, String subjectKey, int maxAttempts, int windowSeconds, String errorMessage) {
        String key = "cloud:rl:" + scope + ":" + subjectKey;
        long count = increment(key, windowSeconds);
        if (count >= maxAttempts) {
            throw new BizException(HttpStatus.TOO_MANY_REQUESTS, 429, errorMessage);
        }
    }

    private long currentCount(String key) {
        try {
            String raw = redis.opsForValue().get(key);
            if (raw != null && !raw.isBlank()) {
                return Long.parseLong(raw);
            }
        } catch (Exception ignored) {
        }
        LocalWindow existing = localWindows.get(key);
        if (existing == null || existing.resetAtMs() <= System.currentTimeMillis()) {
            return 0L;
        }
        return existing.count();
    }

    public void reset(String scope, String subjectKey) {
        String key = "cloud:rl:" + scope + ":" + subjectKey;
        localWindows.remove(key);
        try {
            redis.delete(key);
        } catch (Exception ignored) {
        }
    }

    private long increment(String key, int windowSeconds) {
        try {
            Long count = redis.opsForValue().increment(key);
            if (count != null && count == 1L) {
                redis.expire(key, Duration.ofSeconds(windowSeconds));
            }
            if (count != null) return count;
        } catch (Exception ignored) {
        }
        long now = System.currentTimeMillis();
        long resetAt = now + windowSeconds * 1000L;
        if (localWindows.size() > 10000) {
            localWindows.entrySet().removeIf(e -> e.getValue().resetAtMs() <= now);
        }
        LocalWindow updated = localWindows.compute(key, (k, existing) -> {
            if (existing == null || existing.resetAtMs() <= now) {
                return new LocalWindow(1, resetAt);
            }
            return new LocalWindow(existing.count() + 1, existing.resetAtMs());
        });
        return updated.count();
    }
}
