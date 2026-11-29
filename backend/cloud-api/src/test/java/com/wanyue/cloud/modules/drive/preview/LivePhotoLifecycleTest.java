package com.wanyue.cloud.modules.drive.preview;

import com.baomidou.mybatisplus.core.toolkit.IdWorker;
import com.wanyue.cloud.common.exception.BizException;
import com.wanyue.cloud.modules.drive.*;
import com.wanyue.cloud.modules.drive.sharelink.*;
import org.junit.jupiter.api.*;
import org.junit.jupiter.api.condition.EnabledIfEnvironmentVariable;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.test.context.DynamicPropertyRegistry;
import org.springframework.test.context.DynamicPropertySource;
import org.springframework.test.context.bean.override.mockito.MockitoBean;
import java.io.*;
import java.nio.file.*;
import java.util.*;
import java.util.concurrent.TimeUnit;
import java.util.zip.ZipFile;
import static com.wanyue.cloud.modules.drive.DriveModels.*;
import static org.junit.jupiter.api.Assertions.*;

@SpringBootTest
@EnabledIfEnvironmentVariable(named="LIVE_TEST_DB_URL", matches=".+")
class LivePhotoLifecycleTest {
    static final Path ROOT = Path.of("target", "live-photo-tests", UUID.randomUUID().toString()).toAbsolutePath();
    @MockitoBean com.wanyue.cloud.common.config.RedisStartupCheck redisStartupCheck;
    @Autowired DriveService drive;
    @Autowired LivePhotoService live;
    @Autowired PreviewAssetService assets;
    @Autowired JdbcTemplate db;
    @Autowired ShareLinkService shares;
    @Autowired PreviewController preview;
    @Autowired MediaStreamController streams;
    @Autowired ShareLinkController publicShares;
    long user, space;
    byte[] videoBytes;

    @DynamicPropertySource static void isolated(DynamicPropertyRegistry properties) {
        String url = System.getenv("LIVE_TEST_DB_URL");
        if (url == null || !url.matches("jdbc:mysql://[^/]+/cloud_live_test_[a-f0-9]{12}\\?.*")) throw new IllegalStateException("Run verify-live-photo-system.py");
        properties.add("spring.datasource.url", () -> url);
        properties.add("spring.datasource.username", () -> System.getenv("LIVE_TEST_DB_USER"));
        properties.add("spring.datasource.password", () -> System.getenv("LIVE_TEST_DB_PASSWORD"));
        properties.add("cloud.storage.root", () -> ROOT.resolve("objects").toString());
        properties.add("cloud.storage.preview-root", () -> ROOT.resolve("previews").toString());
        properties.add("cloud.storage.upload-temp", () -> ROOT.resolve("uploads").toString());
        properties.add("cloud.storage.worker-tmp", () -> ROOT.resolve("worker").toString());
        properties.add("cloud.upload.completion-worker-enabled", () -> false);
    }
    @BeforeEach void setup() throws Exception {
        user=IdWorker.getId(); space=IdWorker.getId();
        db.update("INSERT INTO sys_user(id,display_name,status) VALUES (?,'Live test',1)", user);
        db.update("INSERT INTO space(id,owner_user_id,kind,name) VALUES (?,?,'PERSONAL','Live test')", space,user);
        Files.createDirectories(ROOT);
        Path video=ROOT.resolve("fixture.mov");
        if (!Files.exists(video)) {
            Process process=new ProcessBuilder("ffmpeg","-y","-v","error","-f","lavfi","-i","testsrc2=size=128x96:rate=24","-t","1","-c:v","libx264","-pix_fmt","yuv420p",video.toString()).redirectError(ProcessBuilder.Redirect.INHERIT).start();
            assertTrue(process.waitFor(30,TimeUnit.SECONDS)); assertEquals(0,process.exitValue());
        }
        videoBytes=Files.readAllBytes(video);
    }
    Node upload(String name,byte[] bytes) throws Exception {
        return drive.upload(user,space,0,name,DriveService.safeMime(name),new ByteArrayInputStream(bytes),bytes.length,null,null);
    }
    Node[] paired() throws Exception {
        Node photo=upload("Live.heic", "original-heic-bytes".getBytes());
        Node video=upload("Live.mov",videoBytes);
        Node poster=upload("Live.preview.jpg", new byte[]{(byte)0xff,(byte)0xd8,(byte)0xff,(byte)0xd9});
        live.pair(user,space,Long.parseLong(photo.id()),Long.parseLong(photo.currentVersionId()),Long.parseLong(video.id()),Long.parseLong(poster.id()));
        return new Node[]{drive.getNode(space,Long.parseLong(photo.id()),false),video,poster};
    }
    void ready(long spaceId,Node photo) throws Exception {
        LivePhotoService.State state=null;
        for(int attempt=0;attempt<150;attempt++) {
            state=live.inspect(user,spaceId,Long.parseLong(photo.id()),Long.parseLong(photo.currentVersionId()),false);
            if("READY".equals(state.status())) return;
            if("FAILED".equals(state.status())) fail(state.errorMessage());
            Thread.sleep(100);
        }
        fail("Live conversion never became ready: "+state);
    }
    @Test void oneVisiblePhotoOwnsItsTracksAndMovesCopiesTrashesAndRestoresAsOne() throws Exception {
        Node[] nodes=paired();Node photo=nodes[0];long id=Long.parseLong(photo.id());
        assertEquals(1,drive.list(user,space,0,1,100,false,false,null,null,false,false).total());
        assertEquals(1,drive.stats(user,space,0,false,true).files());
        assertEquals(nodes[1].size()+nodes[2].size()+"original-heic-bytes".length(),photo.size());
        assertEquals("image/heic",photo.mimeType());
        assertThrows(BizException.class,()->drive.trash(user,space,Long.parseLong(nodes[1].id()),1));
        Node folder=drive.folder(user,space,new NodeInput("destination",0));
        photo=drive.change(user,space,id,new ChangeInput(photo.name(),Long.parseLong(folder.id()),photo.revision()));
        ready(space,photo);
        long other=Long.parseLong(drive.createSpace(user,new SpaceInput("other","","#112233",0L)));
        Node copied=drive.transfer(user,space,id,new TransferInput(other,0,"COPY",photo.revision()));
        ready(other,copied);
        assertEquals(1,drive.list(user,other,0,1,100,false,false,null,null,false,false).total());
        var copiedPart=live.part(user,other,Long.parseLong(copied.id()),Long.parseLong(copied.currentVersionId()),"video");
        assertArrayEquals(videoBytes,Files.readAllBytes(copiedPart.content().path()));
        Node movedFolder=drive.folder(user,other,new NodeInput("moved",0));
        photo=drive.transfer(user,space,id,new TransferInput(other,Long.parseLong(movedFolder.id()),"MOVE",photo.revision()));
        ready(other,photo);
        var movedPart=live.part(user,other,id,Long.parseLong(photo.currentVersionId()),"video");
        assertArrayEquals(videoBytes,Files.readAllBytes(movedPart.content().path()));
    }
    @Test void trashAndRestoreKeepComponentsOutOfTrashListsAndPreserveVideo() throws Exception {
        Node photo=paired()[0];long id=Long.parseLong(photo.id());
        drive.trash(user,space,id,photo.revision());
        assertEquals(1,drive.list(user,space,0,1,100,false,true,null,null,false,false).total());
        drive.restore(user,space,id);
        ready(space,drive.getNode(space,id,false));
        var part=live.part(user,space,id,Long.parseLong(photo.currentVersionId()),"video");
        assertArrayEquals(videoBytes,Files.readAllBytes(part.content().path()));
        photo=drive.getNode(space,id,false);drive.trash(user,space,id,photo.revision());
        assertEquals(3,drive.purgeTrashNode(user,space,id));
    }
    @Test void wholePublicDownloadAndPublicSaveRetainOriginalTracks() throws Exception {
        Node photo=paired()[0];long id=Long.parseLong(photo.id());
        var link=shares.create(user,space,id,new ShareLinkModels.CreateShareLinkInput(null,null,true,null));
        var download=shares.publicContent(link.token(),null,null,true);
        assertEquals("application/zip",download.mimeType());
        try(ZipFile zip=new ZipFile(download.path().toFile())) {
            assertEquals(2,zip.size());
            assertArrayEquals(videoBytes,zip.getInputStream(zip.getEntry("paired.mov")).readAllBytes());
            assertEquals("original-heic-bytes",new String(zip.getInputStream(zip.getEntry("photo.heic")).readAllBytes()));
        }
        long target=Long.parseLong(drive.createSpace(user,new SpaceInput("saved","","#112233",0L)));
        Node saved=shares.saveToMyDrive(user,link.token(),null,new ShareLinkModels.SavePublicShareInput(target,0,null,null));
        ready(target,saved);
        assertEquals(1,drive.list(user,target,0,1,100,false,false,null,null,false,false).total());
    }
    @Test void missingReadyDerivativeIsRecreatedWithoutReuploadingOriginals() throws Exception {
        Node photo=paired()[0];ready(space,photo);
        long version=Long.parseLong(photo.currentVersionId());
        Files.delete(assets.resolveReadyAssetPath(version,"LIVE_PHOTO_MP4"));
        ready(space,photo);
        assertTrue(Files.size(assets.resolveReadyAssetPath(version,"LIVE_PHOTO_MP4"))>0);
    }

    @Test void realConvertedVideoCanBeReadThroughSignedRangeRequests() throws Exception {
        Node photo=paired()[0];ready(space,photo);
        long id=Long.parseLong(photo.id()),version=Long.parseLong(photo.currentVersionId());
        var auth=org.mockito.Mockito.mock(org.springframework.security.core.Authentication.class);
        org.mockito.Mockito.when(auth.getPrincipal()).thenReturn((com.wanyue.cloud.common.security.UserIdPrincipal)()->user);
        var ticket=preview.createStreamTicket(auth,space,id,version,"LIVE_PHOTO_MP4",false).getData();
        assertEquals("LIVE_PHOTO_MP4",ticket.assetType());
        var headers=new org.springframework.http.HttpHeaders();headers.set("Range","bytes=0-127");
        var request=new org.springframework.mock.web.MockHttpServletRequest("GET","/api/v1/media/stream");
        var response=streams.stream(ticket.ticket(),headers,request);
        assertEquals(206,response.getStatusCode().value());
        assertEquals("video/mp4",response.getHeaders().getContentType().toString());
        var bytes=new ByteArrayOutputStream();response.getBody().writeTo(bytes);
        byte[] converted=Files.readAllBytes(assets.resolveReadyAssetPath(version,"LIVE_PHOTO_MP4"));
        assertArrayEquals(Arrays.copyOf(converted,128),bytes.toByteArray());
        assertEquals("h264",assets.probeVideo(new Content(assets.resolveReadyAssetPath(version,"LIVE_PHOTO_MP4"),converted.length,"live.mp4","video/mp4")).videoCodec());
    }

    @Test void publicViewerAndOneDownloadGrantHonorShareScopePasswordAndDownloadLimit() throws Exception {
        Node[] nodes=paired();Node photo=nodes[0];ready(space,photo);
        var link=shares.create(user,space,Long.parseLong(photo.id()),new ShareLinkModels.CreateShareLinkInput("secret",null,true,1));
        assertThrows(BizException.class,()->shares.publicLiveAccess(link.token(),"wrong",null));
        assertThrows(BizException.class,()->shares.publicLiveAccess(link.token(),"secret",Long.parseLong(nodes[1].id())));
        assertTrue(publicShares.publicLivePhoto(link.token(),"secret",null,false).getData().livePhoto());
        assertNotNull(publicShares.publicLiveTicket(link.token(),"secret",null).getData().ticket());
        String grant=publicShares.publicLiveDownloadTicket(link.token(),"secret",null).getData().get("ticket");
        var original=publicShares.publicLiveOriginal(grant,"video");
        var output=new ByteArrayOutputStream();original.getBody().writeTo(output);
        assertArrayEquals(videoBytes,output.toByteArray());
        assertEquals(200,publicShares.publicLiveOriginal(grant,"photo").getStatusCode().value());
        assertThrows(BizException.class,()->publicShares.publicLiveDownloadTicket(link.token(),"secret",null));
        assertThrows(BizException.class,()->publicShares.publicLiveOriginal("invalid","video"));
    }
}
