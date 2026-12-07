package com.wanyue.cloud.modules.drive;

import com.wanyue.cloud.modules.ops.SystemPolicyService;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;

import java.util.LinkedHashMap;
import java.util.Map;

@Service
public class PublicSiteService {
    private final SystemPolicyService policy;
    private final JdbcTemplate db;

    public PublicSiteService(SystemPolicyService policy, JdbcTemplate db) {
        this.policy = policy;
        this.db = db;
    }

    public Map<String, Object> siteConfig() {
        var oauthProviders = db.queryForList(
                "SELECT provider_code providerCode, display_name displayName "
                        + "FROM sys_oauth_provider WHERE enabled=1 ORDER BY provider_code");
        Map<String, Object> data = new LinkedHashMap<>();
        data.put("siteName", policy.getString("site_name", "挽月云盘"));
        data.put("siteDescription", policy.getString("site_description", "个人云端工作台"));
        data.put("siteLogoUrl", policy.getString("site_logo_url", ""));
        data.put("siteAnnouncement", policy.getString("site_announcement", ""));
        data.put("allowRegister", policy.allowRegister());
        data.put("requireEmailVerify", policy.requireEmailVerify());
        data.put("allowPasswordLogin", policy.allowPasswordLogin());
        data.put("uploadChunkSizeMb", policy.uploadChunkSizeMb());
        data.put("uploadMaxFileMb", policy.uploadMaxFileMb());
        data.put("clientUploadConcurrency", policy.clientUploadConcurrency());
        data.put("clientDownloadConcurrency", policy.clientDownloadConcurrency());
        data.put("oauthProviders", oauthProviders);
        return data;
    }
}
