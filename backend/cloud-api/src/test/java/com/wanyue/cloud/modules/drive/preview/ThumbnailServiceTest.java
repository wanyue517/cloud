package com.wanyue.cloud.modules.drive.preview;

import com.wanyue.cloud.modules.drive.DriveModels;
import org.apache.pdfbox.pdmodel.PDDocument;
import org.apache.pdfbox.pdmodel.PDPage;
import org.apache.poi.xslf.usermodel.XMLSlideShow;
import org.apache.poi.xssf.usermodel.XSSFWorkbook;
import org.apache.poi.xwpf.usermodel.XWPFDocument;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

import javax.imageio.ImageIO;
import java.awt.image.BufferedImage;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.zip.ZipEntry;
import java.util.zip.ZipOutputStream;

import static org.junit.jupiter.api.Assertions.*;

class ThumbnailServiceTest {
    @TempDir
    Path tempDir;

    @Test
    void generatesValidJpegThumbnailsForPdfOfficeCodeCsvAndZip() throws Exception {
        ThumbnailService svc = new ThumbnailService(tempDir.resolve("previews").toString(), "ffmpeg");

        // 1. PDF
        Path pdf = tempDir.resolve("sample.pdf");
        try (PDDocument doc = new PDDocument()) {
            doc.addPage(new PDPage());
            doc.save(pdf.toFile());
        }
        assertValidThumb(svc.getOrGenerate(101L, content(pdf, "sample.pdf", "application/pdf"), 320));

        // 2. DOCX
        Path docx = tempDir.resolve("doc.docx");
        try (XWPFDocument doc = new XWPFDocument(); var out = Files.newOutputStream(docx)) {
            doc.createParagraph().createRun().setText("Cloudlane 测试文档标题");
            doc.createParagraph().createRun().setText("这是一段用于缩略图渲染的正文内容。");
            doc.write(out);
        }
        assertValidThumb(svc.getOrGenerate(102L, content(docx, "doc.docx", "application/vnd.openxmlformats-officedocument.wordprocessingml.document"), 320));

        // 3. PPTX
        Path pptx = tempDir.resolve("deck.pptx");
        try (XMLSlideShow ppt = new XMLSlideShow(); var out = Files.newOutputStream(pptx)) {
            ppt.createSlide().createTextBox().setText("Slide 1");
            ppt.write(out);
        }
        assertValidThumb(svc.getOrGenerate(103L, content(pptx, "deck.pptx", "application/vnd.openxmlformats-officedocument.presentationml.presentation"), 320));

        // 4. XLSX
        Path xlsx = tempDir.resolve("sheet.xlsx");
        try (XSSFWorkbook wb = new XSSFWorkbook(); var out = Files.newOutputStream(xlsx)) {
            var row = wb.createSheet("Data").createRow(0);
            row.createCell(0).setCellValue("姓名");
            row.createCell(1).setCellValue("分数");
            wb.write(out);
        }
        assertValidThumb(svc.getOrGenerate(104L, content(xlsx, "sheet.xlsx", "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"), 320));

        // 5. CSV
        Path csv = tempDir.resolve("table.csv");
        Files.writeString(csv, "id,name,score\n1,Alice,98\n2,Bob,87\n", StandardCharsets.UTF_8);
        assertValidThumb(svc.getOrGenerate(105L, content(csv, "table.csv", "text/csv"), 320));

        // 6. Code (.ts) & Markdown (.md)
        Path code = tempDir.resolve("app.ts");
        Files.writeString(code, "export function hello(name: string) {\n  return `Hi ${name}`\n}\n", StandardCharsets.UTF_8);
        assertValidThumb(svc.getOrGenerate(106L, content(code, "app.ts", "text/plain"), 320));

        Path md = tempDir.resolve("readme.md");
        Files.writeString(md, "# Cloudlane\n支持多种文件缩略图。\n", StandardCharsets.UTF_8);
        assertValidThumb(svc.getOrGenerate(107L, content(md, "readme.md", "text/markdown"), 320));

        // 7. ZIP
        Path zip = tempDir.resolve("bundle.zip");
        try (ZipOutputStream zos = new ZipOutputStream(Files.newOutputStream(zip))) {
            zos.putNextEntry(new ZipEntry("notes.txt"));
            zos.write("hello".getBytes(StandardCharsets.UTF_8));
            zos.closeEntry();
        }
        assertValidThumb(svc.getOrGenerate(108L, content(zip, "bundle.zip", "application/zip"), 320));
    }

    @Test
    void cachedThumbnailDoesNotReadOriginalAgain() throws Exception {
        try (var ignored = new java.io.ByteArrayOutputStream()) {
            var service = new ThumbnailService(tempDir.resolve("previews").toString(), "ffmpeg");
            try {
                var png = tempDir.resolve("image.png");
                ImageIO.write(new BufferedImage(16, 16, BufferedImage.TYPE_INT_RGB), "png", png.toFile());
                var first = service.getOrGenerate(120L, content(png, "image.png", "image/png"), 320);
                assertTrue(first.isPresent());
                Files.delete(png);
                assertEquals(first, service.getOrGenerateLazy(120L, () -> { throw new AssertionError("cache hit read original"); }, 320));
            } finally { service.close(); }
        }
    }

    private static DriveModels.Content content(Path path, String name, String mime) throws Exception {
        return new DriveModels.Content(path, Files.size(path), name, mime, "etag");
    }

    private static void assertValidThumb(java.util.Optional<Path> result) throws Exception {
        assertTrue(result.isPresent(), "Expected thumbnail to be generated");
        Path p = result.get();
        assertTrue(Files.isRegularFile(p) && Files.size(p) > 0);
        BufferedImage img = ImageIO.read(p.toFile());
        assertNotNull(img, "Thumbnail should be readable JPEG");
        assertTrue(img.getWidth() > 0 && img.getHeight() > 0);
    }
    @Test
    void respectsExifRotationForScreenPreview() {
        var image = new java.awt.image.BufferedImage(3, 2, java.awt.image.BufferedImage.TYPE_INT_RGB);
        image.setRGB(0, 0, java.awt.Color.RED.getRGB());
        var rotated = ThumbnailService.orientJpeg(image, 6);
        assertEquals(2, rotated.getWidth());
        assertEquals(3, rotated.getHeight());
        assertEquals(java.awt.Color.RED.getRGB(), rotated.getRGB(1, 0));
        image.flush();
        rotated.flush();
    }

    @Test
    void regeneratesLegacyLandscapeThumbAndAppliesExifAtEveryWidth() throws Exception {
        var service = new ThumbnailService(tempDir.toString(), "ffmpeg");
        try {
            Path raw = tempDir.resolve("sensor.jpg");
            var image = new BufferedImage(120, 80, BufferedImage.TYPE_INT_RGB);
            assertTrue(ImageIO.write(image, "jpeg", raw.toFile()));
            byte[] jpeg = Files.readAllBytes(raw);
            for (int orientation = 1; orientation <= 8; orientation++) {
                var tiff = java.nio.ByteBuffer.allocate(26).order(orientation % 2 == 0
                        ? java.nio.ByteOrder.LITTLE_ENDIAN : java.nio.ByteOrder.BIG_ENDIAN);
                boolean little = tiff.order() == java.nio.ByteOrder.LITTLE_ENDIAN;
                tiff.put((byte)(little ? 'I' : 'M')).put((byte)(little ? 'I' : 'M')).putShort((short)42).putInt(8);
                tiff.putShort((short)1).putShort((short)0x112).putShort((short)3).putInt(1).putShort((short)orientation).putShort((short)0).putInt(0);
                var bytes = new java.io.ByteArrayOutputStream();
                bytes.write(jpeg, 0, 2);
                bytes.write(new byte[]{(byte)0xff, (byte)0xe1, 0, 34, 'E','x','i','f',0,0});
                bytes.write(tiff.array());
                bytes.write(jpeg, 2, jpeg.length - 2);
                Path original = tempDir.resolve("photo-" + orientation + ".jpg");
                Files.write(original, bytes.toByteArray());
                assertEquals(orientation, ThumbnailService.jpegOrientation(original));
                for (int width : new int[]{240,480,640,2048}) {
                    Path old = tempDir.resolve("thumbs/" + orientation + "_" + width + ".jpg");
                    Files.write(old, jpeg);
                    var result = service.getOrGenerate(orientation, content(original, "photo.jpg", "image/jpeg"), width).orElseThrow();
                    assertNotEquals(old, result);
                    assertEquals(result, service.findCached(orientation, width).orElseThrow());
                    var thumb = ImageIO.read(result.toFile());
                    assertEquals(orientation >= 5 ? 80 : 120, thumb.getWidth());
                    assertEquals(orientation >= 5 ? 120 : 80, thumb.getHeight());
                    thumb.flush();
                }
            }
        } finally { service.close(); }
    }

    @Test
    void readsExifFromPngAndWebpContainersWithoutDecodingPixels() throws Exception {
        var tiff = java.nio.ByteBuffer.allocate(26).order(java.nio.ByteOrder.LITTLE_ENDIAN);
        tiff.put((byte)'I').put((byte)'I').putShort((short)42).putInt(8);
        tiff.putShort((short)1).putShort((short)0x112).putShort((short)3).putInt(1).putShort((short)8).putShort((short)0).putInt(0);
        var png = tempDir.resolve("exif.png");
        var pngBytes = java.nio.ByteBuffer.allocate(8 + 12 + 26);
        pngBytes.putLong(0x89504e470d0a1a0aL).putInt(26).putInt(0x65584966).put(tiff.array());
        var crc = new java.util.zip.CRC32();
        crc.update(new byte[]{'e','X','I','f'});
        crc.update(tiff.array());
        pngBytes.putInt((int) crc.getValue());
        Files.write(png, pngBytes.array());
        assertEquals(8, ThumbnailService.jpegOrientation(png));

        var webp = tempDir.resolve("exif.webp");
        var webpBytes = java.nio.ByteBuffer.allocate(12 + 8 + 26);
        webpBytes.putInt(0x52494646).putInt(Integer.reverseBytes(38)).putInt(0x57454250)
                .putInt(0x45584946).putInt(Integer.reverseBytes(26)).put(tiff.array());
        Files.write(webp, webpBytes.array());
        assertEquals(8, ThumbnailService.jpegOrientation(webp));
        Files.write(webp, new byte[]{'R','I','F','F'});
        assertEquals(1, ThumbnailService.jpegOrientation(webp));
    }

    @Test
    void extractsEmbeddedJpegPreviewFromRawDngContainer() throws Exception {
        var service = new ThumbnailService(tempDir.toString(), "ffmpeg");
        try {
            var smallImg = new BufferedImage(64, 48, BufferedImage.TYPE_INT_RGB);
            var largeImg = new BufferedImage(320, 200, BufferedImage.TYPE_INT_RGB);
            var smallOut = new java.io.ByteArrayOutputStream();
            var largeOut = new java.io.ByteArrayOutputStream();
            assertTrue(ImageIO.write(smallImg, "jpeg", smallOut));
            assertTrue(ImageIO.write(largeImg, "jpeg", largeOut));

            // Synthetic TIFF/DNG container with orientation=6 and two embedded JPEG previews
            var tiff = java.nio.ByteBuffer.allocate(26).order(java.nio.ByteOrder.LITTLE_ENDIAN);
            tiff.put((byte)'I').put((byte)'I').putShort((short)42).putInt(8);
            tiff.putShort((short)1).putShort((short)0x112).putShort((short)3).putInt(1).putShort((short)6).putShort((short)0).putInt(0);

            var dngBytes = new java.io.ByteArrayOutputStream();
            dngBytes.write(tiff.array());
            dngBytes.write(new byte[64]);
            dngBytes.write(smallOut.toByteArray());
            dngBytes.write(new byte[128]);
            dngBytes.write(largeOut.toByteArray());

            Path dng = tempDir.resolve("IMG_14PRO.DNG");
            Files.write(dng, dngBytes.toByteArray());

            assertEquals(6, ThumbnailService.jpegOrientation(dng));
            var thumbPath = service.getOrGenerate(901L, content(dng, "IMG_14PRO.DNG", "image/x-adobe-dng"), 480).orElseThrow();
            var decoded = ImageIO.read(thumbPath.toFile());
            assertNotNull(decoded);
            // Large 320x200 preview rotated 90deg by TIFF orientation=6 -> 200x320
            assertEquals(200, decoded.getWidth());
            assertEquals(320, decoded.getHeight());
            decoded.flush();
        } finally {
            service.close();
        }
    }
}
