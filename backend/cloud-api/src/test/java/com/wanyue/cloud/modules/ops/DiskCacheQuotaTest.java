package com.wanyue.cloud.modules.ops;

import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import java.io.IOException;
import java.nio.file.*;
import java.nio.file.attribute.FileTime;
import java.util.concurrent.*;
import static org.junit.jupiter.api.Assertions.*;
import static com.wanyue.cloud.modules.ops.DiskCacheQuota.Kind.*;

class DiskCacheQuotaTest {
    @TempDir Path root;
    private int cap = 1;

    private DiskCacheQuota quota() {
        return new DiskCacheQuota(new SystemPolicyService(null) {
            @Override public int getInt(String key, int d, int min, int max) { return cap; }
        }, root.resolve("preview").toString(), root.toString());
    }

    private Path file(String name, int kb) throws IOException {
        Path p = root.resolve(name);
        Files.createDirectories(p.getParent());
        return Files.write(p, new byte[kb * 1024]);
    }

    @Test void writesAndLoweredLimitsRespectSeparateBuckets() throws Exception {
        DiskCacheQuota q = quota();
        cap = 2;
        Path thumb = file("preview/thumbs/photo.jpg", 700);
        Path source = file("uploads/in-progress", 1500);
        Path old = file("preview/office/old.pdf", 700);
        Files.setLastModifiedTime(old, FileTime.fromMillis(1000));
        Path next = old.resolveSibling("new.pdf");
        q.publish(PREVIEWS, file("preview/new.tmp", 600), next);
        assertTrue(Files.exists(old));
        cap = 1;
        q.checkLimits();
        assertFalse(Files.exists(old));
        assertTrue(Files.exists(thumb) && Files.exists(next) && Files.exists(source));
        q.publish(PREVIEWS, file("preview/replacement.tmp", 800), next);
        assertEquals(800L * 1024, Files.size(next));
    }

    @Test void oversizedObjectDoesNotDisplaceExistingCache() throws Exception {
        var q = quota();
        Path old = file("storage-cache/a.bin", 512);
        Path temp = file("storage-cache/s3-new.tmp", 1025);
        Path next = old.resolveSibling("next.bin");
        assertThrows(IOException.class, () -> q.publish(STORAGE, temp, next));
        assertTrue(Files.exists(old) && Files.exists(temp));
        assertFalse(Files.exists(next));
    }

    @Test void hlsStreamsAreKeptTogetherAndRunningJobsAreProtected() throws Exception {
        var q = quota();
        Path segment = file("preview/hls/7/segment-000000.ts", 1200);
        Path manifest = file("preview/hls/7/index.m3u8", 1);
        q.startHls(segment.getParent());
        q.checkLimits();
        assertTrue(Files.exists(segment) && Files.exists(manifest));
        q.finishHls(segment.getParent());
        assertFalse(Files.exists(segment) || Files.exists(manifest));
    }

    @Test void concurrentWritersCannotBothUseTheSameSpace() throws Exception {
        var q = quota();
        var pool = Executors.newFixedThreadPool(2);
        try {
            var jobs = new java.util.ArrayList<Future<?>>();
            for (String key : java.util.List.of("a", "b")) {
                jobs.add(pool.submit(() -> {
                    var tmp = file("preview/thumbs/" + key + ".tmp.jpg", 670);
                    q.publish(THUMBS, tmp, tmp.resolveSibling(key + ".jpg"));
                    return null;
                }));
            }
            for (var job : jobs) job.get();
            assertEquals(670L * 1024, q.trim(THUMBS, 0).remaining());
        } finally { pool.shutdownNow(); }
    }
}
