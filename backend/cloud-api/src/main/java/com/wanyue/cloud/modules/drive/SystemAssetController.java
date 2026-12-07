package com.wanyue.cloud.modules.drive;

import com.wanyue.cloud.common.result.R;
import com.wanyue.cloud.common.security.SecurityContextUtil;
import org.springframework.core.io.FileSystemResource;
import org.springframework.http.*;
import org.springframework.security.core.Authentication;
import org.springframework.web.bind.annotation.*;
import org.springframework.web.context.request.WebRequest;
import org.springframework.web.multipart.MultipartFile;

import java.io.IOException;
import java.util.Map;

/**
 * 系统级图片资源上传与公开访问接口（头像、站点 Logo 等）。
 */
@RestController
@RequestMapping("/api/v1")
public class SystemAssetController {
    private final SystemAssetService assetService;

    public SystemAssetController(SystemAssetService assetService) {
        this.assetService = assetService;
    }

    @PostMapping("/assets/images")
    public R<Map<String, Object>> uploadImage(
            Authentication auth,
            @RequestParam MultipartFile file,
            @RequestParam(defaultValue = "general") String category) throws IOException {
        return R.ok(assetService.uploadImage(SecurityContextUtil.currentUserId(auth), file, category));
    }

    @GetMapping("/public/assets/{id}")
    public ResponseEntity<FileSystemResource> getPublicAsset(@PathVariable long id, WebRequest webRequest) {
        String etag = "\"sys-asset-" + id + "\"";
        CacheControl cc = CacheControl.maxAge(java.time.Duration.ofDays(30)).cachePublic().immutable();
        if (webRequest.checkNotModified(etag)) {
            return ResponseEntity.status(HttpStatus.NOT_MODIFIED).eTag(etag).cacheControl(cc).build();
        }
        return assetService.resolvePublicAsset(id)
                .map(asset -> ResponseEntity.ok()
                        .header("X-Content-Type-Options", "nosniff")
                        .eTag(etag)
                        .cacheControl(cc)
                        .contentType(MediaType.parseMediaType(asset.mimeType()))
                        .body(new FileSystemResource(asset.path())))
                .orElseGet(() -> ResponseEntity.notFound().build());
    }
}
