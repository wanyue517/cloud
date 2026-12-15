package com.wanyue.cloud.modules.drive.preview;

import com.wanyue.cloud.common.exception.BizException;
import com.wanyue.cloud.modules.drive.DriveModels;
import com.wanyue.cloud.modules.drive.storage.StorageRouterService;
import org.junit.jupiter.api.Test;

import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.nio.charset.Charset;
import java.nio.charset.StandardCharsets;
import java.util.Random;
import java.util.concurrent.atomic.AtomicLong;
import java.util.zip.ZipEntry;
import java.util.zip.ZipOutputStream;

import static org.junit.jupiter.api.Assertions.*;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.anyLong;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.when;

class ArchivePreviewServiceTest {

    @Test
    void listAndExtractLargeZipUsesOnlyRangeBytesWithoutFullDownload() throws Exception {
        ByteArrayOutputStream baos = new ByteArrayOutputStream();
        try (ZipOutputStream zos = new ZipOutputStream(baos, Charset.forName("GB18030"))) {
            // Put a 2MB random (incompressible) payload first so the ZIP is > 2MB
            byte[] payload = new byte[2 * 1024 * 1024];
            new Random(42).nextBytes(payload);
            zos.putNextEntry(new ZipEntry("big/blob.bin"));
            zos.write(payload);
            zos.closeEntry();

            // Put a small Chinese-named text file at the end
            zos.putNextEntry(new ZipEntry("文档/说明.txt"));
            zos.write("你好，Range 秒开测试！".getBytes(StandardCharsets.UTF_8));
            zos.closeEntry();
        }
        byte[] zipBytes = baos.toByteArray();
        assertTrue(zipBytes.length > 2 * 1024 * 1024);

        AtomicLong bytesRead = new AtomicLong(0);
        StorageRouterService storage = mock(StorageRouterService.class);
        when(storage.openRange(any(), anyLong(), anyLong())).thenAnswer(inv -> {
            long start = inv.getArgument(1);
            long end = inv.getArgument(2);
            int len = (int) (end - start + 1);
            bytesRead.addAndGet(len);
            return new ByteArrayInputStream(zipBytes, (int) start, len);
        });

        DriveModels.MediaSource source = new DriveModels.MediaSource(
                1L, 1L, "k", zipBytes.length, "demo.zip", "application/zip", "etag");
        ArchivePreviewService service = new ArchivePreviewService(2000, 52_428_800L, 100.0);

        // 1. Listing should read only the tail block(s), far less than the 2MB ZIP size
        var listing = service.listEntries(source, storage);
        assertEquals("ZIP", listing.format());
        assertEquals(2, listing.totalEntries());
        assertFalse(listing.truncated());
        assertTrue(listing.entries().stream().anyMatch(e -> "文档/说明.txt".equals(e.path())));
        assertTrue(bytesRead.get() < 512 * 1024, "Expected Range listing to read < 512KB, actual=" + bytesRead.get());

        // 2. Extracting the small entry should read only its local header + data
        bytesRead.set(0);
        var extracted = service.extractEntry(source, storage, "文档/说明.txt");
        assertEquals("说明.txt", extracted.fileName());
        assertEquals("你好，Range 秒开测试！", new String(extracted.data(), StandardCharsets.UTF_8));
        assertTrue(bytesRead.get() < 512 * 1024, "Expected Range extract to read < 512KB, actual=" + bytesRead.get());

        // 3. Zip Slip paths must be rejected
        assertThrows(BizException.class, () -> service.extractEntry(source, storage, "../secret.txt"));
    }
}
