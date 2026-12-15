package com.wanyue.cloud.common.security;

import com.wanyue.cloud.common.exception.BizException;
import org.springframework.security.core.Authentication;

/**
 * 统一从 Spring Security Authentication 中提取当前登录用户 ID。
 */
public final class SecurityContextUtil {
    private SecurityContextUtil() {}

    public static long currentUserId(Authentication auth) {
        if (auth == null || !(auth.getPrincipal() instanceof UserIdPrincipal principal)) {
            throw BizException.unauthorized("登录已失效，请重新登录");
        }
        return principal.userId();
    }
}
