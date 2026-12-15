package com.wanyue.cloud.modules.drive;

import com.wanyue.cloud.common.result.R;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.validation.Valid;
import org.springframework.security.core.Authentication;
import org.springframework.web.bind.annotation.*;
import org.springframework.web.multipart.MultipartFile;
import java.io.IOException;
import java.util.Locale;
import static com.wanyue.cloud.modules.drive.DriveModels.*;

@RestController
@RequestMapping("/api/v1/uploads")
public class UploadController {
    private final UploadService uploads;
    private final DirectUploadService direct;
    public UploadController(UploadService uploads, DirectUploadService direct) { this.uploads=uploads; this.direct=direct; }
    @PostMapping("/{id}/direct") public R<java.util.Map<String, Object>> directInfo(Authentication a,@PathVariable long id) throws IOException {
        return R.ok(direct.info(DriveController.user(a),id));
    }
    @GetMapping("/{id}/direct/parts/{index}") public R<java.util.Map<String, Object>> directPart(Authentication a,@PathVariable long id,@PathVariable int index) throws IOException {
        return R.ok(direct.presign(DriveController.user(a),id,index));
    }
    @PostMapping("/{id}/fallback") public R<Upload> fallback(Authentication a,@PathVariable long id) throws IOException {
        return R.ok(uploads.fallback(DriveController.user(a),id));
    }
    @GetMapping public R<java.util.List<java.util.Map<String, Object>>> list(Authentication a) { return R.ok(uploads.listByUser(DriveController.user(a))); }
    @GetMapping("/paged") public R<java.util.Map<String, Object>> listPaged(
            Authentication a,
            @RequestParam(required = false) String status,
            @RequestParam(defaultValue = "1") int page,
            @RequestParam(defaultValue = "10") int pageSize) {
        return R.ok(uploads.listByUserPaged(DriveController.user(a), status, page, pageSize));
    }
    @PostMapping public R<Upload> create(Authentication a,@Valid @RequestBody UploadInput input,@RequestParam(required=false) String requestId,@RequestParam(required=false) String backupConflict,
            @RequestParam(defaultValue="1") int backupProtocol, HttpServletRequest request) throws IOException {
        return R.ok(uploads.create(DriveController.user(a),input,requestId,backupConflict,backupProtocol,resolveClientType(request)));
    }
    @GetMapping("/{id}") public R<Upload> status(Authentication a,@PathVariable long id) throws IOException { return R.ok(uploads.status(DriveController.user(a),id,false)); }
    @GetMapping("/{id}/presign") public R<java.util.Map<String, Object>> presign(Authentication a,@PathVariable long id,@RequestParam(defaultValue="900") int expiresSeconds) throws IOException {
        direct.info(DriveController.user(a),id);
        return R.ok(direct.presign(DriveController.user(a),id,0));
    }
    @PutMapping("/{id}/chunks/{index}") public R<Void> chunk(Authentication a,@PathVariable long id,@PathVariable int index,@RequestParam MultipartFile file,@RequestParam(required=false) String sha256) throws IOException {
        try(var in=file.getInputStream()) {uploads.chunk(DriveController.user(a),id,index,in,file.getSize(),sha256);} return R.ok();
    }
    @PostMapping("/{id}/complete") public R<String> complete(Authentication a,@PathVariable long id,@RequestParam(required=false) String expectedSha256) throws IOException {
        return R.ok(uploads.complete(DriveController.user(a),id,expectedSha256));
    }
    @PostMapping("/{id}/finalize") public R<Upload> finalizeUpload(Authentication a,@PathVariable long id,@RequestParam(required=false) String expectedSha256,@RequestParam(required=false) String backupConflict) throws IOException {
        return R.ok(uploads.requestCompletion(DriveController.user(a),id,expectedSha256,backupConflict));
    }
    @DeleteMapping("/{id}") public R<Void> cancel(Authentication a,@PathVariable long id) { uploads.cancel(DriveController.user(a),id);return R.ok(); }

    private static String resolveClientType(HttpServletRequest request) {
        if (request == null) return "WEB";
        String explicit = request.getHeader("X-Client-Type");
        if (explicit != null && !explicit.isBlank()) return explicit.trim().toUpperCase(Locale.ROOT);
        String ua = request.getHeader("User-Agent");
        if (ua == null) return "WEB";
        String lower = ua.toLowerCase(Locale.ROOT);
        if (lower.contains("iphone") || lower.contains("ipad") || lower.contains("cfnetwork")) return "IOS";
        if (lower.contains("android")) return "ANDROID";
        return "WEB";
    }
}
