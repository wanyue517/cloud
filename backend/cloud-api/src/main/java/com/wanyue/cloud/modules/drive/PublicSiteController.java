package com.wanyue.cloud.modules.drive;

import com.wanyue.cloud.common.result.R;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RestController;

import java.util.Map;

@RestController
@RequestMapping("/api/v1/public")
public class PublicSiteController {
    private final PublicSiteService siteService;

    public PublicSiteController(PublicSiteService siteService) {
        this.siteService = siteService;
    }

    @GetMapping("/site-config")
    public R<Map<String, Object>> siteConfig() {
        return R.ok(siteService.siteConfig());
    }
}
