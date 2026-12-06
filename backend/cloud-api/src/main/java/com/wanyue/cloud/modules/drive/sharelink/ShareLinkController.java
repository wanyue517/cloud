package com.wanyue.cloud.modules.drive.sharelink;

import com.wanyue.cloud.common.exception.BizException;
import com.wanyue.cloud.common.result.R;
import com.wanyue.cloud.common.security.UserIdPrincipal;
import com.wanyue.cloud.modules.drive.DriveModels;
import com.wanyue.cloud.modules.drive.sharelink.ShareLinkModels.*;
import jakarta.validation.Valid;
import org.springframework.core.io.FileSystemResource;
import org.springframework.http.*;
import org.springframework.security.core.Authentication;
import org.springframework.web.bind.annotation.*;
import org.springframework.web.context.request.WebRequest;

import java.nio.charset.StandardCharsets;
import java.util.List;

@RestController
@RequestMapping("/api/v1")
public class ShareLinkController {
    private final ShareLinkService service;
    @org.springframework.beans.factory.annotation.Autowired
    private com.wanyue.cloud.modules.drive.preview.LivePhotoService livePhotos;
    @org.springframework.beans.factory.annotation.Autowired
    private com.wanyue.cloud.modules.drive.preview.PreviewController previews;
    @org.springframework.beans.factory.annotation.Autowired
    private com.wanyue.cloud.modules.drive.preview.LivePhotoController liveController;
    @org.springframework.beans.factory.annotation.Autowired
    private com.wanyue.cloud.modules.auth.support.JwtTokenProvider jwt;

    @org.springframework.beans.factory.annotation.Autowired
    private com.wanyue.cloud.modules.drive.DriveService drive;
    @org.springframework.beans.factory.annotation.Autowired
    private com.wanyue.cloud.modules.drive.preview.MediaStreamController mediaStreams;

    @RequestMapping(value = "/public/shares/{token}/media", method = {RequestMethod.GET, RequestMethod.HEAD})
    public ResponseEntity<org.springframework.web.servlet.mvc.method.annotation.StreamingResponseBody> publicMedia(
            @PathVariable String token, @RequestParam(required = false) String password,
            @RequestParam(required = false) Long nodeId, @RequestHeader HttpHeaders headers,
            jakarta.servlet.http.HttpServletRequest request) throws java.io.IOException {
        var access = service.publicLiveAccess(token, password, nodeId);
        var source = drive.mediaSourceByVerifiedTicket(access.space(), access.node(), access.version());
        var type = resolveMediaType(source.mimeType(), source.name());
        if (!"video".equals(type.getType()) && !"audio".equals(type.getType()))
            throw BizException.notFound("媒体文件不存在");
        return mediaStreams.streamAuthorizedSource(null, source, source.name(), type.toString(), headers, request);
    }

    public ShareLinkController(ShareLinkService service) {
        this.service = service;
    }

    private static long user(Authentication auth) {
        return ((UserIdPrincipal) auth.getPrincipal()).userId();
    }

    @PostMapping("/spaces/{space}/nodes/{id}/share-links")
    public R<CreatedShareLink> create(
            Authentication auth,
            @PathVariable long space,
            @PathVariable long id,
            @Valid @RequestBody CreateShareLinkInput input) {
        return R.ok(service.create(user(auth), space, id, input));
    }

    @GetMapping("/share-links")
    public R<List<ShareLinkItem>> listMyLinks(Authentication auth) {
        return R.ok(service.listMyLinks(user(auth)));
    }

    @GetMapping("/share-links/{id}/recover")
    public ResponseEntity<R<CreatedShareLink>> recover(Authentication auth, @PathVariable long id) {
        return ResponseEntity.ok().cacheControl(CacheControl.noStore()).body(R.ok(service.recoverLink(user(auth), id)));
    }

    @GetMapping("/public/shares/{token}/thumbnail")
    public ResponseEntity<FileSystemResource> thumbnail(
            @PathVariable String token,
            @RequestHeader(value = "X-Share-Password", required = false) String passwordHeader,
            @RequestParam(value = "password", required = false) String passwordParam,
            @RequestParam(required = false) Long nodeId,
            @RequestParam(defaultValue = "240") int width) {
        String effectivePassword = passwordHeader != null ? passwordHeader : passwordParam;
        return service.publicThumbnail(token, effectivePassword, nodeId, Math.min(640, Math.max(240, width)))
                .map(path -> ResponseEntity.ok().cacheControl(CacheControl.noStore())
                        .contentType(MediaType.IMAGE_JPEG).body(new FileSystemResource(path)))
                .orElseGet(() -> ResponseEntity.notFound().build());
    }

    @PostMapping("/share-links/{id}/disable")
    public R<Void> disable(Authentication auth, @PathVariable long id) {
        service.disable(user(auth), id);
        return R.ok();
    }

    @GetMapping("/public/shares/{token}")
    public R<PublicShareMeta> publicMeta(
            @PathVariable String token,
            @RequestHeader(value = "X-Share-Password", required = false) String passwordHeader,
            @RequestParam(required = false) String password) {
        return R.ok(service.publicMeta(token, passwordHeader != null ? passwordHeader : password));
    }

    @PostMapping("/public/shares/{token}/verify")
    public R<Boolean> verifyPassword(@PathVariable String token, @Valid @RequestBody VerifyPasswordInput input) {
        return R.ok(service.verifyPassword(token, input.password()));
    }

    @GetMapping("/public/shares/{token}/nodes")
    public R<PublicNodeList> publicNodes(
            @PathVariable String token,
            @RequestHeader(value = "X-Share-Password", required = false) String passwordHeader,
            @RequestParam(required = false) String password,
            @RequestParam(required = false) Long parentId,
            @RequestParam(defaultValue = "1") int page,
            @RequestParam(defaultValue = "60") int pageSize) {
        return R.ok(service.publicNodes(token, passwordHeader != null ? passwordHeader : password, parentId, page, pageSize));
    }

    @GetMapping("/public/shares/{token}/content")
    public ResponseEntity<FileSystemResource> publicContent(
            @PathVariable String token,
            @RequestHeader(value = "X-Share-Password", required = false) String passwordHeader,
            @RequestParam(required = false) String password,
            @RequestParam(required = false) Long nodeId,
            @RequestParam(defaultValue = "true") boolean download,
            @RequestHeader(value="User-Agent",required=false) String userAgent,
            WebRequest webRequest) {
        DriveModels.Content c = service.publicContent(token, passwordHeader != null ? passwordHeader : password, nodeId, download);
        if (download && userAgent != null && userAgent.toLowerCase(java.util.Locale.ROOT).contains("android") && "application/zip".equals(c.mimeType())) {
            var access=service.publicLiveAccess(token,passwordHeader != null ? passwordHeader : password,nodeId);
            try {
                if (livePhotos.inspect(access.user(),access.space(),access.node(),access.version(),false).livePhoto())
                    c=livePhotos.motionDownload(access.user(),access.space(),access.node(),access.version());
            } catch (java.io.IOException error) { throw BizException.conflict("动态照片生成失败，请稍后重试"); }
        }
        String etag = (c.etag() != null && !c.etag().isBlank()) ? ("\"" + c.etag() + "\"") : ("\"" + c.size() + "-" + c.name().hashCode() + "\"");
        if (!download && webRequest.checkNotModified(etag)) {
            return ResponseEntity.status(HttpStatus.NOT_MODIFIED).eTag(etag).cacheControl(CacheControl.noCache().cachePrivate()).build();
        }
        MediaType mediaType = resolveMediaType(c.mimeType(), c.name());
        var builder = ResponseEntity.ok()
                .header(HttpHeaders.CONTENT_DISPOSITION,
                        (download ? ContentDisposition.attachment() : ContentDisposition.inline()).filename(c.name(), StandardCharsets.UTF_8).build().toString())
                .header("X-Content-Type-Options", "nosniff")
                .eTag(etag)
                .cacheControl(download ? CacheControl.noStore() : CacheControl.noCache().cachePrivate())
                .contentType(mediaType);
        if (!download && "text".equalsIgnoreCase(mediaType.getType()) && "html".equalsIgnoreCase(mediaType.getSubtype())) {
            builder.header("Content-Security-Policy", "sandbox allow-scripts; default-src 'none'; style-src 'unsafe-inline' *; img-src * data: blob:; script-src 'unsafe-inline' *;");
        }
        return builder.body(new FileSystemResource(c.path()));
    }

    @GetMapping("/public/shares/{token}/live-photo")
    public R<com.wanyue.cloud.modules.drive.preview.LivePhotoService.State> publicLivePhoto(@PathVariable String token,
            @RequestParam(required=false) String password, @RequestParam(required=false) Long nodeId,
            @RequestParam(defaultValue="false") boolean retry) throws java.io.IOException {
        var access=service.publicLiveAccess(token,password,nodeId);
        return R.ok(livePhotos.inspect(access.user(),access.space(),access.node(),access.version(),retry));
    }

    @PostMapping("/public/shares/{token}/live-photo/ticket")
    public R<com.wanyue.cloud.modules.drive.preview.PreviewController.StreamTicketResponse> publicLiveTicket(@PathVariable String token,
            @RequestParam(required=false) String password, @RequestParam(required=false) Long nodeId) {
        var access=service.publicLiveAccess(token,password,nodeId);
        Authentication grant=new org.springframework.security.authentication.UsernamePasswordAuthenticationToken((UserIdPrincipal)()->access.user(),null,List.of());
        return previews.createStreamTicket(grant,access.space(),access.node(),access.version(),"LIVE_PHOTO_MP4",false);
    }

    @GetMapping("/public/shares/{token}/live-photo/image")
    public ResponseEntity<org.springframework.web.servlet.mvc.method.annotation.StreamingResponseBody> publicLiveImage(@PathVariable String token,
            @RequestParam(required=false) String password, @RequestParam(required=false) Long nodeId) throws java.io.IOException {
        var access=service.publicLiveAccess(token,password,nodeId);
        Authentication grant=new org.springframework.security.authentication.UsernamePasswordAuthenticationToken((UserIdPrincipal)()->access.user(),null,List.of());
        return liveController.imagePreview(grant,access.space(),access.node(),access.version());
    }

    @PostMapping("/public/shares/{token}/live-photo/download-ticket")
    public R<java.util.Map<String,String>> publicLiveDownloadTicket(@PathVariable String token,
            @RequestParam(required=false) String password, @RequestParam(required=false) Long nodeId) {
        var access=service.publicLiveAccess(token,password,nodeId);
        // Claim one download for the complete pair, not one count per internal track.
        service.publicContent(token,password,nodeId,true);
        String ticket=jwt.createMediaStreamTicket(access.user(),access.space(),access.node(),access.version(),"LIVE_PHOTO_ORIGINALS",600);
        return R.ok(java.util.Map.of("ticket",ticket));
    }

    @GetMapping("/public/live-photo/part")
    public ResponseEntity<org.springframework.web.servlet.mvc.method.annotation.StreamingResponseBody> publicLiveOriginal(
            @RequestParam String ticket,@RequestParam String kind) throws java.io.IOException {
        com.wanyue.cloud.modules.auth.support.JwtTokenProvider.MediaStreamTicket access;
        try {
            access=jwt.verifyMediaStreamTicket(ticket);
            if (!"LIVE_PHOTO_ORIGINALS".equals(access.assetType()) || !List.of("photo","video").contains(kind)) throw new IllegalArgumentException();
        } catch (io.jsonwebtoken.JwtException | IllegalArgumentException error) {
            throw new BizException(HttpStatus.UNAUTHORIZED,401,"实况下载授权已过期，请重新下载");
        }
        Authentication grant=new org.springframework.security.authentication.UsernamePasswordAuthenticationToken((UserIdPrincipal)()->access.userId(),null,List.of());
        return liveController.originalPart(grant,access.spaceId(),access.nodeId(),kind,access.versionId());
    }


    @PostMapping("/public/shares/{token}/save")
    public R<DriveModels.Node> saveToMyDrive(
            Authentication auth,
            @PathVariable String token,
            @RequestHeader(value = "X-Share-Password", required = false) String passwordHeader,
            @Valid @RequestBody SavePublicShareInput input) {
        if (auth == null || !(auth.getPrincipal() instanceof UserIdPrincipal principal)) {
            throw new BizException(HttpStatus.UNAUTHORIZED, 401, "请先登录后再转存到网盘");
        }
        return R.ok(service.saveToMyDrive(principal.userId(), token, passwordHeader, input));
    }

    private static MediaType resolveMediaType(String rawMime, String filename) {
        if (rawMime != null && !rawMime.isBlank()) {
            try {
                return MediaType.parseMediaType(rawMime.strip());
            } catch (InvalidMediaTypeException ignored) { /* fallback by filename */ }
        }
        return MediaTypeFactory.getMediaType(filename).orElse(MediaType.APPLICATION_OCTET_STREAM);
    }
}
