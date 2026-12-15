package com.wanyue.cloud.modules.drive.preview;

import com.wanyue.cloud.common.exception.BizException;
import com.wanyue.cloud.modules.auth.support.JwtTokenProvider;
import com.wanyue.cloud.modules.drive.DriveService;
import io.jsonwebtoken.JwtException;
import org.springframework.core.io.FileSystemResource;
import org.springframework.http.*;
import org.springframework.web.bind.annotation.*;

import java.io.IOException;
import java.net.URLEncoder;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;

@RestController
@RequestMapping("/api/v1/media")
public class HlsMediaController {
    private final JwtTokenProvider jwt;
    private final DriveService drive;
    private final VideoStreamingService streaming;

    public HlsMediaController(JwtTokenProvider jwt, DriveService drive, VideoStreamingService streaming) {
        this.jwt = jwt; this.drive = drive; this.streaming = streaming;
    }

    @RequestMapping(value = "/hls", method = {RequestMethod.GET, RequestMethod.HEAD})
    public ResponseEntity<?> hls(@RequestParam String ticket, @RequestParam String file,
            @RequestHeader(required = false) HttpHeaders requestHeaders,
            jakarta.servlet.http.HttpServletRequest request) throws IOException {
        JwtTokenProvider.MediaStreamTicket claims;
        try {
            claims = jwt.verifyMediaStreamTicket(ticket);
            if (!"VIDEO_HLS".equals(claims.assetType())) throw new IllegalArgumentException();
        } catch (JwtException | IllegalArgumentException invalid) {
            throw new BizException(HttpStatus.UNAUTHORIZED, 401, "视频链接已过期，请重新打开");
        }
        drive.validateMediaTicket(claims.userId(), claims.spaceId(), claims.nodeId(), claims.privateSessionId());
        drive.mediaSourceByVerifiedTicket(claims.spaceId(), claims.nodeId(), claims.versionId());
        if ("FAILED".equals(streaming.status(claims.versionId()).status()))
            throw new BizException(HttpStatus.GONE, 410, "视频处理已中断，请重试");
        var path = streaming.file(claims.versionId(), file);
        if ("index.m3u8".equals(file)) {
            var result = new StringBuilder();
            for (String line : Files.readAllLines(path)) {
                if (!line.isBlank() && !line.startsWith("#")) {
                    // Only our generated segment names can be published into the playlist.
                    streaming.file(claims.versionId(), line);
                    line = "/api/v1/media/hls?ticket=" + URLEncoder.encode(ticket, StandardCharsets.UTF_8) + "&file=" + line;
                }
                result.append(line).append('\n');
            }
            return ResponseEntity.ok().cacheControl(CacheControl.noStore())
                    .contentType(MediaType.parseMediaType("application/vnd.apple.mpegurl"))
                    .header("X-Content-Type-Options", "nosniff").body(result.toString());
        }
        long length = Files.size(path);
        var mediaType = MediaType.parseMediaType("video/mp2t");
        java.util.List<HttpRange> ranges;
        try {
            ranges = requestHeaders == null ? java.util.List.of() : requestHeaders.getRange();
        } catch (IllegalArgumentException invalid) {
            return ResponseEntity.status(HttpStatus.REQUESTED_RANGE_NOT_SATISFIABLE)
                    .header(HttpHeaders.CONTENT_RANGE, "bytes */" + length).build();
        }
        if (!ranges.isEmpty() && length > 0) {
            HttpRange range = ranges.get(0);
            long start;
            long end;
            try {
                start = range.getRangeStart(length);
                end = range.getRangeEnd(length);
            } catch (IllegalArgumentException invalid) {
                return ResponseEntity.status(HttpStatus.REQUESTED_RANGE_NOT_SATISFIABLE)
                        .header(HttpHeaders.CONTENT_RANGE, "bytes */" + length).build();
            }
            if (start < 0 || start >= length || end < start) {
                return ResponseEntity.status(HttpStatus.REQUESTED_RANGE_NOT_SATISFIABLE)
                        .header(HttpHeaders.CONTENT_RANGE, "bytes */" + length).build();
            }
            long slice = end - start + 1;
            boolean head = request != null && "HEAD".equalsIgnoreCase(request.getMethod());
            if (head) {
                return ResponseEntity.status(HttpStatus.PARTIAL_CONTENT)
                        .cacheControl(CacheControl.noStore())
                        .header(HttpHeaders.ACCEPT_RANGES, "bytes")
                        .header(HttpHeaders.CONTENT_RANGE, "bytes " + start + "-" + end + "/" + length)
                        .header("X-Content-Type-Options", "nosniff")
                        .contentType(mediaType)
                        .contentLength(slice)
                        .build();
            }
            var channel = java.nio.channels.FileChannel.open(path, java.nio.file.StandardOpenOption.READ);
            try {
                channel.position(start);
            } catch (Throwable t) {
                try { channel.close(); } catch (IOException ignored) {}
                throw t;
            }
            var bounded = new java.io.FilterInputStream(java.nio.channels.Channels.newInputStream(channel)) {
                long remaining = slice;
                @Override public int read() throws IOException {
                    if (remaining <= 0) return -1;
                    int b = super.read();
                    if (b >= 0) remaining--;
                    return b;
                }
                @Override public int read(byte[] b, int off, int len) throws IOException {
                    if (remaining <= 0) return -1;
                    int n = super.read(b, off, (int) Math.min(len, remaining));
                    if (n > 0) remaining -= n;
                    return n;
                }
            };
            return ResponseEntity.status(HttpStatus.PARTIAL_CONTENT)
                    .cacheControl(CacheControl.noStore())
                    .header(HttpHeaders.ACCEPT_RANGES, "bytes")
                    .header(HttpHeaders.CONTENT_RANGE, "bytes " + start + "-" + end + "/" + length)
                    .header("X-Content-Type-Options", "nosniff")
                    .contentType(mediaType)
                    .contentLength(slice)
                    .body(new org.springframework.core.io.InputStreamResource(bounded));
        }
        boolean head = request != null && "HEAD".equalsIgnoreCase(request.getMethod());
        if (head) {
            return ResponseEntity.ok().cacheControl(CacheControl.noStore())
                    .header(HttpHeaders.ACCEPT_RANGES, "bytes")
                    .contentType(mediaType)
                    .contentLength(length)
                    .header("X-Content-Type-Options", "nosniff").build();
        }
        return ResponseEntity.ok().cacheControl(CacheControl.noStore())
                .header(HttpHeaders.ACCEPT_RANGES, "bytes")
                .contentType(mediaType)
                .contentLength(length)
                .header("X-Content-Type-Options", "nosniff").body(new FileSystemResource(path));
    }
}
