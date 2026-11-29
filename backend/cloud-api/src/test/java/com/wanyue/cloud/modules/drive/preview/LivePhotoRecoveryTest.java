package com.wanyue.cloud.modules.drive.preview;

import com.wanyue.cloud.modules.drive.DriveModels;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import org.springframework.jdbc.core.JdbcTemplate;
import java.nio.file.*;
import java.util.*;
import java.util.function.Supplier;
import static org.mockito.Mockito.*;
import static org.junit.jupiter.api.Assertions.*;

class LivePhotoRecoveryTest {
    @TempDir Path root;
    @Test void readyPlaybackDoesNotMaterializeTheOriginalAgain() throws Exception {
        var db=mock(JdbcTemplate.class);
        var assets=spy(new PreviewAssetService(db,root.toString(),"http://localhost:1","ffmpeg","ffprobe",60,1,1024*1024));
        try {
            Files.write(root.resolve("ready.mp4"),new byte[]{1});
            var ready=new PreviewModels.PreviewAsset("1","2","3","LIVE_PHOTO_MP4","READY","video/mp4",1,null,1,"");
            doReturn(Optional.of(ready)).when(assets).findAsset(3,"LIVE_PHOTO_MP4");
            when(db.queryForList(anyString(),eq(3L),eq("LIVE_PHOTO_MP4"))).thenReturn(List.of(Map.of("status","READY","storage_key","ready.mp4")));
            @SuppressWarnings("unchecked") Supplier<DriveModels.Content> source=mock(Supplier.class);
            assertEquals(ready,assets.getOrTriggerAsset(2,3,"LIVE_PHOTO_MP4",1,source));
            verifyNoInteractions(source);
            verify(db,never()).update(anyString(),any(Object[].class));
        } finally { assets.shutdown(); }
    }
    @Test void lostReadyFileIsResetForRebuildingRatherThanPermanentlyReturningReady() throws Exception {
        var db=mock(JdbcTemplate.class);
        var assets=spy(new PreviewAssetService(db,root.toString(),"http://localhost:1","ffmpeg","ffprobe",60,1,1024*1024));
        try {
            var ready=new PreviewModels.PreviewAsset("1","2","3","LIVE_PHOTO_MP4","READY","video/mp4",1,null,1,"");
            var pending=new PreviewModels.PreviewAsset("1","2","3","LIVE_PHOTO_MP4","PENDING",null,0,null,2,"");
            doReturn(Optional.of(ready),Optional.of(pending)).when(assets).findAsset(3,"LIVE_PHOTO_MP4");
            when(db.queryForList(anyString(),eq(3L),eq("LIVE_PHOTO_MP4"))).thenReturn(List.of(Map.of("status","READY","storage_key","missing.mp4")));
            assertEquals("PENDING",assets.getOrTriggerAsset(2,3,"LIVE_PHOTO_MP4",1,()->{ throw new AssertionError("not acquired"); }).status());
            verify(db).update(contains("AND status='READY'"),eq(1L));
        } finally { assets.shutdown(); }
    }
}
