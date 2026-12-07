package com.wanyue.cloud.common.util;

import java.sql.Timestamp;
import java.time.Instant;
import java.time.LocalDateTime;
import java.time.OffsetDateTime;
import java.time.ZoneOffset;

/**
 * 统一 UTC ISO-8601 时间转换工具，消除各模块重复格式化导致的时区偏差。
 */
public final class TimeUtils {
    private TimeUtils() {}

    public static Instant toInstantUtc(Object raw) {
        if (raw == null) return null;
        if (raw instanceof Instant i) return i;
        if (raw instanceof LocalDateTime ldt) return ldt.toInstant(ZoneOffset.UTC);
        if (raw instanceof Timestamp ts) return ts.toLocalDateTime().toInstant(ZoneOffset.UTC);
        if (raw instanceof OffsetDateTime odt) return odt.toInstant();
        try {
            return Instant.parse(String.valueOf(raw));
        } catch (Exception ignored) {
            return null;
        }
    }

    public static String toIsoUtc(Object raw) {
        Instant inst = toInstantUtc(raw);
        if (inst != null) return inst.toString();
        return raw == null ? null : String.valueOf(raw);
    }
}
