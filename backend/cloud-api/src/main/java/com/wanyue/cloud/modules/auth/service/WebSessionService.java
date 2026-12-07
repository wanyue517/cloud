package com.wanyue.cloud.modules.auth.service;

import com.baomidou.mybatisplus.core.toolkit.IdWorker;
import com.wanyue.cloud.common.exception.BizException;
import com.wanyue.cloud.modules.auth.support.JwtTokenProvider;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

import javax.crypto.Mac;
import javax.crypto.spec.SecretKeySpec;
import java.nio.charset.StandardCharsets;
import java.security.SecureRandom;
import java.util.*;

@Service
public class WebSessionService {
    private final JdbcTemplate db;
    private final JwtTokenProvider tokens;
    private final byte[] key;

    public WebSessionService(JdbcTemplate db, JwtTokenProvider tokens, @Value("${cloud.auth.jwt.secret}") String secret) {
        this.db = db;
        this.tokens = tokens;
        this.key = Base64.getDecoder().decode(secret);
    }

    public record SessionTokens(String accessToken, long expiresIn, String refreshToken, String clientType) {
        public SessionTokens(String accessToken, long expiresIn, String refreshToken) {
            this(accessToken, expiresIn, refreshToken, "WEB");
        }
    }

    public record DeviceSession(
            String id,
            String deviceName,
            String clientType,
            String ipAddress,
            String createdAt,
            String lastUsedAt,
            String expiresAt,
            boolean current) {}

    private String random() {
        byte[] value = new byte[32];
        new SecureRandom().nextBytes(value);
        return Base64.getUrlEncoder().withoutPadding().encodeToString(value);
    }

    private String hash(String token) {
        try {
            Mac mac = Mac.getInstance("HmacSHA256");
            mac.init(new SecretKeySpec(key, "HmacSHA256"));
            return HexFormat.of().formatHex(mac.doFinal(token.getBytes(StandardCharsets.UTF_8)));
        } catch (java.security.GeneralSecurityException e) {
            throw new IllegalStateException(e);
        }
    }

    private static final Set<String> ALLOWED_CLIENT_TYPES = Set.of("WEB", "MOBILE_H5", "IOS", "ANDROID");

    public static String normalizeClientType(String raw) {
        if (raw == null || raw.isBlank()) return "WEB";
        String upper = raw.trim().toUpperCase(Locale.ROOT);
        return ALLOWED_CLIENT_TYPES.contains(upper) ? upper : "WEB";
    }

    public static boolean isMobileAppClient(String clientType) {
        String normalized = normalizeClientType(clientType);
        return "IOS".equals(normalized) || "ANDROID".equals(normalized);
    }

    @Transactional
    public String start(long user) {
        return start(user, null, null, "WEB", null);
    }

    @Transactional
    public String start(long user, String userAgent, String ipAddress) {
        return start(user, userAgent, ipAddress, "WEB", null);
    }

    private static final int MOBILE_SLIDING_TTL_DAYS = 7;
    private static final int MOBILE_ROTATION_GRACE_SECONDS = 60;
    private static final int WEB_ROTATION_GRACE_SECONDS = 15;
    private static final int WEB_SESSION_TTL_DAYS = 30;

    @Transactional
    public String start(long user, String userAgent, String ipAddress, String clientType, String explicitDeviceName) {
        String refresh = random();
        int version = db.queryForObject("SELECT session_version FROM auth_user_security WHERE user_id=? AND deleted=0", Integer.class, user);
        String ua = userAgent == null ? null : userAgent.substring(0, Math.min(userAgent.length(), 512));
        String ip = ipAddress == null ? null : ipAddress.substring(0, Math.min(ipAddress.length(), 45));
        String normalizedClient = normalizeClientType(clientType);
        String deviceName = resolveDeviceName(explicitDeviceName, ua, normalizedClient);
        int ttlDays = isMobileAppClient(normalizedClient) ? MOBILE_SLIDING_TTL_DAYS : WEB_SESSION_TTL_DAYS;
        db.update(
                "INSERT INTO auth_session(id,user_id,refresh_token_hash,refresh_expires_at,device_name,client_type,user_agent,ip_address,last_used_at,session_version) "
                        + "VALUES (?,?,?,DATE_ADD(UTC_TIMESTAMP(3),INTERVAL ? DAY),?,?,?,?,UTC_TIMESTAMP(3),?)",
                IdWorker.getId(), user, hash(refresh), ttlDays, deviceName, normalizedClient, ua, ip, version);
        return refresh;
    }

    @Transactional
    public SessionTokens refresh(String refresh) {
        if (refresh == null || refresh.length() > 200) throw BizException.unauthorized("会话已失效");
        String tokenHash = hash(refresh);
        var sessions = db.queryForList(
                "SELECT s.id,s.user_id,s.session_version,s.client_type,s.refresh_token_hash FROM auth_session s JOIN sys_user u ON u.id=s.user_id JOIN auth_user_security sec ON sec.user_id=u.id "
                        + "WHERE (s.refresh_token_hash=? OR (s.prev_refresh_token_hash=? AND s.last_rotated_at IS NOT NULL "
                        + "AND s.last_rotated_at > DATE_SUB(UTC_TIMESTAMP(3), INTERVAL CASE WHEN s.client_type IN ('IOS','ANDROID') THEN ? ELSE ? END SECOND))) "
                        + "AND s.deleted=0 AND s.revoked_at IS NULL AND s.refresh_expires_at>UTC_TIMESTAMP(3) "
                        + "AND u.status=1 AND u.deleted=0 AND sec.deleted=0 AND sec.session_version=s.session_version FOR UPDATE",
                tokenHash, tokenHash, MOBILE_ROTATION_GRACE_SECONDS, WEB_ROTATION_GRACE_SECONDS);
        if (sessions.isEmpty()) throw BizException.unauthorized("会话已失效");
        var session = sessions.get(0);
        long user = ((Number) session.get("user_id")).longValue();
        int version = ((Number) session.get("session_version")).intValue();
        String clientType = session.get("client_type") == null ? "WEB" : String.valueOf(session.get("client_type"));
        boolean hitPrev = !tokenHash.equals(session.get("refresh_token_hash"));
        if (isMobileAppClient(clientType)) {
            String next = random();
            // Sliding 7-day inactivity window + 60s rotation grace window so mobile apps survive
            // dropped refresh responses or concurrent native-background vs WebView refresh races.
            db.update(
                    "UPDATE auth_session SET prev_refresh_token_hash=refresh_token_hash,refresh_token_hash=?,"
                            + "refresh_expires_at=DATE_ADD(UTC_TIMESTAMP(3),INTERVAL ? DAY),"
                            + "rotation_count=rotation_count+1,last_used_at=UTC_TIMESTAMP(3),last_rotated_at=UTC_TIMESTAMP(3) WHERE id=?",
                    hash(next), MOBILE_SLIDING_TTL_DAYS, session.get("id"));
            return new SessionTokens(tokens.createAccessToken(user, version), tokens.getAccessTokenTtlSeconds(), next, clientType);
        }
        if (hitPrev) {
            // Concurrent Web multi-tab 401 refresh hit the 15s grace window: issue a fresh access token
            // without rotating refresh_token_hash again so the winning tab's cookie stays valid.
            db.update("UPDATE auth_session SET last_used_at=UTC_TIMESTAMP(3) WHERE id=?", session.get("id"));
            return new SessionTokens(tokens.createAccessToken(user, version), tokens.getAccessTokenTtlSeconds(), null, clientType);
        }
        String next = random();
        // Keep a short 15s prev_refresh_token_hash grace window for Web multi-tab concurrent 401 refresh races.
        db.update(
                "UPDATE auth_session SET prev_refresh_token_hash=refresh_token_hash,refresh_token_hash=?,rotation_count=rotation_count+1,last_used_at=UTC_TIMESTAMP(3),last_rotated_at=UTC_TIMESTAMP(3) WHERE id=?",
                hash(next), session.get("id"));
        return new SessionTokens(tokens.createAccessToken(user, version), tokens.getAccessTokenTtlSeconds(), next, clientType);
    }

    public List<DeviceSession> listActive(long user, String currentRefreshToken) {
        String currentHash = (currentRefreshToken != null && !currentRefreshToken.isBlank() && currentRefreshToken.length() <= 200)
                ? hash(currentRefreshToken)
                : null;
        var rows = db.queryForList(
                "SELECT CAST(s.id AS CHAR) id, s.device_name deviceName, s.client_type clientType, s.ip_address ipAddress, "
                        + "s.created_at createdAt, s.last_used_at lastUsedAt, s.refresh_expires_at expiresAt, s.refresh_token_hash tokenHash "
                        + "FROM auth_session s JOIN auth_user_security sec ON sec.user_id=s.user_id "
                        + "WHERE s.user_id=? AND s.deleted=0 AND s.revoked_at IS NULL AND s.refresh_expires_at>UTC_TIMESTAMP(3) "
                        + "AND sec.deleted=0 AND sec.session_version=s.session_version "
                        + "ORDER BY COALESCE(s.last_used_at, s.created_at) DESC, s.id DESC",
                user);
        List<DeviceSession> result = new ArrayList<>(rows.size());
        for (var row : rows) {
            boolean isCurrent = currentHash != null && currentHash.equals(row.get("tokenHash"));
            String clientType = normalizeClientType(row.get("clientType") == null ? null : String.valueOf(row.get("clientType")));
            result.add(new DeviceSession(
                    String.valueOf(row.get("id")),
                    row.get("deviceName") == null || String.valueOf(row.get("deviceName")).isBlank()
                            ? defaultDeviceName(clientType)
                            : String.valueOf(row.get("deviceName")),
                    clientType,
                    row.get("ipAddress") == null ? "" : String.valueOf(row.get("ipAddress")),
                    formatTime(row.get("createdAt")),
                    formatTime(row.get("lastUsedAt")),
                    formatTime(row.get("expiresAt")),
                    isCurrent
            ));
        }
        return result;
    }

    @Transactional
    public void revokeSession(long user, long sessionId) {
        int updated = db.update(
                "UPDATE auth_session SET revoked_at=UTC_TIMESTAMP(3), revoke_reason='USER_REVOKE' "
                        + "WHERE id=? AND user_id=? AND deleted=0 AND revoked_at IS NULL",
                sessionId, user);
        if (updated != 1) {
            throw BizException.notFound("设备会话不存在或已失效");
        }
    }

    @Transactional
    public void logoutCurrentDevice(long user, String refreshToken) {
        if (refreshToken == null || refreshToken.isBlank()) {
            logout(user);
            return;
        }
        String hash = hash(refreshToken);
        db.update("UPDATE auth_session SET revoked_at=UTC_TIMESTAMP(3), revoke_reason='LOGOUT' "
                        + "WHERE user_id=? AND (refresh_token_hash=? OR prev_refresh_token_hash=?) AND revoked_at IS NULL",
                user, hash, hash);
    }

    @org.springframework.beans.factory.annotation.Autowired(required = false)
    private com.wanyue.cloud.modules.message.MessageEventHub messageEventHub;
    @org.springframework.beans.factory.annotation.Autowired(required = false)
    private com.wanyue.cloud.modules.drive.share.ShareEventHub shareEventHub;

    @Transactional
    public void logout(long user) {
        db.update("UPDATE auth_user_security SET session_version=session_version+1 WHERE user_id=? AND deleted=0", user);
        db.update("UPDATE auth_session SET revoked_at=UTC_TIMESTAMP(3),revoke_reason='LOGOUT' WHERE user_id=? AND revoked_at IS NULL", user);
        db.update("UPDATE private_space_session SET revoked_at=UTC_TIMESTAMP(3) WHERE user_id=? AND revoked_at IS NULL", user);
        if (messageEventHub != null) messageEventHub.closeUser(user);
        if (shareEventHub != null) shareEventHub.closeUser(user);
    }

    private static String resolveDeviceName(String explicitDeviceName, String ua, String clientType) {
        if (explicitDeviceName != null && !explicitDeviceName.isBlank()) {
            String clean = explicitDeviceName.replaceAll("[\\r\\n\\t]", " ").trim();
            if (!clean.isEmpty()) {
                return clean.substring(0, Math.min(clean.length(), 120));
            }
        }
        if (ua != null && !ua.isBlank()) {
            return deriveDeviceName(ua);
        }
        return defaultDeviceName(clientType);
    }

    private static String defaultDeviceName(String clientType) {
        return switch (normalizeClientType(clientType)) {
            case "IOS" -> "挽月云盘 iOS";
            case "ANDROID" -> "挽月云盘 Android";
            case "MOBILE_H5" -> "移动端浏览器";
            default -> "Web 浏览器";
        };
    }

    private static String deriveDeviceName(String ua) {
        if (ua == null || ua.isBlank()) return "Web 浏览器";
        String lower = ua.toLowerCase(Locale.ROOT);
        String browser = lower.contains("edg") ? "Edge"
                : lower.contains("chrome") ? "Chrome"
                : lower.contains("firefox") ? "Firefox"
                : lower.contains("safari") ? "Safari" : "浏览器";
        String os = lower.contains("windows") ? "Windows"
                : lower.contains("mac os") ? "macOS"
                : lower.contains("linux") ? "Linux"
                : lower.contains("android") ? "Android"
                : lower.contains("iphone") || lower.contains("ipad") ? "iOS" : "";
        return os.isEmpty() ? browser : os + " · " + browser;
    }

    private static String formatTime(Object value) {
        return value == null ? "" : value.toString();
    }
}
