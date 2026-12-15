package com.wanyue.cloud.modules.drive.personal;

import com.baomidou.mybatisplus.core.toolkit.IdWorker;
import com.wanyue.cloud.modules.auth.support.JwtTokenProvider;
import com.wanyue.cloud.modules.drive.DriveModels;
import com.wanyue.cloud.modules.drive.DriveService;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.boot.webmvc.test.autoconfigure.AutoConfigureMockMvc;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.mock.web.MockMultipartFile;
import org.springframework.security.crypto.password.PasswordEncoder;
import org.springframework.test.context.bean.override.mockito.MockitoBean;
import org.springframework.test.web.servlet.MockMvc;
import org.springframework.transaction.annotation.Transactional;

import java.nio.charset.StandardCharsets;

import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.*;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.*;

@SpringBootTest
@AutoConfigureMockMvc
@Transactional
class PrivateBatchPersonalTest {
    @MockitoBean com.wanyue.cloud.common.config.RedisStartupCheck redisStartupCheck;
    @Autowired MockMvc mvc;
    @Autowired JdbcTemplate db;
    @Autowired JwtTokenProvider jwt;
    @Autowired DriveService drive;
    @Autowired PasswordEncoder passwordEncoder;

    long alice;
    long personalSpace;
    String token;

    @BeforeEach
    void setup() {
        alice = IdWorker.getId();
        db.update("INSERT INTO sys_user(id,display_name,status) VALUES (?,'Alice',1)", alice);
        db.update("INSERT INTO auth_user_security(id,user_id) VALUES (?,?)", IdWorker.getId(), alice);
        db.update("INSERT INTO auth_password_credential(id,user_id,password_hash) VALUES (?,?,?)",
                IdWorker.getId(), alice, passwordEncoder.encode("Login#2026"));
        db.update("INSERT INTO vault_password_credential(user_id,password_hash) VALUES (?,?)",
                alice, passwordEncoder.encode("Vault#2026"));
        personalSpace = Long.parseLong(drive.createSpace(alice, new DriveModels.SpaceInput("常规空间", "", "#2563eb", 0L)));
        token = jwt.createAccessToken(alice, 0);
    }

    @Test
    void privateSpaceEnforcesUnlockBlocksSearchAndLocksImmediately() throws Exception {
        String privateSpaceId = drive.createSpace(alice, new DriveModels.SpaceInput("私密保险箱", "", "#ef4444", 1L, "", "PRIVATE"));

        // Locked by default -> 423
        mvc.perform(get("/api/v1/spaces/" + privateSpaceId + "/nodes").header("Authorization", "Bearer " + token))
                .andExpect(status().isLocked());

        // Wrong password -> 403
        mvc.perform(post("/api/v1/spaces/" + privateSpaceId + "/private/unlock")
                        .header("Authorization", "Bearer " + token)
                        .contentType("application/json")
                        .content("{\"password\":\"bad\",\"idleMinutes\":10}"))
                .andExpect(status().isForbidden());

        // Right password -> returns short-lived token
        String unlockJson = mvc.perform(post("/api/v1/spaces/" + privateSpaceId + "/private/unlock")
                        .header("Authorization", "Bearer " + token)
                        .contentType("application/json")
                        .content("{\"password\":\"Vault#2026\",\"idleMinutes\":10}"))
                .andExpect(status().isOk())
                .andReturn().getResponse().getContentAsString();
        String pToken = new tools.jackson.databind.json.JsonMapper().readTree(unlockJson).get("data").get("privateToken").asString();

        // With private token -> upload and read succeed
        var secret = new MockMultipartFile("file", "vault-key.txt", "text/plain", "VaultSecretToken999".getBytes(StandardCharsets.UTF_8));
        mvc.perform(multipart("/api/v1/spaces/" + privateSpaceId + "/files").file(secret)
                        .header("Authorization", "Bearer " + token)
                        .header("X-Private-Token", pToken))
                .andExpect(status().isOk());

        // Global search MUST NEVER leak private space files
        mvc.perform(get("/api/v1/search").param("query", "vault-key").header("Authorization", "Bearer " + token))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.data.items.length()").value(0));

        // Lock -> subsequent request returns 423 again
        mvc.perform(post("/api/v1/spaces/" + privateSpaceId + "/private/lock").header("Authorization", "Bearer " + token))
                .andExpect(status().isOk());
        mvc.perform(get("/api/v1/spaces/" + privateSpaceId + "/nodes")
                        .header("Authorization", "Bearer " + token)
                        .header("X-Private-Token", pToken))
                .andExpect(status().isLocked());
    }

    @Test
    void vaultUnlockTogglesSpacePrivacyAndManagesPrivateItems() throws Exception {
        var json = new tools.jackson.databind.json.JsonMapper();
        // 未解锁时私密设置不可访问
        mvc.perform(get("/api/v1/me/private/overview").header("Authorization", "Bearer " + token))
                .andExpect(status().isLocked());
        mvc.perform(post("/api/v1/me/private/unlock").header("Authorization", "Bearer " + token)
                        .contentType("application/json").content("{\"password\":\"bad\",\"idleMinutes\":10}"))
                .andExpect(status().isForbidden());
        String unlock = mvc.perform(post("/api/v1/me/private/unlock").header("Authorization", "Bearer " + token)
                        .contentType("application/json").content("{\"password\":\"Vault#2026\",\"idleMinutes\":10}"))
                .andExpect(status().isOk()).andReturn().getResponse().getContentAsString();
        String vault = json.readTree(unlock).get("data").get("privateToken").asString();

        // 单独设置私密文件：主列表与搜索均不可见，私密设置中可见
        var f = new MockMultipartFile("file", "diary-secret.txt", "text/plain", "DiaryBody".getBytes(StandardCharsets.UTF_8));
        String up = mvc.perform(multipart("/api/v1/spaces/" + personalSpace + "/files").file(f).header("Authorization", "Bearer " + token))
                .andExpect(status().isOk()).andReturn().getResponse().getContentAsString();
        String fileId = json.readTree(up).get("data").get("id").asString();
        mvc.perform(put("/api/v1/spaces/" + personalSpace + "/nodes/" + fileId + "/hidden").param("enabled", "true")
                        .header("Authorization", "Bearer " + token))
                .andExpect(status().isOk());
        mvc.perform(get("/api/v1/spaces/" + personalSpace + "/nodes").header("Authorization", "Bearer " + token))
                .andExpect(status().isOk()).andExpect(jsonPath("$.data.total").value(0));
        mvc.perform(get("/api/v1/me/private/overview").header("Authorization", "Bearer " + token).header("X-Private-Token", vault))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.data.items.length()").value(1))
                .andExpect(jsonPath("$.data.items[0].id").value(fileId))
                .andExpect(jsonPath("$.data.spaces[0].privateEnabled").value(false));

        // 取消私密必须持有私密设置授权
        mvc.perform(put("/api/v1/spaces/" + personalSpace + "/nodes/" + fileId + "/hidden").param("enabled", "false")
                        .header("Authorization", "Bearer " + token))
                .andExpect(status().isLocked());

        // 单独开启空间私密：无授权访问返回 423，持全局授权可访问
        mvc.perform(put("/api/v1/me/private/spaces/" + personalSpace).param("enabled", "true")
                        .header("Authorization", "Bearer " + token).header("X-Private-Token", vault))
                .andExpect(status().isOk());
        mvc.perform(get("/api/v1/spaces/" + personalSpace + "/nodes").header("Authorization", "Bearer " + token))
                .andExpect(status().isLocked());
        mvc.perform(get("/api/v1/spaces/" + personalSpace + "/nodes").header("Authorization", "Bearer " + token).header("X-Private-Token", vault))
                .andExpect(status().isOk());
        mvc.perform(put("/api/v1/spaces/" + personalSpace + "/nodes/" + fileId + "/hidden").param("enabled", "false")
                        .header("Authorization", "Bearer " + token).header("X-Private-Token", vault))
                .andExpect(status().isOk());
        mvc.perform(put("/api/v1/me/private/spaces/" + personalSpace).param("enabled", "false")
                        .header("Authorization", "Bearer " + token).header("X-Private-Token", vault))
                .andExpect(status().isOk());
        mvc.perform(get("/api/v1/spaces/" + personalSpace + "/nodes").header("Authorization", "Bearer " + token))
                .andExpect(status().isOk()).andExpect(jsonPath("$.data.total").value(1));

        // 一键锁定后授权失效
        mvc.perform(post("/api/v1/me/private/lock").header("Authorization", "Bearer " + token))
                .andExpect(status().isOk());
        mvc.perform(get("/api/v1/me/private/overview").header("Authorization", "Bearer " + token).header("X-Private-Token", vault))
                .andExpect(status().isLocked());
    }

    @Test
    void favoritesOnlyReturnsExplicitlyStarredNodes() throws Exception {
        var json = new tools.jackson.databind.json.JsonMapper();
        String created = mvc.perform(post("/api/v1/spaces/" + personalSpace + "/folders")
                        .header("Authorization", "Bearer " + token).contentType("application/json")
                        .content("{\"name\":\"新建文件夹\",\"parentId\":0}"))
                .andExpect(status().isOk()).andReturn().getResponse().getContentAsString();
        String id = json.readTree(created).get("data").get("id").asString();
        String nodes = "/api/v1/spaces/" + personalSpace + "/nodes";
        mvc.perform(get(nodes).param("favorites", "true").header("Authorization", "Bearer " + token))
                .andExpect(status().isOk()).andExpect(jsonPath("$.data.total").value(0));
        mvc.perform(put(nodes + "/" + id + "/favorite").param("enabled", "true").header("Authorization", "Bearer " + token))
                .andExpect(status().isOk());
        mvc.perform(get(nodes).param("favorites", "true").header("Authorization", "Bearer " + token))
                .andExpect(status().isOk()).andExpect(jsonPath("$.data.total").value(1));
        mvc.perform(put(nodes + "/" + id + "/favorite").param("enabled", "false").header("Authorization", "Bearer " + token))
                .andExpect(status().isOk());
        mvc.perform(get(nodes).param("favorites", "true").header("Authorization", "Bearer " + token))
                .andExpect(status().isOk()).andExpect(jsonPath("$.data.total").value(0));
    }

    @Test
    void copyingPrivateFolderAsHiddenProtectsTheEntireSubtree() throws Exception {
        var json = new tools.jackson.databind.json.JsonMapper();
        String privateSpace = drive.createSpace(alice, new DriveModels.SpaceInput("私密", "", "#ef4444", 1L, "", "PRIVATE"));
        String unlock = mvc.perform(post("/api/v1/me/private/unlock").header("Authorization", "Bearer " + token)
                        .contentType("application/json").content("{\"password\":\"Vault#2026\",\"idleMinutes\":10}"))
                .andExpect(status().isOk()).andReturn().getResponse().getContentAsString();
        String vault = json.readTree(unlock).get("data").get("privateToken").asString();
        String folders = "/api/v1/spaces/" + privateSpace + "/folders";
        String folderJson = mvc.perform(post(folders).header("Authorization", "Bearer " + token).header("X-Private-Token", vault)
                        .contentType("application/json").content("{\"name\":\"private-folder\",\"parentId\":0}"))
                .andExpect(status().isOk()).andReturn().getResponse().getContentAsString();
        var folder = json.readTree(folderJson).get("data");
        String id = folder.get("id").asString();
        long revision = folder.get("revision").asLong();
        mvc.perform(post(folders).header("Authorization", "Bearer " + token).header("X-Private-Token", vault)
                        .contentType("application/json").content("{\"name\":\"child\",\"parentId\":\"" + id + "\"}"))
                .andExpect(status().isOk());
        String transfer = "/api/v1/spaces/" + privateSpace + "/nodes/" + id + "/transfer";
        String body = "{\"targetSpaceId\":\"" + personalSpace + "\",\"targetParentId\":0,\"mode\":\"COPY\",\"revision\":" + revision;
        mvc.perform(post(transfer).header("Authorization", "Bearer " + token).header("X-Private-Token", vault)
                        .contentType("application/json").content(body + "}"))
                .andExpect(status().isConflict());
        String copied = mvc.perform(post(transfer).header("Authorization", "Bearer " + token).header("X-Private-Token", vault)
                        .contentType("application/json").content(body + ",\"privacyMode\":\"HIDDEN\"}"))
                .andExpect(status().isOk()).andExpect(jsonPath("$.data.hidden").value(true))
                .andReturn().getResponse().getContentAsString();
        String copyId = json.readTree(copied).get("data").get("id").asString();
        String nodes = "/api/v1/spaces/" + personalSpace + "/nodes";
        mvc.perform(get(nodes).header("Authorization", "Bearer " + token))
                .andExpect(status().isOk()).andExpect(jsonPath("$.data.total").value(0));
        mvc.perform(get(nodes).param("hidden", "true").header("Authorization", "Bearer " + token))
                .andExpect(status().isLocked());
        mvc.perform(get(nodes).param("parentId", copyId).param("hidden", "true")
                        .header("Authorization", "Bearer " + token).header("X-Private-Token", vault))
                .andExpect(status().isOk()).andExpect(jsonPath("$.data.items[0].hidden").value(true));
        mvc.perform(get("/api/v1/spaces/" + privateSpace + "/nodes").header("Authorization", "Bearer " + token).header("X-Private-Token", vault))
                .andExpect(status().isOk()).andExpect(jsonPath("$.data.items[0].id").value(id)).andExpect(jsonPath("$.data.items[0].hidden").value(false));
    }

    @Test
    void hiddenFilesBatchZipPreferencesAndRecentAccessWork() throws Exception {
        var f1 = new MockMultipartFile("file", "a.txt", "text/plain", "AAA".getBytes(StandardCharsets.UTF_8));
        var f2 = new MockMultipartFile("file", "b.txt", "text/plain", "BBB".getBytes(StandardCharsets.UTF_8));
        String j1 = mvc.perform(multipart("/api/v1/spaces/" + personalSpace + "/files").file(f1).header("Authorization", "Bearer " + token))
                .andExpect(status().isOk()).andReturn().getResponse().getContentAsString();
        String j2 = mvc.perform(multipart("/api/v1/spaces/" + personalSpace + "/files").file(f2).header("Authorization", "Bearer " + token))
                .andExpect(status().isOk()).andReturn().getResponse().getContentAsString();
        String id1 = new tools.jackson.databind.json.JsonMapper().readTree(j1).get("data").get("id").asString();
        String id2 = new tools.jackson.databind.json.JsonMapper().readTree(j2).get("data").get("id").asString();

        // Record recent access & verify list
        mvc.perform(post("/api/v1/spaces/" + personalSpace + "/nodes/" + id1 + "/access").header("Authorization", "Bearer " + token))
                .andExpect(status().isOk());
        mvc.perform(get("/api/v1/recent").header("Authorization", "Bearer " + token))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.data[0].id").value(id1));

        // Hide f1 -> cannot share or pin, and disappears from recent
        mvc.perform(put("/api/v1/spaces/" + personalSpace + "/nodes/" + id1 + "/hidden").param("enabled", "true")
                        .header("Authorization", "Bearer " + token))
                .andExpect(status().isOk());
        mvc.perform(put("/api/v1/spaces/" + personalSpace + "/nodes/" + id1 + "/pin").param("enabled", "true")
                        .header("Authorization", "Bearer " + token))
                .andExpect(status().isLocked());
        String unlocked = mvc.perform(post("/api/v1/me/private/unlock")
                        .header("Authorization", "Bearer " + token)
                        .contentType("application/json")
                        .content("{\"password\":\"Vault#2026\",\"idleMinutes\":10}"))
                .andExpect(status().isOk()).andReturn().getResponse().getContentAsString();
        String vault = new tools.jackson.databind.json.JsonMapper().readTree(unlocked).get("data").get("privateToken").asString();
        mvc.perform(put("/api/v1/spaces/" + personalSpace + "/nodes/" + id1 + "/pin").param("enabled", "true")
                        .header("Authorization", "Bearer " + token).header("X-Private-Token", vault))
                .andExpect(status().isConflict());
        mvc.perform(get("/api/v1/recent").header("Authorization", "Bearer " + token))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.data.length()").value(0));

        // Batch ZIP download for f2
        String zipJson = mvc.perform(post("/api/v1/spaces/" + personalSpace + "/batch/zip")
                        .header("Authorization", "Bearer " + token)
                        .contentType("application/json")
                        .content("{\"nodeIds\":[\"" + id2 + "\"]}"))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.data.status").value("COMPLETED"))
                .andReturn().getResponse().getContentAsString();
        String jobId = new tools.jackson.databind.json.JsonMapper().readTree(zipJson).get("data").get("id").asString();
        mvc.perform(get("/api/v1/batch/jobs/" + jobId + "/download").header("Authorization", "Bearer " + token))
                .andExpect(status().isOk());

        // User preferences persist
        mvc.perform(put("/api/v1/me/preferences").header("Authorization", "Bearer " + token)
                        .contentType("application/json")
                        .content("{\"theme\":\"dark\",\"density\":\"compact\",\"fileView\":\"grid\",\"fileSort\":\"updated\",\"defaultSpaceId\":\"" + personalSpace + "\"}"))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.data.fileView").value("grid"))
                .andExpect(jsonPath("$.data.defaultSpaceId").value(String.valueOf(personalSpace)));
    }

    @Test
    void biometricVaultRequiresPasswordEnrollmentAndValidCredential() throws Exception {
        var json = new tools.jackson.databind.json.JsonMapper();
        String device = java.util.UUID.randomUUID().toString();
        String endpoint = "/api/v1/me/private/biometric/";
        String auth = "Bearer " + token;
        String enroll = "{\"password\":\"Vault#2026\",\"deviceId\":\"" + device + "\",\"idleMinutes\":5}";
        mvc.perform(post(endpoint + "enroll").header("Authorization", auth).contentType("application/json")
                        .content(enroll.replace("Vault#2026", "wrong")))
                .andExpect(status().isForbidden());
        String data = mvc.perform(post(endpoint + "enroll").header("Authorization", auth).contentType("application/json").content(enroll))
                .andExpect(status().isOk()).andReturn().getResponse().getContentAsString();
        String credential = json.readTree(data).get("data").get("credential").asString();
        String firstToken = json.readTree(data).get("data").get("session").get("privateToken").asString();
        org.junit.jupiter.api.Assertions.assertNotEquals(credential, db.queryForObject("SELECT credential_hash FROM vault_biometric_credential WHERE user_id=? AND device_id=?", String.class, alice, device));
        mvc.perform(post("/api/v1/me/private/lock").header("Authorization", auth)).andExpect(status().isOk());
        mvc.perform(get("/api/v1/me/private/overview").header("Authorization", auth).header("X-Private-Token", firstToken)).andExpect(status().isLocked());
        String body = "{\"credential\":\"" + credential + "\",\"deviceId\":\"" + device + "\",\"idleMinutes\":5}";
        mvc.perform(post(endpoint + "unlock").header("Authorization", auth).contentType("application/json")
                        .content(body.replace(device, java.util.UUID.randomUUID().toString()))).andExpect(status().isForbidden());
        String unlocked = mvc.perform(post(endpoint + "unlock").header("Authorization", auth).contentType("application/json").content(body))
                .andExpect(status().isOk()).andReturn().getResponse().getContentAsString();
        String freshToken = json.readTree(unlocked).get("data").get("privateToken").asString();
        org.junit.jupiter.api.Assertions.assertNotEquals(firstToken, freshToken);
        mvc.perform(get("/api/v1/me/private/overview").header("Authorization", auth).header("X-Private-Token", freshToken)).andExpect(status().isOk());
        mvc.perform(post(endpoint + "revoke").header("Authorization", auth).contentType("application/json")
                        .content("{\"deviceId\":\"" + device + "\"}")).andExpect(status().isOk());
        mvc.perform(post(endpoint + "unlock").header("Authorization", auth).contentType("application/json").content(body)).andExpect(status().isForbidden());

        String second = mvc.perform(post(endpoint + "enroll").header("Authorization", auth).contentType("application/json").content(enroll))
                .andExpect(status().isOk()).andReturn().getResponse().getContentAsString();
        String nextCredential = json.readTree(second).get("data").get("credential").asString();
        db.update("UPDATE vault_password_credential SET password_hash=? WHERE user_id=?", passwordEncoder.encode("Changed#2026"), alice);
        mvc.perform(post(endpoint + "unlock").header("Authorization", auth).contentType("application/json")
                        .content(body.replace(credential, nextCredential))).andExpect(status().isForbidden());
    }

    @Test
    void vaultPasswordLifecycleLockoutAndResetWithLoginPassword() throws Exception {
        long bob = IdWorker.getId();
        db.update("INSERT INTO sys_user(id,display_name,status) VALUES (?,'Bob',1)", bob);
        db.update("INSERT INTO auth_user_security(id,user_id) VALUES (?,?)", IdWorker.getId(), bob);
        db.update("INSERT INTO auth_password_credential(id,user_id,password_hash) VALUES (?,?,?)",
                IdWorker.getId(), bob, passwordEncoder.encode("LoginPass#1"));
        String bobAuth = "Bearer " + jwt.createAccessToken(bob, 0);

        // 1. Initially unconfigured
        mvc.perform(get("/api/v1/me/private/password/status").header("Authorization", bobAuth))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.data.configured").value(false))
                .andExpect(jsonPath("$.data.locked").value(false));

        mvc.perform(post("/api/v1/me/private/unlock").header("Authorization", bobAuth)
                        .contentType("application/json").content("{\"password\":\"LoginPass#1\",\"idleMinutes\":10}"))
                .andExpect(status().isPreconditionRequired());

        // 2. Setup independent vault password
        mvc.perform(post("/api/v1/me/private/password/setup").header("Authorization", bobAuth)
                        .contentType("application/json").content("{\"password\":\"654321\"}"))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.data.configured").value(true));

        // 3. Login password does not unlock vault, and 5 failures trigger lockout
        for (int i = 1; i <= 4; i++) {
            mvc.perform(post("/api/v1/me/private/unlock").header("Authorization", bobAuth)
                            .contentType("application/json").content("{\"password\":\"LoginPass#1\",\"idleMinutes\":10}"))
                    .andExpect(status().isForbidden());
        }
        mvc.perform(post("/api/v1/me/private/unlock").header("Authorization", bobAuth)
                        .contentType("application/json").content("{\"password\":\"wrong5\",\"idleMinutes\":10}"))
                .andExpect(status().isTooManyRequests());

        mvc.perform(get("/api/v1/me/private/password/status").header("Authorization", bobAuth))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.data.locked").value(true))
                .andExpect(jsonPath("$.data.failedAttempts").value(5));

        // Even the right vault password is blocked while locked out
        mvc.perform(post("/api/v1/me/private/unlock").header("Authorization", bobAuth)
                        .contentType("application/json").content("{\"password\":\"654321\",\"idleMinutes\":10}"))
                .andExpect(status().isTooManyRequests());

        // 4. Reset vault password using login password clears lockout
        mvc.perform(post("/api/v1/me/private/password/reset").header("Authorization", bobAuth)
                        .contentType("application/json").content("{\"loginPassword\":\"wrong-login\",\"newPassword\":\"888888\"}"))
                .andExpect(status().isForbidden());

        mvc.perform(post("/api/v1/me/private/password/reset").header("Authorization", bobAuth)
                        .contentType("application/json").content("{\"loginPassword\":\"LoginPass#1\",\"newPassword\":\"888888\"}"))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.data.locked").value(false))
                .andExpect(jsonPath("$.data.failedAttempts").value(0));

        mvc.perform(post("/api/v1/me/private/unlock").header("Authorization", bobAuth)
                        .contentType("application/json").content("{\"password\":\"888888\",\"idleMinutes\":10}"))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.data.privateToken").isNotEmpty());

        // 5. Change vault password in settings
        mvc.perform(put("/api/v1/me/private/password").header("Authorization", bobAuth)
                        .contentType("application/json").content("{\"currentPassword\":\"888888\",\"newPassword\":\"999999\"}"))
                .andExpect(status().isOk());

        mvc.perform(post("/api/v1/me/private/unlock").header("Authorization", bobAuth)
                        .contentType("application/json").content("{\"password\":\"999999\",\"idleMinutes\":10}"))
                .andExpect(status().isOk());
    }
}
