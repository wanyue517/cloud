package com.wanyue.cloud.modules.drive;

import com.wanyue.cloud.common.exception.BizException;
import com.wanyue.cloud.common.result.R;
import com.wanyue.cloud.common.security.SecurityContextUtil;
import com.wanyue.cloud.modules.auth.service.WebSessionService;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpServletResponse;
import jakarta.validation.Valid;
import jakarta.validation.constraints.NotBlank;
import jakarta.validation.constraints.Size;
import org.springframework.http.HttpHeaders;
import org.springframework.http.HttpStatus;
import org.springframework.http.ResponseCookie;
import org.springframework.security.core.Authentication;
import org.springframework.web.bind.annotation.*;

import java.time.Duration;
import java.util.List;
import java.util.Map;

@RestController
@RequestMapping("/api/v1")
public class AccountController {
    private final WebSessionService sessions;
    private final AccountService accountService;

    public AccountController(WebSessionService sessions, AccountService accountService) {
        this.sessions = sessions;
        this.accountService = accountService;
    }

    public static void cookie(HttpServletResponse response, String token, boolean secure) {
        response.addHeader(HttpHeaders.SET_COOKIE, ResponseCookie.from("cloudlane.refresh", token).httpOnly(true).secure(secure).sameSite("Strict")
                .path("/api/v1/auth").maxAge(token.isEmpty() ? Duration.ZERO : Duration.ofDays(30)).build().toString());
    }

    @PostMapping("/auth/refresh")
    public R<Map<String, Object>> refresh(
            @CookieValue(name = "cloudlane.refresh", required = false) String cookieToken,
            @RequestHeader(name = "X-Refresh-Token", required = false) String headerToken,
            @RequestHeader(name = "X-Client-Type", required = false) String clientType,
            @RequestHeader(name = "X-Requested-With", required = false) String requestedWith,
            @RequestBody(required = false) Map<String, Object> body,
            HttpServletRequest request,
            HttpServletResponse response) {
        if (!"Cloudlane".equals(requestedWith)) throw new BizException(HttpStatus.FORBIDDEN, 403, "请求来源无效");
        boolean mobileApp = WebSessionService.isMobileAppClient(clientType);
        String bodyToken = body != null && body.get("refreshToken") instanceof String s ? s : null;
        // Never allow a forged X-Client-Type: IOS/ANDROID header to read the browser's HttpOnly cookie
        // and exfiltrate the rotated refresh token in plaintext JSON.
        String effectiveToken = mobileApp
                ? firstNonBlank(headerToken, bodyToken)
                : firstNonBlank(cookieToken, headerToken, bodyToken);
        var refreshed = sessions.refresh(effectiveToken);
        if (mobileApp && WebSessionService.isMobileAppClient(refreshed.clientType())) {
            return R.ok(Map.of(
                    "accessToken", refreshed.accessToken(),
                    "expiresIn", refreshed.expiresIn(),
                    "refreshToken", refreshed.refreshToken()));
        }
        if (refreshed.refreshToken() != null) {
            cookie(response, refreshed.refreshToken(), request.isSecure());
        }
        return R.ok(Map.of("accessToken", refreshed.accessToken(), "expiresIn", refreshed.expiresIn()));
    }

    @PostMapping("/auth/logout")
    public R<Void> logout(
            Authentication auth,
            @CookieValue(name = "cloudlane.refresh", required = false) String cookieToken,
            @RequestHeader(name = "X-Refresh-Token", required = false) String headerToken,
            HttpServletRequest request,
            HttpServletResponse response) {
        long uid = SecurityContextUtil.currentUserId(auth);
        String effectiveToken = firstNonBlank(headerToken, cookieToken);
        if (effectiveToken != null) {
            sessions.logoutCurrentDevice(uid, effectiveToken);
        } else {
            sessions.logout(uid);
        }
        cookie(response, "", request.isSecure());
        return R.ok();
    }

    @GetMapping("/auth/sessions")
    public R<List<WebSessionService.DeviceSession>> listSessions(
            Authentication auth,
            @CookieValue(name = "cloudlane.refresh", required = false) String cookieToken,
            @RequestHeader(name = "X-Refresh-Token", required = false) String headerToken) {
        String effectiveToken = firstNonBlank(cookieToken, headerToken);
        return R.ok(sessions.listActive(SecurityContextUtil.currentUserId(auth), effectiveToken));
    }

    private static String firstNonBlank(String... candidates) {
        for (String candidate : candidates) {
            if (candidate != null && !candidate.isBlank()) return candidate.trim();
        }
        return null;
    }

    @DeleteMapping("/auth/sessions/{id}")
    public R<Void> revokeSession(Authentication auth, @PathVariable long id) {
        sessions.revokeSession(SecurityContextUtil.currentUserId(auth), id);
        return R.ok();
    }

    @GetMapping("/me")
    public R<Map<String, Object>> me(Authentication auth) {
        long uid = SecurityContextUtil.currentUserId(auth);
        boolean isAdmin = auth.getAuthorities().stream().anyMatch(a -> a.getAuthority().equals("ROLE_SUPER_ADMIN"));
        return R.ok(accountService.getProfile(uid, isAdmin));
    }

    public record ProfileInput(
            @NotBlank @Size(max = 64) String displayName,
            @Size(max = 512) String avatarUrl) {}

    @PutMapping("/me")
    public R<Void> updateMe(Authentication auth, @Valid @RequestBody ProfileInput input) {
        accountService.updateProfile(SecurityContextUtil.currentUserId(auth), input.displayName(), input.avatarUrl());
        return R.ok();
    }

    public record VerifyPasswordInput(@NotBlank @Size(max = 128) String password) {}

    @PostMapping("/me/verify-password")
    public R<Boolean> verifyPassword(Authentication auth, @Valid @RequestBody VerifyPasswordInput input) {
        return R.ok(accountService.verifyPassword(SecurityContextUtil.currentUserId(auth), input.password()));
    }

    public record ChangePasswordInput(
            @NotBlank @Size(max = 128) String currentPassword,
            @NotBlank @Size(min = 8, max = 32) String newPassword) {}

    @PutMapping("/me/password")
    public R<Void> changePassword(Authentication auth, @Valid @RequestBody ChangePasswordInput input) {
        accountService.changePassword(SecurityContextUtil.currentUserId(auth), input.currentPassword(), input.newPassword());
        return R.ok();
    }
}
