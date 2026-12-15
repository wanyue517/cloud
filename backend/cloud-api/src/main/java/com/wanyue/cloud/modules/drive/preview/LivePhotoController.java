package com.wanyue.cloud.modules.drive.preview;

import com.wanyue.cloud.common.result.R;
import com.wanyue.cloud.common.security.UserIdPrincipal;
import jakarta.validation.Valid;
import jakarta.validation.constraints.Positive;
import org.springframework.security.core.Authentication;
import org.springframework.web.bind.annotation.*;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import org.springframework.http.*;
import org.springframework.web.servlet.mvc.method.annotation.StreamingResponseBody;

@RestController
@RequestMapping("/api/v1/spaces/{space}/nodes/{id}/live-photo")
public class LivePhotoController {
    private final LivePhotoService service;
    public LivePhotoController(LivePhotoService service) { this.service = service; }
    public record PairInput(@Positive long versionId, @Positive long videoNodeId, @Positive Long posterNodeId) {}

    @GetMapping
    public R<LivePhotoService.State> inspect(Authentication auth, @PathVariable long space, @PathVariable long id,
            @RequestParam(required = false) Long versionId, @RequestParam(defaultValue = "false") boolean retry) throws IOException {
        return R.ok(service.inspect(((UserIdPrincipal) auth.getPrincipal()).userId(), space, id, versionId, retry));
    }

    @PostMapping
    public R<LivePhotoService.State> pair(Authentication auth, @PathVariable long space, @PathVariable long id,
            @Valid @RequestBody PairInput input, @RequestParam(required=false) String backupTicket) throws IOException {
        if (backupTicket!=null) return R.ok(service.pairBackup(((UserIdPrincipal)auth.getPrincipal()).userId(),
                space,id,input.versionId(),input.videoNodeId(),input.posterNodeId(),backupTicket));
        return R.ok(service.pair(((UserIdPrincipal) auth.getPrincipal()).userId(), space, id, input.versionId(), input.videoNodeId(), input.posterNodeId()));
    }

    @GetMapping("/parts/{kind}")
    public ResponseEntity<StreamingResponseBody> originalPart(Authentication auth, @PathVariable long space, @PathVariable long id,
            @PathVariable String kind, @RequestParam(required = false) Long versionId) throws IOException {
        var part = service.part(((UserIdPrincipal) auth.getPrincipal()).userId(), space, id, versionId, kind);
        return partResponse(part, false);
    }

    @GetMapping("/cache-allowed")
    public R<Boolean> cacheAllowed(Authentication auth, @PathVariable long space, @PathVariable long id,
            @RequestParam(required = false) Long versionId) {
        return R.ok(service.cacheAllowed(((UserIdPrincipal) auth.getPrincipal()).userId(), space, id, versionId));
    }

    @GetMapping("/screen")
    public ResponseEntity<StreamingResponseBody> screenImage(Authentication auth, @PathVariable long space, @PathVariable long id,
            @RequestParam(required = false) Long versionId) throws IOException {
        var preview = service.screenImage(((UserIdPrincipal) auth.getPrincipal()).userId(), space, id, versionId);
        return preview.isPresent() ? partResponse(preview.get(), true) : imagePreview(auth, space, id, versionId);
    }

    @GetMapping("/image")
    public ResponseEntity<StreamingResponseBody> imagePreview(Authentication auth, @PathVariable long space, @PathVariable long id,
            @RequestParam(required = false) Long versionId) throws IOException {
        long user = ((UserIdPrincipal) auth.getPrincipal()).userId();
        var stream = service.streamImage(user, space, id, versionId);
        if (stream.isEmpty()) return partResponse(service.imagePreview(user, space, id, versionId), true);
        var image = stream.get();
        var source = image.source();
        StreamingResponseBody body = output -> {
            try (var input = service.openStreamImage(image)) {
                byte[] buffer = new byte[64 * 1024];
                long remaining = image.length();
                while (remaining > 0) {
                    int n = input.read(buffer, 0, (int)Math.min(buffer.length, remaining));
                    if (n < 0) throw new java.io.EOFException("图片资源不完整");
                    output.write(buffer, 0, n);
                    remaining -= n;
                }
            }
        };
        return ResponseEntity.ok().cacheControl(CacheControl.noStore()).contentLength(image.length())
                .contentType(MediaType.parseMediaType(source.mimeType()))
                .header("X-Content-Type-Options", "nosniff")
                .header(HttpHeaders.CONTENT_DISPOSITION, ContentDisposition.inline().filename(source.name(), StandardCharsets.UTF_8).build().toString())
                .body(body);
    }

    private ResponseEntity<StreamingResponseBody> partResponse(LivePhotoService.Part part, boolean inline) {
        StreamingResponseBody body = output -> {
            try (var input = new java.io.RandomAccessFile(part.content().path().toFile(), "r")) {
                input.seek(part.offset());
                byte[] buffer = new byte[64 * 1024];
                long remaining = part.length();
                while (remaining > 0) {
                    int n = input.read(buffer, 0, (int) Math.min(buffer.length, remaining));
                    if (n < 0) throw new java.io.EOFException("实况资源不完整");
                    output.write(buffer, 0, n);
                    remaining -= n;
                }
            }
        };
        return ResponseEntity.ok().cacheControl(CacheControl.noStore()).contentLength(part.length())
                .contentType(MediaType.parseMediaType(part.mimeType()))
                .header("X-Content-Type-Options", "nosniff")
                .header(HttpHeaders.CONTENT_DISPOSITION, (inline ? ContentDisposition.inline() : ContentDisposition.attachment()).filename(part.name(), StandardCharsets.UTF_8).build().toString())
                .body(body);
    }

    @GetMapping("/motion-photo")
    public ResponseEntity<StreamingResponseBody> motionPhoto(Authentication auth, @PathVariable long space, @PathVariable long id,
            @RequestParam(required = false) Long versionId) throws IOException {
        var export = service.motionExport(((UserIdPrincipal) auth.getPrincipal()).userId(), space, id, versionId);
        StreamingResponseBody body = output -> MotionPhotoWriter.write(export.photo(), export.video(), output);
        return ResponseEntity.ok().cacheControl(CacheControl.noStore()).contentType(MediaType.IMAGE_JPEG)
                .header("X-Content-Type-Options", "nosniff")
                .header(HttpHeaders.CONTENT_DISPOSITION, ContentDisposition.attachment().filename("Cloudlane-" + id + "MP.jpg").build().toString())
                .body(body);
    }

    /** One download contains both untouched originals, including when transcoding is unavailable. */
    @GetMapping("/originals")
    public ResponseEntity<StreamingResponseBody> originals(Authentication auth, @PathVariable long space, @PathVariable long id,
            @RequestParam(required = false) Long versionId) throws IOException {
        long user = ((UserIdPrincipal) auth.getPrincipal()).userId();
        var photo = service.part(user, space, id, versionId, "photo");
        var video = service.part(user, space, id, versionId, "video");
        StreamingResponseBody body = output -> {
            var zip = new java.util.zip.ZipOutputStream(output, StandardCharsets.UTF_8);
            for (var part : java.util.List.of(photo, video)) {
                String extension = com.wanyue.cloud.modules.drive.DriveService.originalExtension(part.name(),part.mimeType());
                zip.putNextEntry(new java.util.zip.ZipEntry((part == photo ? "photo." : "paired.") + extension));
                try (var input = new java.io.RandomAccessFile(part.content().path().toFile(), "r")) {
                    input.seek(part.offset());
                    byte[] buffer = new byte[64 * 1024];
                    long remaining = part.length();
                    while (remaining > 0) {
                        int n = input.read(buffer, 0, (int) Math.min(buffer.length, remaining));
                        if (n < 0) throw new java.io.EOFException("实况原件不完整");
                        zip.write(buffer, 0, n);
                        remaining -= n;
                    }
                }
                zip.closeEntry();
            }
            zip.finish();
        };
        return ResponseEntity.ok().cacheControl(CacheControl.noStore()).contentType(MediaType.parseMediaType("application/zip"))
                .header(HttpHeaders.CONTENT_DISPOSITION, ContentDisposition.attachment().filename("Live-" + id + ".zip").build().toString())
                .header("X-Content-Type-Options", "nosniff").body(body);
    }
}
