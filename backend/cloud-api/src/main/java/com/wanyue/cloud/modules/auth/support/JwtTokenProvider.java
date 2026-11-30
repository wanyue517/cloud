package com.wanyue.cloud.modules.auth.support;

import io.jsonwebtoken.Jwts;
import io.jsonwebtoken.Claims;
import io.jsonwebtoken.io.AbstractDeserializer;
import java.io.Reader;
import io.jsonwebtoken.io.Decoders;
import io.jsonwebtoken.io.AbstractSerializer;
import io.jsonwebtoken.io.Serializer;
import io.jsonwebtoken.security.Keys;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.stereotype.Component;
import tools.jackson.databind.ObjectMapper;

import javax.crypto.SecretKey;
import java.io.OutputStream;
import java.io.IOException;
import java.time.Instant;
import java.util.Date;
import java.util.UUID;
import java.util.Map;

/** 负责签发访问令牌；不承担登录校验、会话保存或刷新令牌职责。 */
@Component
public class JwtTokenProvider {
    private final SecretKey signingKey;
    private final String issuer;
    private final long accessTokenTtlSeconds;
    private final Serializer<Map<String, ?>> serializer;
    private final ObjectMapper objectMapper;

    public JwtTokenProvider(@Value("${cloud.auth.jwt.secret}") String base64Secret,
                            @Value("${cloud.auth.jwt.issuer:cloudlane}") String issuer,
                            @Value("${cloud.auth.jwt.access-token-ttl-seconds:900}") long accessTokenTtlSeconds,
                            ObjectMapper objectMapper) {
        if (issuer == null || issuer.isBlank()) {
            throw new IllegalArgumentException("JWT签发者不能为空");
        }
        if (accessTokenTtlSeconds < 60 || accessTokenTtlSeconds > 3600) {
            throw new IllegalArgumentException("JWT访问令牌有效期必须在60到3600秒之间");
        }
        try {
            // 配置为Base64编码的随机密钥，解码后至少32字节；无效配置在启动时直接失败。
            this.signingKey = Keys.hmacShaKeyFor(Decoders.BASE64.decode(base64Secret));
        } catch (RuntimeException e) {
            // 不把密钥内容写入异常或日志。
            throw new IllegalArgumentException("JWT密钥无效，请配置Base64编码且解码后至少32字节的随机密钥");
        }
        this.issuer = issuer;
        this.objectMapper = objectMapper;
        this.accessTokenTtlSeconds = accessTokenTtlSeconds;
        // JJWT默认JSON扩展基于Jackson 2，这里通过其标准SPI复用项目已有的Jackson 3。
        this.serializer = new AbstractSerializer<>() {
            @Override
            protected void doSerialize(Map<String, ?> value, OutputStream output) throws IOException {
                output.write(objectMapper.writeValueAsBytes(value));
            }
        };
    }

    public String createAccessToken(Long userId, Integer sessionVersion) {
        if (userId == null || userId <= 0 || sessionVersion == null || sessionVersion < 0) {
            throw new IllegalArgumentException("JWT用户ID或会话版本无效");
        }
        Instant now = Instant.now();
        // JWT负载可以被读取，只放用户标识和鉴权版本，不放密码、密钥或个人资料。
        return Jwts.builder()
                .json(serializer)
                .issuer(issuer)
                .subject(userId.toString())
                .id(UUID.randomUUID().toString())
                .issuedAt(Date.from(now))
                .expiration(Date.from(now.plusSeconds(accessTokenTtlSeconds)))
                .claim("tokenType", "access")
                .claim("sessionVersion", sessionVersion)
                .signWith(signingKey, Jwts.SIG.HS256)
                .compact();
    }

    public long getAccessTokenTtlSeconds() {
        return accessTokenTtlSeconds;
    }

    public Claims verify(String token) {
        AbstractDeserializer<Map<String, ?>> deserializer = new AbstractDeserializer<>() {
            @Override
            @SuppressWarnings("unchecked")
            protected Map<String, ?> doDeserialize(Reader reader) {
                return objectMapper.readValue(reader, Map.class);
            }
        };
        Claims claims = Jwts.parser().json(deserializer).verifyWith(signingKey)
                .requireIssuer(issuer).require("tokenType", "access").build()
                .parseSignedClaims(token).getPayload();
        if (claims.getExpiration() == null || Long.parseLong(claims.getSubject()) <= 0
                || claims.get("sessionVersion", Integer.class) == null) {
            throw new IllegalArgumentException("无效访问令牌");
        }
        return claims;
    }

    public record MediaStreamTicket(long userId, long spaceId, long nodeId, long versionId, String assetType, Long privateSessionId) {
        public MediaStreamTicket(long userId, long spaceId, long nodeId, long versionId, String assetType) { this(userId, spaceId, nodeId, versionId, assetType, null); }
    }

    public String createMediaStreamTicket(long userId, long spaceId, long nodeId, long versionId, String assetType, long ttlSeconds) {
        return createMediaStreamTicket(userId, spaceId, nodeId, versionId, assetType, ttlSeconds, null);
    }

    public String createMediaStreamTicket(long userId, long spaceId, long nodeId, long versionId, String assetType, long ttlSeconds, Long privateSessionId) {
        if (userId <= 0 || spaceId <= 0 || nodeId <= 0 || versionId <= 0) {
            throw new IllegalArgumentException("媒体流票据参数无效");
        }
        long safeTtl = Math.max(60, Math.min(3600, ttlSeconds));
        String normalizedAsset = (assetType == null || assetType.isBlank()) ? "ORIGINAL" : assetType.trim().toUpperCase(java.util.Locale.ROOT);
        Instant now = Instant.now();
        return Jwts.builder()
                .json(serializer)
                .issuer(issuer)
                .subject(Long.toString(userId))
                .id(UUID.randomUUID().toString())
                .issuedAt(Date.from(now))
                .expiration(Date.from(now.plusSeconds(safeTtl)))
                .claim("tokenType", "media_stream")
                .claim("spaceId", spaceId)
                .claim("nodeId", nodeId)
                .claim("versionId", versionId)
                .claim("assetType", normalizedAsset)
                .claim("privateSessionId", privateSessionId)
                .signWith(signingKey, Jwts.SIG.HS256)
                .compact();
    }

    public MediaStreamTicket verifyMediaStreamTicket(String ticket) {
        if (ticket == null || ticket.isBlank()) {
            throw new IllegalArgumentException("缺少媒体流票据");
        }
        AbstractDeserializer<Map<String, ?>> deserializer = new AbstractDeserializer<>() {
            @Override
            @SuppressWarnings("unchecked")
            protected Map<String, ?> doDeserialize(Reader reader) {
                return objectMapper.readValue(reader, Map.class);
            }
        };
        Claims claims = Jwts.parser().json(deserializer).verifyWith(signingKey)
                .requireIssuer(issuer).require("tokenType", "media_stream").build()
                .parseSignedClaims(ticket).getPayload();
        if (claims.getExpiration() == null) {
            throw new IllegalArgumentException("无效媒体流票据");
        }
        long userId = Long.parseLong(claims.getSubject());
        Number spaceId = claims.get("spaceId", Number.class);
        Number nodeId = claims.get("nodeId", Number.class);
        Number versionId = claims.get("versionId", Number.class);
        String assetType = claims.get("assetType", String.class);
        if (userId <= 0 || spaceId == null || nodeId == null || versionId == null || assetType == null || assetType.isBlank()) {
            throw new IllegalArgumentException("媒体流票据字段不完整");
        }
        Number sessionId = claims.get("privateSessionId", Number.class);
        return new MediaStreamTicket(userId, spaceId.longValue(), nodeId.longValue(), versionId.longValue(), assetType, sessionId == null ? null : sessionId.longValue());
    }
}
