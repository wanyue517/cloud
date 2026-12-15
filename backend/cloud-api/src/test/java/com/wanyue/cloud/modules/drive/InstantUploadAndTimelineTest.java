package com.wanyue.cloud.modules.drive;

import com.baomidou.mybatisplus.core.toolkit.IdWorker;
import com.wanyue.cloud.modules.auth.support.JwtTokenProvider;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.boot.webmvc.test.autoconfigure.AutoConfigureMockMvc;
import org.springframework.http.MediaType;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.mock.web.MockMultipartFile;
import org.springframework.test.context.bean.override.mockito.MockitoBean;
import org.springframework.test.web.servlet.MockMvc;
import org.springframework.transaction.annotation.Transactional;

import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.HexFormat;

import static org.hamcrest.Matchers.*;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.*;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.*;

@SpringBootTest
@AutoConfigureMockMvc
@Transactional
class InstantUploadAndTimelineTest {
    @MockitoBean com.wanyue.cloud.common.config.RedisStartupCheck redisStartupCheck;
    @Autowired MockMvc mvc;
    @Autowired JdbcTemplate db;
    @Autowired JwtTokenProvider jwt;
    @Autowired UploadService uploads;
    @Autowired DriveService drive;
    @Autowired com.wanyue.cloud.modules.drive.preview.MediaSourceMetadataService sources;
    @Autowired com.wanyue.cloud.modules.drive.preview.LivePhotoService livePhotos;

    @Test
    void mobileBackupContractHonorsScopeAndConditionalRead() throws Exception {
        String path = "/api/v1/media/backup/changes";
        String space = Long.toString(aliceSpaceId);
        String data = mvc.perform(get(path).header("Authorization","Bearer "+aliceToken).param("spaceId",space))
                .andExpect(status().isOk()).andExpect(jsonPath("$.data.snapshotVersion").value(2))
                .andExpect(jsonPath("$.data.unchanged").value(false)).andExpect(jsonPath("$.data.items").isArray())
                .andReturn().getResponse().getContentAsString();
        String revision = new tools.jackson.databind.json.JsonMapper().readTree(data).get("data").get("revision").asString();
        mvc.perform(get(path).header("Authorization","Bearer "+aliceToken).param("spaceId",space).param("revision",revision))
                .andExpect(status().isOk()).andExpect(jsonPath("$.data.unchanged").value(true))
                .andExpect(jsonPath("$.data.items").isEmpty());
        mvc.perform(get("/api/v1/media/backup/duplicates").header("Authorization","Bearer "+bobToken).param("spaceId",space))
                .andExpect(jsonPath("$.code").value(not(0)));
        String hash = "d".repeat(64);
        String proof = """
                {"spaceId":"%s","parentId":"0","kind":"IMAGE","sha256":"%s","size":80,
                 "assetId":"%s","deviceId":"phone","modifiedAtMs":123,"originalFilename":"photo.jpg"}
                """.formatted(space,hash,hash);
        mvc.perform(post("/api/v1/media/backup/reconcile").header("Authorization","Bearer "+aliceToken)
                        .contentType(MediaType.APPLICATION_JSON).content(proof))
                .andExpect(status().isOk()).andExpect(jsonPath("$.data.outcome").value("MISSING"));
    }

    @Test
    void bindingConsumesReservationAndBothTracksMustMatch() throws Exception {
        byte[] still = {1,2,3}, video = {4,5,6};
        String photoHash = HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(still));
        String movieHash = HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(video));
        var proof = new com.wanyue.cloud.modules.drive.preview.MediaSourceMetadataService.Proof(
                aliceSpaceId,0,"LIVE",photoHash,still.length,movieHash,(long)video.length,"phone",photoHash,
                1000L,"live.heic",java.util.UUID.randomUUID().toString());
        org.junit.jupiter.api.Assertions.assertEquals("RESERVED",sources.reconcile(aliceId,proof).outcome());
        var photo = drive.upload(aliceId,aliceSpaceId,0,"live.heic","image/heic",new java.io.ByteArrayInputStream(still),still.length,null,null,photoHash);
        var mov = drive.upload(aliceId,aliceSpaceId,0,"live.mov","video/quicktime",new java.io.ByteArrayInputStream(video),video.length,null,null,movieHash);
        livePhotos.pairBackup(aliceId,aliceSpaceId,Long.parseLong(photo.id()),Long.parseLong(photo.currentVersionId()),
                Long.parseLong(mov.id()),null,proof.ticket());
        org.junit.jupiter.api.Assertions.assertEquals(photo.id(),sources.reconcile(aliceId,proof).nodeId());
        org.junit.jupiter.api.Assertions.assertNull(drive.matchBackup(aliceSpaceId,0,photoHash,still.length,"IMAGE",null,null));
        org.junit.jupiter.api.Assertions.assertNull(drive.matchBackup(aliceSpaceId,0,photoHash,still.length,"LIVE",photoHash,(long)video.length));
        org.junit.jupiter.api.Assertions.assertTrue(sources.backupSnapshot(aliceId,aliceSpaceId,0,0,0,10).items().get(0).livePhotoComplete());
    }

    @Test
    void concurrentWinnerIsRecheckedWhenUploadCommits() throws Exception {
        byte[] bytes = "same bytes".getBytes(StandardCharsets.UTF_8);
        String hash = HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(bytes));
        var input = new DriveModels.UploadInput(aliceSpaceId,0,"pending.jpg",bytes.length,"image/jpeg",hash);
        long id = Long.parseLong(uploads.create(aliceId,input,java.util.UUID.randomUUID().toString(),"KEEP_BOTH",2).id());
        try {
            uploads.chunk(aliceId,id,0,new java.io.ByteArrayInputStream(bytes),bytes.length);
            uploads.requestCompletion(aliceId,id,hash,"KEEP_BOTH");
            var prepared = uploads.prepareCompletion(id,uploads.beginCompletion(aliceId,id));
            var winner = drive.upload(aliceId,aliceSpaceId,0,"winner.jpg","image/jpeg",new java.io.ByteArrayInputStream(bytes),bytes.length,null,null,hash);
            uploads.finishCompletion(aliceId,id,prepared);
            var result = uploads.status(aliceId,id,false);
            org.junit.jupiter.api.Assertions.assertEquals(winner.id(),result.fileId());
            org.junit.jupiter.api.Assertions.assertEquals("REUSED",result.backupOutcome());
            org.junit.jupiter.api.Assertions.assertTrue(sources.duplicates(aliceId,aliceSpaceId,0).isEmpty());
        } finally { uploads.cleanupCompletion(id,1); }
    }

    @Test
    void backupV2ReusesRenamesWithoutChangingLegacyCopies() throws Exception {
        byte[] bytes = "original-photo".getBytes(StandardCharsets.UTF_8);
        String hash = HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(bytes));
        var node = drive.upload(aliceId,aliceSpaceId,0,"a.jpg","image/jpeg",new java.io.ByteArrayInputStream(bytes),bytes.length,null,null,hash);
        var input = new DriveModels.UploadInput(aliceSpaceId,0,"b.jpg",bytes.length,"image/jpeg",hash);
        String request = java.util.UUID.randomUUID().toString();
        var hit = uploads.create(aliceId,input,request,"KEEP_BOTH",2);
        org.junit.jupiter.api.Assertions.assertEquals("REUSED",hit.backupOutcome());
        org.junit.jupiter.api.Assertions.assertEquals(node.id(),hit.fileId());
        org.junit.jupiter.api.Assertions.assertEquals(hit.id(),uploads.create(aliceId,input,request,"KEEP_BOTH",2).id());
        var page = sources.changes(aliceId,aliceSpaceId,0,0,0,50,null);
        org.junit.jupiter.api.Assertions.assertTrue(sources.changes(aliceId,aliceSpaceId,0,0,0,50,page.revision()).items().isEmpty());
        var proof = new com.wanyue.cloud.modules.drive.preview.MediaSourceMetadataService.Proof(
                aliceSpaceId,0,"IMAGE",hash,bytes.length,null,null,"device",hash,123L,"b.jpg",null);
        org.junit.jupiter.api.Assertions.assertEquals(node.id(),sources.reconcile(aliceId,proof).nodeId());
        sources.reconcile(aliceId,proof);
        var changed = sources.changes(aliceId,aliceSpaceId,0,0,0,50,page.revision());
        org.junit.jupiter.api.Assertions.assertFalse(changed.unchanged());
        org.junit.jupiter.api.Assertions.assertEquals(1L,changed.items().stream().filter(i -> hash.equals(i.assetId())).count());
        org.junit.jupiter.api.Assertions.assertTrue(sources.duplicates(aliceId,aliceSpaceId,0).isEmpty());
        uploads.create(aliceId,input,java.util.UUID.randomUUID().toString(),"KEEP_BOTH");
        org.junit.jupiter.api.Assertions.assertEquals(2,sources.duplicates(aliceId,aliceSpaceId,0).get(0).files().size());
    }

    @Test
    void liveReservationSerializesSamePairOnly() {
        var proof = new com.wanyue.cloud.modules.drive.preview.MediaSourceMetadataService.Proof(
                aliceSpaceId,0,"LIVE","a".repeat(64),10,"b".repeat(64),15L,"phone","c".repeat(64),123L,"a.jpg",java.util.UUID.randomUUID().toString());
        org.junit.jupiter.api.Assertions.assertEquals("RESERVED",sources.reconcile(aliceId,proof).outcome());
        org.junit.jupiter.api.Assertions.assertEquals("RESERVED",sources.reconcile(aliceId,proof).outcome());
        var other = new com.wanyue.cloud.modules.drive.preview.MediaSourceMetadataService.Proof(
                aliceSpaceId,0,"LIVE","a".repeat(64),10,"b".repeat(64),15L,"phone2","d".repeat(64),123L,"b.jpg",java.util.UUID.randomUUID().toString());
        org.junit.jupiter.api.Assertions.assertEquals("BUSY",sources.reconcile(aliceId,other).outcome());
    }

    long aliceId;
    long bobId;
    String aliceToken;
    String bobToken;
    long aliceSpaceId;
    long bobSpaceId;

    @BeforeEach
    void setup() throws Exception {
        aliceId = IdWorker.getId();
        bobId = IdWorker.getId();
        db.update("INSERT INTO sys_user(id,display_name,status) VALUES (?,'Alice',1)", aliceId);
        db.update("INSERT INTO auth_user_security(id,user_id) VALUES (?,?)", IdWorker.getId(), aliceId);
        db.update("INSERT INTO sys_user(id,display_name,status) VALUES (?,'Bob',1)", bobId);
        db.update("INSERT INTO auth_user_security(id,user_id) VALUES (?,?)", IdWorker.getId(), bobId);
        aliceToken = jwt.createAccessToken(aliceId, 0);
        bobToken = jwt.createAccessToken(bobId, 0);

        aliceSpaceId = createSpace(aliceToken, "AliceSpace", "PERSONAL");
        bobSpaceId = createSpace(bobToken, "BobSpace", "PERSONAL");
    }

    private long createSpace(String token, String name, String kind) throws Exception {
        String json = mvc.perform(post("/api/v1/spaces")
                        .header("Authorization", "Bearer " + token)
                        .contentType(MediaType.APPLICATION_JSON)
                        .content("{\"name\":\"" + name + "\",\"kind\":\"" + kind + "\"}"))
                .andExpect(status().isOk())
                .andReturn().getResponse().getContentAsString();
        return Long.parseLong(new tools.jackson.databind.json.JsonMapper().readTree(json).get("data").asString());
    }

    @Test
    void sha256InstantUploadIsStrictlyUserScoped() throws Exception {
        byte[] content = "Cloudlane M039 instant dedup payload".getBytes(StandardCharsets.UTF_8);
        String sha256 = HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(content));

        // 1. Alice uploads original file
        MockMultipartFile file = new MockMultipartFile("file", "origin.txt", "text/plain", content);
        mvc.perform(multipart("/api/v1/spaces/" + aliceSpaceId + "/files")
                        .file(file)
                        .param("parentId", "0")
                        .header("Authorization", "Bearer " + aliceToken))
                .andExpect(status().isOk());

        // 2. Alice initializes chunked upload with same SHA-256 -> instantHit = true, COMPLETED immediately!
        mvc.perform(post("/api/v1/uploads")
                        .header("Authorization", "Bearer " + aliceToken)
                        .contentType(MediaType.APPLICATION_JSON)
                        .content("{\"spaceId\":" + aliceSpaceId + ",\"parentId\":0,\"name\":\"copy-instant.txt\",\"size\":"
                                + content.length + ",\"mimeType\":\"text/plain\",\"expectedSha256\":\"" + sha256 + "\"}"))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.data.status").value("COMPLETED"))
                .andExpect(jsonPath("$.data.instantHit").value(true))
                .andExpect(jsonPath("$.data.fileId").isNotEmpty());

        // 3. Bob initializes chunked upload with same SHA-256 -> MUST NOT hit instant upload!
        mvc.perform(post("/api/v1/uploads")
                        .header("Authorization", "Bearer " + bobToken)
                        .contentType(MediaType.APPLICATION_JSON)
                        .content("{\"spaceId\":" + bobSpaceId + ",\"parentId\":0,\"name\":\"probe.txt\",\"size\":"
                                + content.length + ",\"mimeType\":\"text/plain\",\"expectedSha256\":\"" + sha256 + "\"}"))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.data.status").value("UPLOADING"))
                .andExpect(jsonPath("$.data.instantHit").value(false))
                .andExpect(jsonPath("$.data.fileId").doesNotExist());
    }

    @Test
    void backupConflictPoliciesReuseIdenticalContentSkipOrPreserveVersions() throws Exception {
        byte[] first = "first content".getBytes(StandardCharsets.UTF_8);
        byte[] second = "other content".getBytes(StandardCharsets.UTF_8);
        String hash1 = HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(first));
        String hash2 = HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(second));
        var original = drive.upload(aliceId, aliceSpaceId, 0, "photo.jpg", "image/jpeg", new java.io.ByteArrayInputStream(first), first.length, null, null, hash1);
        drive.upload(aliceId, aliceSpaceId, 0, "source.jpg", "image/jpeg", new java.io.ByteArrayInputStream(second), second.length, null, null, hash2);
        var same = uploads.create(aliceId, new DriveModels.UploadInput(aliceSpaceId, 0, "photo.jpg", first.length, "image/jpeg", hash1), java.util.UUID.randomUUID().toString(), "KEEP_BOTH");
        org.junit.jupiter.api.Assertions.assertEquals(original.id(), same.fileId());
        var input = new DriveModels.UploadInput(aliceSpaceId, 0, "photo.jpg", second.length, "image/jpeg", hash2);
        String key = java.util.UUID.randomUUID().toString();
        var skip = uploads.create(aliceId, input, key, "SKIP");
        org.junit.jupiter.api.Assertions.assertEquals("SKIPPED", skip.status());
        org.junit.jupiter.api.Assertions.assertNull(skip.fileId());
        org.junit.jupiter.api.Assertions.assertEquals(skip.id(), uploads.create(aliceId, input, key, "SKIP").id());
        var kept = uploads.create(aliceId, input, java.util.UUID.randomUUID().toString(), "KEEP_BOTH");
        org.junit.jupiter.api.Assertions.assertEquals("COMPLETED", kept.status());
        org.junit.jupiter.api.Assertions.assertEquals("photo (1).jpg", drive.getNode(aliceSpaceId, Long.parseLong(kept.fileId()), false).name());
        var repeated = uploads.create(aliceId, input, java.util.UUID.randomUUID().toString(), "KEEP_BOTH");
        org.junit.jupiter.api.Assertions.assertEquals(kept.fileId(), repeated.fileId());
        var replace = uploads.create(aliceId, input, java.util.UUID.randomUUID().toString(), "REPLACE");
        long session = Long.parseLong(replace.id());
        uploads.chunk(aliceId, session, 0, new java.io.ByteArrayInputStream(second), second.length);
        try {
            uploads.requestCompletion(aliceId, session, hash2, "REPLACE");
            var row = uploads.beginCompletion(aliceId, session);
            var prepared = uploads.prepareCompletion(session, row);
            uploads.finishCompletion(aliceId, session, prepared);
            org.junit.jupiter.api.Assertions.assertEquals(original.id(), uploads.status(aliceId, session, false).fileId());
            org.junit.jupiter.api.Assertions.assertEquals(2L, db.queryForObject("SELECT COUNT(*) FROM file_version WHERE file_id=?", Long.class, Long.parseLong(original.id())));
        } finally { uploads.cleanupCompletion(session, replace.chunkCount()); }
        long folderId = IdWorker.getId();
        db.update("INSERT INTO file_node(id,space_id,parent_id,node_type,name,created_by) VALUES (?,?,0,'FOLDER','folder.jpg',?)", folderId, aliceSpaceId, aliceId);
        var folder = uploads.create(aliceId, new DriveModels.UploadInput(aliceSpaceId, 0, "folder.jpg", first.length, "image/jpeg", hash1), java.util.UUID.randomUUID().toString(), "REPLACE");
        // The original hash is now only in history, so an instant hit is not guaranteed.
        if (!"COMPLETED".equals(folder.status())) {
            org.junit.jupiter.api.Assertions.assertEquals("UPLOADING", folder.status());
            long folderSession = Long.parseLong(folder.id());
            uploads.chunk(aliceId, folderSession, 0, new java.io.ByteArrayInputStream(first), first.length);
            try {
                uploads.requestCompletion(aliceId, folderSession, hash1, "REPLACE");
                var folderRow = uploads.beginCompletion(aliceId, folderSession);
                var folderPrepared = uploads.prepareCompletion(folderSession, folderRow);
                uploads.finishCompletion(aliceId, folderSession, folderPrepared);
                folder = uploads.status(aliceId, folderSession, false);
            } finally { uploads.cleanupCompletion(folderSession, folder.chunkCount()); }
        }
        org.junit.jupiter.api.Assertions.assertEquals("COMPLETED", folder.status());
        org.junit.jupiter.api.Assertions.assertEquals("folder (1).jpg", drive.getNode(aliceSpaceId, Long.parseLong(folder.fileId()), false).name());
        org.junit.jupiter.api.Assertions.assertEquals("FOLDER", drive.getNode(aliceSpaceId, folderId, false).nodeType());
    }

    @Test
    void mediaTimelineExcludesPrivateHiddenNonMediaAndOtherUsers() throws Exception {
        byte[] dummyJpg = new byte[]{(byte) 0xFF, (byte) 0xD8, (byte) 0xFF, (byte) 0xD9};
        byte[] dummyMp4 = "0000ftypisom".getBytes(StandardCharsets.UTF_8);

        // Upload visible photo, video, non-media txt, and hidden photo to Alice's normal space
        mvc.perform(multipart("/api/v1/spaces/" + aliceSpaceId + "/files")
                        .file(new MockMultipartFile("file", "vacation.jpg", "image/jpeg", dummyJpg))
                        .param("parentId", "0")
                        .header("Authorization", "Bearer " + aliceToken))
                .andExpect(status().isOk());

        mvc.perform(multipart("/api/v1/spaces/" + aliceSpaceId + "/files")
                        .file(new MockMultipartFile("file", "clip.mp4", "video/mp4", dummyMp4))
                        .param("parentId", "0")
                        .header("Authorization", "Bearer " + aliceToken))
                .andExpect(status().isOk());

        mvc.perform(multipart("/api/v1/spaces/" + aliceSpaceId + "/files")
                        .file(new MockMultipartFile("file", "notes.txt", "text/plain", "hello".getBytes()))
                        .param("parentId", "0")
                        .header("Authorization", "Bearer " + aliceToken))
                .andExpect(status().isOk());

        String hiddenUpload = mvc.perform(multipart("/api/v1/spaces/" + aliceSpaceId + "/files")
                        .file(new MockMultipartFile("file", "secret.jpg", "image/jpeg", dummyJpg))
                        .param("parentId", "0")
                        .header("Authorization", "Bearer " + aliceToken))
                .andExpect(status().isOk())
                .andReturn().getResponse().getContentAsString();
        long hiddenId = Long.parseLong(new tools.jackson.databind.json.JsonMapper().readTree(hiddenUpload).get("data").get("id").asString());
        mvc.perform(put("/api/v1/spaces/" + aliceSpaceId + "/nodes/" + hiddenId + "/hidden")
                        .param("enabled", "true")
                        .header("Authorization", "Bearer " + aliceToken))
                .andExpect(status().isOk());

        // Bob uploads a photo to his own space
        mvc.perform(multipart("/api/v1/spaces/" + bobSpaceId + "/files")
                        .file(new MockMultipartFile("file", "bob-photo.jpg", "image/jpeg", dummyJpg))
                        .param("parentId", "0")
                        .header("Authorization", "Bearer " + bobToken))
                .andExpect(status().isOk());

        // Alice timeline must contain only vacation.jpg and clip.mp4 (total = 2)
        mvc.perform(get("/api/v1/media/timeline")
                        .header("Authorization", "Bearer " + aliceToken))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.data.total").value(2))
                .andExpect(jsonPath("$.data.items[*].name", containsInAnyOrder("vacation.jpg", "clip.mp4")))
                .andExpect(jsonPath("$.data.items[*].name", not(hasItem("notes.txt"))))
                .andExpect(jsonPath("$.data.items[*].name", not(hasItem("secret.jpg"))))
                .andExpect(jsonPath("$.data.items[*].name", not(hasItem("bob-photo.jpg"))));

        // IMAGE filter returns only vacation.jpg
        mvc.perform(get("/api/v1/media/timeline")
                        .param("mediaType", "IMAGE")
                        .header("Authorization", "Bearer " + aliceToken))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.data.total").value(1))
                .andExpect(jsonPath("$.data.items[0].name").value("vacation.jpg"));
    }

    @Test
    void timelineIncludesAllPagesAndKeepsNativeSourceScopedToUserAndVersion() throws Exception {
        byte[] bytes = new byte[]{(byte)255,(byte)216,(byte)255,(byte)217};
        String hash = HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(bytes));
        var photo = drive.upload(aliceId, aliceSpaceId, 0, "source.jpg", "image/jpeg", new java.io.ByteArrayInputStream(bytes), bytes.length, null, null, hash);
        var payload = new java.util.LinkedHashMap<String,Object>();
        payload.put("spaceId",Long.toString(aliceSpaceId)); payload.put("nodeId",photo.id()); payload.put("versionId",photo.currentVersionId());
        payload.put("sha256",hash); payload.put("platform","IOS"); payload.put("deviceId","test-phone"); payload.put("assetId","asset-one");
        payload.put("takenAtMs",java.time.Instant.parse("2005-05-18T07:30:00Z").toEpochMilli());
        payload.put("latitude",37.5); payload.put("longitude",-122.25); payload.put("favorite",true);
        payload.put("albums",java.util.List.of(java.util.Map.of("id","album-one","title","Travel")));
        var mapper = new tools.jackson.databind.json.JsonMapper();
        String body=mapper.writeValueAsString(payload);
        mvc.perform(post("/api/v1/media/source").header("Authorization","Bearer "+aliceToken).contentType(MediaType.APPLICATION_JSON).content(body)).andExpect(status().isOk());
        mvc.perform(post("/api/v1/media/source").header("Authorization","Bearer "+aliceToken).contentType(MediaType.APPLICATION_JSON).content(body)).andExpect(status().isOk());
        org.junit.jupiter.api.Assertions.assertEquals(1L,db.queryForObject("SELECT COUNT(*) FROM media_asset_source WHERE version_id=?",Long.class,Long.parseLong(photo.currentVersionId())));
        mvc.perform(post("/api/v1/media/source").header("Authorization","Bearer "+bobToken).contentType(MediaType.APPLICATION_JSON).content(body)).andExpect(status().is4xxClientError());
        mvc.perform(post("/api/v1/media/source").header("Authorization","Bearer "+aliceToken).contentType(MediaType.APPLICATION_JSON).content(body.replace(hash,"0".repeat(64)))).andExpect(status().isConflict());
        long blob=db.queryForObject("SELECT blob_id FROM file_version WHERE id=?",Long.class,Long.parseLong(photo.currentVersionId()));
        var nodes=new java.util.ArrayList<Object[]>();
        var versions=new java.util.ArrayList<Object[]>();
        for(int i=0;i<2005;i++) {
            long node=IdWorker.getId(),version=IdWorker.getId();
            nodes.add(new Object[]{node,aliceSpaceId,"photo-"+i+".jpg",version,aliceId});
            versions.add(new Object[]{version,node,blob,aliceId});
        }
        db.batchUpdate("INSERT INTO file_node(id,space_id,parent_id,node_type,name,current_version_id,created_by) VALUES (?,?,0,'FILE',?,?,?)",nodes);
        db.batchUpdate("INSERT INTO file_version(id,file_id,blob_id,version_number,mime_type,created_by) VALUES (?,?,?,1,'image/jpeg',?)",versions);
        mvc.perform(get("/api/v1/media/timeline").param("spaceId",Long.toString(aliceSpaceId)).param("page","11").param("pageSize","200")
                        .header("Authorization","Bearer "+aliceToken))
                .andExpect(status().isOk()).andExpect(jsonPath("$.data.total").value(2006))
                .andExpect(jsonPath("$.data.items.length()").value(6))
                .andExpect(jsonPath("$.data.items[5].id").value(photo.id()))
                .andExpect(jsonPath("$.data.items[5].takenAt").value("2005-05-18T07:30:00Z"))
                .andExpect(jsonPath("$.data.items[5].captureTimeSource").value("NATIVE"))
                .andExpect(jsonPath("$.data.items[5].uploadedAt").isNotEmpty());
    }

    @Test
    void favoritesFilterIncludesNestedFilesAndUnfavoriteStaysRemovedAfterReload() throws Exception {
        var folder = drive.folder(aliceId, aliceSpaceId, new DriveModels.NodeInput("folder",0));
        byte[] bytes = "favorite test".getBytes(StandardCharsets.UTF_8);
        var file = drive.upload(aliceId,aliceSpaceId,Long.parseLong(folder.id()),"nested.txt","text/plain",
                new java.io.ByteArrayInputStream(bytes),bytes.length,null,null);
        var other = drive.folder(aliceId,aliceSpaceId,new DriveModels.NodeInput("unstarred",0));
        String root = "/api/v1/spaces/"+aliceSpaceId+"/nodes";
        String auth = "Bearer "+aliceToken;
        for (String id:java.util.List.of(folder.id(),file.id())) {
            mvc.perform(put(root+"/"+id+"/favorite").param("enabled","true").header("Authorization",auth)).andExpect(status().isOk());
        }
        db.update("UPDATE file_node SET updated_at='2024-01-01 00:00:00' WHERE id=?",Long.parseLong(folder.id()));
        db.update("UPDATE file_node SET updated_at='2025-01-01 00:00:00' WHERE id=?",Long.parseLong(file.id()));
        mvc.perform(get(root).param("favorites","true").param("sort","updated").header("Authorization",auth))
                .andExpect(status().isOk()).andExpect(jsonPath("$.data.total").value(2))
                .andExpect(jsonPath("$.data.items[0].id").value(file.id()))
                .andExpect(jsonPath("$.data.items[*].id",not(hasItem(other.id()))));
        for(int i=0;i<2;i++) {
            mvc.perform(put(root+"/"+file.id()+"/favorite").param("enabled","false").header("Authorization",auth)).andExpect(status().isOk());
            mvc.perform(get(root).param("favorites","true").header("Authorization",auth))
                    .andExpect(status().isOk()).andExpect(jsonPath("$.data.total").value(1))
                    .andExpect(jsonPath("$.data.items[0].id").value(folder.id()));
        }
        org.junit.jupiter.api.Assertions.assertEquals(0L,db.queryForObject("SELECT COUNT(*) FROM file_favorite WHERE user_id=? AND file_id=?",Long.class,aliceId,Long.parseLong(file.id())));
        // Simulate old inconsistent data under a hidden ancestor.
        db.update("UPDATE file_node SET hidden=TRUE WHERE id=?",Long.parseLong(folder.id()));
        db.update("INSERT IGNORE INTO file_favorite(user_id,file_id) VALUES (?,?)",aliceId,Long.parseLong(file.id()));
        mvc.perform(get(root).param("favorites","true").header("Authorization",auth))
                .andExpect(status().isOk()).andExpect(jsonPath("$.data.total").value(0));
    }

    @Test
    void directorySortDirectionAndGlobalFavoritesAreConsistent() throws Exception {
        var older=drive.folder(aliceId,aliceSpaceId,new DriveModels.NodeInput("a",0));
        var newer=drive.folder(aliceId,aliceSpaceId,new DriveModels.NodeInput("z",0));
        db.update("UPDATE file_node SET updated_at='2024-01-01 00:00:00' WHERE id=?",Long.parseLong(older.id()));
        db.update("UPDATE file_node SET updated_at='2025-01-01 00:00:00' WHERE id=?",Long.parseLong(newer.id()));
        String auth="Bearer "+aliceToken, root="/api/v1/spaces/"+aliceSpaceId+"/nodes";
        mvc.perform(get(root).param("sort","updatedAt").param("order","desc").header("Authorization",auth))
            .andExpect(status().isOk()).andExpect(jsonPath("$.data.items[0].id").value(newer.id()));
        mvc.perform(get(root).param("sort","name").param("order","desc").header("Authorization",auth))
            .andExpect(status().isOk()).andExpect(jsonPath("$.data.items[0].id").value(newer.id()));
        mvc.perform(get(root).param("sort","updatedAt").param("order","asc").header("Authorization",auth))
            .andExpect(status().isOk()).andExpect(jsonPath("$.data.items[0].id").value(older.id()));
        long second=Long.parseLong(drive.createSpace(aliceId,new DriveModels.SpaceInput("second","","#123456",0L)));
        var other=drive.folder(aliceId,second,new DriveModels.NodeInput("other",0));
        drive.favorite(aliceId,aliceSpaceId,Long.parseLong(older.id()),true);
        drive.favorite(aliceId,second,Long.parseLong(other.id()),true);
        mvc.perform(get("/api/v1/favorites").param("pageSize","1").header("Authorization",auth))
            .andExpect(status().isOk()).andExpect(jsonPath("$.data.total").value(2)).andExpect(jsonPath("$.data.items.length()").value(1));
        mvc.perform(get("/api/v1/favorites").header("Authorization","Bearer "+bobToken))
            .andExpect(status().isOk()).andExpect(jsonPath("$.data.total").value(0));
    }
}
