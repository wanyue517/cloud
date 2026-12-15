package com.wanyue.cloud.modules.ops;

import com.sun.management.OperatingSystemMXBean;
import com.zaxxer.hikari.HikariDataSource;
import com.zaxxer.hikari.HikariPoolMXBean;
import org.springframework.beans.factory.ObjectProvider;
import org.springframework.data.redis.connection.RedisConnection;
import org.springframework.data.redis.core.Cursor;
import org.springframework.data.redis.core.ScanOptions;
import org.springframework.data.redis.core.StringRedisTemplate;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;

import javax.sql.DataSource;
import java.lang.management.*;
import java.net.InetAddress;
import java.nio.charset.StandardCharsets;
import java.nio.file.*;
import java.time.Instant;
import java.util.*;

/**
 * 服务器资源监控服务：零外部依赖采集宿主机 CPU/内存/磁盘、JVM、MySQL + HikariCP 与 Redis 运行状态。
 */
@Service
public class ServerMonitorService {
    private static final Set<String> IGNORED_FS_TYPES = Set.of(
            "tmpfs", "devtmpfs", "proc", "sysfs", "cgroup", "cgroup2", "devpts",
            "mqueue", "hugetlbfs", "debugfs", "tracefs", "securityfs", "pstore",
            "autofs", "nsfs", "squashfs", "fusectl", "configfs", "ramfs", "bpf"
    );

    private final JdbcTemplate db;
    private final DataSource dataSource;
    private final ObjectProvider<StringRedisTemplate> redisProvider;

    public ServerMonitorService(
            JdbcTemplate db,
            DataSource dataSource,
            ObjectProvider<StringRedisTemplate> redisProvider) {
        this.db = db;
        this.dataSource = dataSource;
        this.redisProvider = redisProvider;
    }

    public Map<String, Object> overview() {
        RuntimeMXBean runtime = ManagementFactory.getRuntimeMXBean();
        MemoryMXBean memory = ManagementFactory.getMemoryMXBean();
        ThreadMXBean threads = ManagementFactory.getThreadMXBean();
        java.lang.management.OperatingSystemMXBean osBean = ManagementFactory.getOperatingSystemMXBean();

        int cores = osBean.getAvailableProcessors();
        double systemCpuPct = -1;
        double processCpuPct = -1;
        long totalRam = 0L;
        long freeRam = 0L;
        long swapTotal = 0L;
        long swapFree = 0L;
        if (osBean instanceof OperatingSystemMXBean sunOs) {
            double sysLoad = sunOs.getCpuLoad();
            double procLoad = sunOs.getProcessCpuLoad();
            if (sysLoad >= 0) systemCpuPct = round2(sysLoad * 100.0);
            if (procLoad >= 0) processCpuPct = round2(procLoad * 100.0);
            totalRam = Math.max(0L, sunOs.getTotalMemorySize());
            freeRam = Math.max(0L, sunOs.getFreeMemorySize());
            swapTotal = Math.max(0L, sunOs.getTotalSwapSpaceSize());
            swapFree = Math.max(0L, sunOs.getFreeSwapSpaceSize());
        }
        long usedRam = Math.max(0L, totalRam - freeRam);
        double ramUsagePct = totalRam > 0 ? round2(usedRam * 100.0 / totalRam) : 0.0;

        double[] loadAvg = readLinuxLoadAverage(osBean.getSystemLoadAverage());

        Map<String, Object> cpuMap = new LinkedHashMap<>();
        cpuMap.put("cores", cores);
        cpuMap.put("systemPercent", systemCpuPct < 0 ? 0.0 : systemCpuPct);
        cpuMap.put("processPercent", processCpuPct < 0 ? 0.0 : processCpuPct);
        cpuMap.put("load1", loadAvg[0]);
        cpuMap.put("load5", loadAvg[1]);
        cpuMap.put("load15", loadAvg[2]);

        Map<String, Object> memMap = new LinkedHashMap<>();
        memMap.put("totalBytes", totalRam);
        memMap.put("usedBytes", usedRam);
        memMap.put("freeBytes", freeRam);
        memMap.put("usagePercent", ramUsagePct);
        memMap.put("swapTotalBytes", swapTotal);
        memMap.put("swapUsedBytes", Math.max(0L, swapTotal - swapFree));

        MemoryUsage heap = memory.getHeapMemoryUsage();
        MemoryUsage nonHeap = memory.getNonHeapMemoryUsage();
        long heapMax = heap.getMax() > 0 ? heap.getMax() : heap.getCommitted();
        double heapPct = heapMax > 0 ? round2(heap.getUsed() * 100.0 / heapMax) : 0.0;
        long gcCount = 0L;
        long gcTimeMs = 0L;
        for (GarbageCollectorMXBean gc : ManagementFactory.getGarbageCollectorMXBeans()) {
            if (gc.getCollectionCount() > 0) gcCount += gc.getCollectionCount();
            if (gc.getCollectionTime() > 0) gcTimeMs += gc.getCollectionTime();
        }

        Map<String, Object> jvmMap = new LinkedHashMap<>();
        jvmMap.put("heapUsedBytes", heap.getUsed());
        jvmMap.put("heapCommittedBytes", heap.getCommitted());
        jvmMap.put("heapMaxBytes", heapMax);
        jvmMap.put("heapUsagePercent", heapPct);
        jvmMap.put("nonHeapUsedBytes", nonHeap.getUsed());
        jvmMap.put("threadCount", threads.getThreadCount());
        jvmMap.put("daemonThreadCount", threads.getDaemonThreadCount());
        jvmMap.put("peakThreadCount", threads.getPeakThreadCount());
        jvmMap.put("gcCount", gcCount);
        jvmMap.put("gcTimeMs", gcTimeMs);
        jvmMap.put("javaVersion", System.getProperty("java.version", ""));
        jvmMap.put("vmName", runtime.getVmName());
        jvmMap.put("pid", ProcessHandle.current().pid());
        jvmMap.put("startTime", Instant.ofEpochMilli(runtime.getStartTime()).toString());
        jvmMap.put("uptimeMs", runtime.getUptime());

        Map<String, Object> hostMap = new LinkedHashMap<>();
        hostMap.put("hostname", resolveHostname());
        hostMap.put("osName", osBean.getName());
        hostMap.put("osVersion", osBean.getVersion());
        hostMap.put("osArch", osBean.getArch());

        Map<String, Object> out = new LinkedHashMap<>();
        out.put("sampledAt", Instant.now().toString());
        out.put("host", hostMap);
        out.put("cpu", cpuMap);
        out.put("memory", memMap);
        out.put("jvm", jvmMap);
        out.put("disks", collectDisks());
        return out;
    }

    public Map<String, Object> mysql(int page, int pageSize) {
        int safePage = Math.max(1, page);
        int safeSize = Math.max(1, Math.min(50, pageSize));
        Map<String, Object> out = new LinkedHashMap<>();
        out.put("available", true);
        try {
            Map<String, String> status = new HashMap<>();
            for (var row : db.queryForList(
                    "SHOW GLOBAL STATUS WHERE Variable_name IN ("
                            + "'Uptime','Threads_connected','Threads_running','Questions','Slow_queries',"
                            + "'Bytes_received','Bytes_sent','Innodb_buffer_pool_pages_total',"
                            + "'Innodb_buffer_pool_pages_free','Innodb_buffer_pool_read_requests','Innodb_buffer_pool_reads')")) {
                Object k = row.get("Variable_name");
                Object v = row.get("Value");
                if (k != null && v != null) status.put(String.valueOf(k), String.valueOf(v));
            }
            Map<String, String> vars = new HashMap<>();
            for (var row : db.queryForList(
                    "SHOW VARIABLES WHERE Variable_name IN ('version','max_connections','innodb_buffer_pool_size')")) {
                Object k = row.get("Variable_name");
                Object v = row.get("Value");
                if (k != null && v != null) vars.put(String.valueOf(k), String.valueOf(v));
            }

            long threadsConnected = parseLong(status.get("Threads_connected"));
            long threadsRunning = parseLong(status.get("Threads_running"));
            long maxConnections = Math.max(1L, parseLong(vars.get("max_connections")));
            long readReq = parseLong(status.get("Innodb_buffer_pool_read_requests"));
            long diskReads = parseLong(status.get("Innodb_buffer_pool_reads"));
            double hitRate = readReq > 0 ? round2((1.0 - ((double) diskReads / readReq)) * 100.0) : 100.0;
            long pagesTotal = parseLong(status.get("Innodb_buffer_pool_pages_total"));
            long pagesFree = parseLong(status.get("Innodb_buffer_pool_pages_free"));
            double bpUsage = pagesTotal > 0 ? round2(((pagesTotal - pagesFree) * 100.0) / pagesTotal) : 0.0;

            Map<String, Object> dbSummary = new LinkedHashMap<>();
            dbSummary.put("version", vars.getOrDefault("version", "—"));
            dbSummary.put("uptimeSeconds", parseLong(status.get("Uptime")));
            dbSummary.put("threadsConnected", threadsConnected);
            dbSummary.put("threadsRunning", threadsRunning);
            dbSummary.put("maxConnections", maxConnections);
            dbSummary.put("connectionUsagePercent", round2(threadsConnected * 100.0 / maxConnections));
            dbSummary.put("questions", parseLong(status.get("Questions")));
            dbSummary.put("slowQueries", parseLong(status.get("Slow_queries")));
            dbSummary.put("bytesReceived", parseLong(status.get("Bytes_received")));
            dbSummary.put("bytesSent", parseLong(status.get("Bytes_sent")));
            dbSummary.put("bufferPoolBytes", parseLong(vars.get("innodb_buffer_pool_size")));
            dbSummary.put("bufferPoolUsagePercent", bpUsage);
            dbSummary.put("bufferPoolHitRatePercent", Math.max(0.0, Math.min(100.0, hitRate)));
            out.put("status", dbSummary);

            out.put("hikari", collectHikariPool());

            Long totalTables = db.queryForObject(
                    "SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = DATABASE()", Long.class);
            var tables = db.queryForList(
                    "SELECT TABLE_NAME tableName, COALESCE(ENGINE, '—') engine, COALESCE(TABLE_ROWS, 0) tableRows, "
                            + "COALESCE(DATA_LENGTH, 0) dataBytes, COALESCE(INDEX_LENGTH, 0) indexBytes, "
                            + "(COALESCE(DATA_LENGTH, 0) + COALESCE(INDEX_LENGTH, 0)) totalBytes "
                            + "FROM information_schema.TABLES WHERE TABLE_SCHEMA = DATABASE() "
                            + "ORDER BY (COALESCE(DATA_LENGTH, 0) + COALESCE(INDEX_LENGTH, 0)) DESC, TABLE_NAME ASC "
                            + "LIMIT ? OFFSET ?",
                    safeSize, (long) (safePage - 1) * safeSize);
            out.put("tablesTotal", totalTables == null ? 0L : totalTables);
            out.put("page", safePage);
            out.put("pageSize", safeSize);
            out.put("tables", tables);
        } catch (Exception e) {
            out.put("available", false);
            out.put("error", e.getMessage() == null ? e.getClass().getSimpleName() : e.getMessage());
            out.put("tablesTotal", 0L);
            out.put("tables", List.of());
        }
        return out;
    }

    public Map<String, Object> redis(String pattern, int limit) {
        int safeLimit = Math.max(1, Math.min(200, limit));
        String safePattern = (pattern == null || pattern.isBlank()) ? "*" : pattern.trim();
        Map<String, Object> out = new LinkedHashMap<>();
        StringRedisTemplate redis = redisProvider.getIfAvailable();
        if (redis == null || redis.getConnectionFactory() == null) {
            out.put("available", false);
            out.put("error", "Redis 客户端未配置");
            out.put("commandStats", List.of());
            out.put("keys", List.of());
            return out;
        }
        try {
            Properties info = redis.execute((RedisConnection conn) -> conn.serverCommands().info());
            Properties cmdInfo = redis.execute((RedisConnection conn) -> conn.serverCommands().info("commandstats"));
            Long dbSize = redis.execute((RedisConnection conn) -> conn.serverCommands().dbSize());

            long hits = parseLong(info != null ? info.getProperty("keyspace_hits") : null);
            long misses = parseLong(info != null ? info.getProperty("keyspace_misses") : null);
            double hitRate = (hits + misses) > 0 ? round2(hits * 100.0 / (hits + misses)) : 100.0;

            Map<String, Object> summary = new LinkedHashMap<>();
            summary.put("version", info != null ? info.getProperty("redis_version", "—") : "—");
            summary.put("mode", info != null ? info.getProperty("redis_mode", "standalone") : "standalone");
            summary.put("os", info != null ? info.getProperty("os", "—") : "—");
            summary.put("uptimeSeconds", parseLong(info != null ? info.getProperty("uptime_in_seconds") : null));
            summary.put("connectedClients", parseLong(info != null ? info.getProperty("connected_clients") : null));
            summary.put("usedMemoryBytes", parseLong(info != null ? info.getProperty("used_memory") : null));
            summary.put("usedMemoryHuman", info != null ? info.getProperty("used_memory_human", "0B") : "0B");
            summary.put("usedMemoryPeakHuman", info != null ? info.getProperty("used_memory_peak_human", "0B") : "0B");
            summary.put("memFragmentationRatio", info != null ? info.getProperty("mem_fragmentation_ratio", "1.0") : "1.0");
            summary.put("totalKeys", dbSize == null ? 0L : dbSize);
            summary.put("keyspaceHits", hits);
            summary.put("keyspaceMisses", misses);
            summary.put("hitRatePercent", hitRate);
            summary.put("totalNetInputBytes", parseLong(info != null ? info.getProperty("total_net_input_bytes") : null));
            summary.put("totalNetOutputBytes", parseLong(info != null ? info.getProperty("total_net_output_bytes") : null));

            List<Map<String, Object>> commandStats = new ArrayList<>();
            if (cmdInfo != null) {
                for (String name : cmdInfo.stringPropertyNames()) {
                    if (!name.startsWith("cmdstat_")) continue;
                    String cmd = name.substring("cmdstat_".length());
                    String val = cmdInfo.getProperty(name, "");
                    long calls = extractKvLong(val, "calls");
                    long usec = extractKvLong(val, "usec");
                    String usecPerCall = extractKvString(val, "usec_per_call");
                    Map<String, Object> stat = new LinkedHashMap<>();
                    stat.put("command", cmd);
                    stat.put("calls", calls);
                    stat.put("usec", usec);
                    stat.put("usecPerCall", usecPerCall);
                    commandStats.add(stat);
                }
                commandStats.sort((a, b) -> Long.compare(((Number) b.get("calls")).longValue(), ((Number) a.get("calls")).longValue()));
                if (commandStats.size() > 12) commandStats = commandStats.subList(0, 12);
            }

            List<Map<String, Object>> keys = scanRedisKeys(redis, safePattern, safeLimit);

            out.put("available", true);
            out.put("summary", summary);
            out.put("commandStats", commandStats);
            out.put("keys", keys);
        } catch (Exception e) {
            out.put("available", false);
            out.put("error", e.getMessage() == null ? e.getClass().getSimpleName() : e.getMessage());
            out.put("commandStats", List.of());
            out.put("keys", List.of());
        }
        return out;
    }

    public boolean deleteRedisKey(String key) {
        if (key == null || key.isBlank()) return false;
        StringRedisTemplate redis = redisProvider.getIfAvailable();
        if (redis == null) return false;
        return Boolean.TRUE.equals(redis.delete(key));
    }

    private List<Map<String, Object>> scanRedisKeys(StringRedisTemplate redis, String pattern, int limit) {
        List<Map<String, Object>> result = new ArrayList<>();
        redis.execute((RedisConnection conn) -> {
            ScanOptions opts = ScanOptions.scanOptions().match(pattern).count(Math.max(50, limit)).build();
            try (Cursor<byte[]> cursor = conn.keyCommands().scan(opts)) {
                while (cursor.hasNext() && result.size() < limit) {
                    byte[] rawKey = cursor.next();
                    String key = new String(rawKey, StandardCharsets.UTF_8);
                    String type = "string";
                    try {
                        var dt = conn.keyCommands().type(rawKey);
                        if (dt != null) type = dt.code();
                    } catch (Exception ignored) { }
                    Long ttl = -1L;
                    try {
                        ttl = conn.keyCommands().ttl(rawKey);
                    } catch (Exception ignored) { }
                    Map<String, Object> item = new LinkedHashMap<>();
                    item.put("key", key);
                    item.put("type", type);
                    item.put("ttlSeconds", ttl == null ? -1L : ttl);
                    result.add(item);
                }
            } catch (Exception ignored) { }
            return null;
        });
        return result;
    }

    private Map<String, Object> collectHikariPool() {
        Map<String, Object> map = new LinkedHashMap<>();
        try {
            HikariDataSource hikari = null;
            if (dataSource instanceof HikariDataSource h) {
                hikari = h;
            } else if (dataSource.isWrapperFor(HikariDataSource.class)) {
                hikari = dataSource.unwrap(HikariDataSource.class);
            }
            if (hikari != null) {
                HikariPoolMXBean mx = hikari.getHikariPoolMXBean();
                map.put("poolName", hikari.getPoolName());
                map.put("maxPoolSize", hikari.getMaximumPoolSize());
                map.put("activeConnections", mx != null ? mx.getActiveConnections() : 0);
                map.put("idleConnections", mx != null ? mx.getIdleConnections() : 0);
                map.put("totalConnections", mx != null ? mx.getTotalConnections() : 0);
                map.put("threadsAwaitingConnection", mx != null ? mx.getThreadsAwaitingConnection() : 0);
                return map;
            }
        } catch (Exception ignored) { }
        map.put("poolName", "—");
        map.put("maxPoolSize", 0);
        map.put("activeConnections", 0);
        map.put("idleConnections", 0);
        map.put("totalConnections", 0);
        map.put("threadsAwaitingConnection", 0);
        return map;
    }

    private List<Map<String, Object>> collectDisks() {
        List<Map<String, Object>> disks = new ArrayList<>();
        Set<String> seen = new HashSet<>();
        for (FileStore store : FileSystems.getDefault().getFileStores()) {
            try {
                String type = store.type() == null ? "" : store.type().toLowerCase(Locale.ROOT);
                if (IGNORED_FS_TYPES.contains(type)) continue;
                long total = store.getTotalSpace();
                if (total <= 0) continue;
                long usable = Math.max(0L, store.getUsableSpace());
                long used = Math.max(0L, total - usable);
                String name = store.name() == null ? "" : store.name();
                String label = store.toString();
                if (!seen.add(name + "|" + total)) continue;
                Map<String, Object> d = new LinkedHashMap<>();
                d.put("name", name.isEmpty() ? label : name);
                d.put("mount", label);
                d.put("type", store.type());
                d.put("totalBytes", total);
                d.put("usedBytes", used);
                d.put("usableBytes", usable);
                d.put("usagePercent", round2(used * 100.0 / total));
                disks.add(d);
            } catch (Exception ignored) { }
        }
        return disks;
    }

    private static double[] readLinuxLoadAverage(double fallbackLoad1) {
        double l1 = fallbackLoad1 >= 0 ? round2(fallbackLoad1) : 0.0;
        double l5 = 0.0;
        double l15 = 0.0;
        Path loadavg = Path.of("/proc/loadavg");
        if (Files.isReadable(loadavg)) {
            try {
                String[] parts = Files.readString(loadavg).trim().split("\\s+");
                if (parts.length >= 3) {
                    l1 = round2(Double.parseDouble(parts[0]));
                    l5 = round2(Double.parseDouble(parts[1]));
                    l15 = round2(Double.parseDouble(parts[2]));
                }
            } catch (Exception ignored) { }
        }
        return new double[]{l1, l5, l15};
    }

    private static String resolveHostname() {
        try {
            return InetAddress.getLocalHost().getHostName();
        } catch (Exception ignored) {
            return "localhost";
        }
    }

    private static long parseLong(String val) {
        if (val == null || val.isBlank()) return 0L;
        try {
            return Long.parseLong(val.trim());
        } catch (NumberFormatException e) {
            return 0L;
        }
    }

    private static long extractKvLong(String raw, String key) {
        return parseLong(extractKvString(raw, key));
    }

    private static String extractKvString(String raw, String key) {
        if (raw == null) return "";
        String prefix = key + "=";
        for (String part : raw.split(",")) {
            if (part.startsWith(prefix)) return part.substring(prefix.length());
        }
        return "";
    }

    private static double round2(double v) {
        return Math.round(v * 100.0) / 100.0;
    }
}
