package com.wanyue.cloud.modules.drive.preview;

import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import java.nio.file.*;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.awt.image.BufferedImage;
import javax.imageio.ImageIO;
import static org.junit.jupiter.api.Assertions.*;

class MediaMetadataExtractorTest {
    @TempDir Path temp;
    private static void entry(ByteBuffer b,int tag,int type,int count,int value) {
        b.putShort((short)tag).putShort((short)type).putInt(count).putInt(value);
    }
    @Test void parsesRealExifTimeOffsetGpsAndOrientation() throws Exception {
        Path jpeg=temp.resolve("sensor.jpg");
        ImageIO.write(new BufferedImage(120,80,BufferedImage.TYPE_INT_RGB),"jpeg",jpeg.toFile());
        byte[] raw=Files.readAllBytes(jpeg);
        ByteBuffer t=ByteBuffer.allocate(209).order(ByteOrder.LITTLE_ENDIAN);
        t.put((byte)'I').put((byte)'I').putShort((short)42).putInt(8);
        t.position(8);t.putShort((short)3);
        entry(t,0x112,3,1,6);entry(t,0x8769,4,1,50);entry(t,0x8825,4,1,80);t.putInt(0);
        t.position(50);t.putShort((short)2);
        entry(t,0x9003,2,20,134);entry(t,0x9011,2,7,154);t.putInt(0);
        t.position(80);t.putShort((short)4);
        entry(t,1,2,2,'N');entry(t,2,5,3,161);entry(t,3,2,2,'W');entry(t,4,5,3,185);t.putInt(0);
        t.position(134);t.put("2024:05:18 15:30:00\0".getBytes(java.nio.charset.StandardCharsets.US_ASCII));
        t.position(154);t.put("+08:00\0".getBytes(java.nio.charset.StandardCharsets.US_ASCII));
        t.position(161);for(int n:new int[]{37,30,0,122,15,0})t.putInt(n).putInt(1);
        var out=new java.io.ByteArrayOutputStream();out.write(raw,0,2);
        int length=t.capacity()+8;
        out.write(new byte[]{(byte)255,(byte)225,(byte)(length>>8),(byte)length,'E','x','i','f',0,0});
        out.write(t.array());out.write(raw,2,raw.length-2);Files.write(jpeg,out.toByteArray());
        var d=MediaMetadataExtractor.image(jpeg);
        assertEquals("EXIF_OFFSET",d.timeSource);
        assertEquals(java.time.LocalDateTime.parse("2024-05-18T07:30:00"),d.taken);
        assertEquals(java.time.LocalDateTime.parse("2024-05-18T15:30:00"),d.local);
        assertEquals(480,d.offset);
        assertEquals(37.5,d.lat,0.000001);assertEquals(-122.25,d.lon,0.000001);
        assertEquals(80,d.width);assertEquals(120,d.height);assertEquals(6,d.orientation);
    }
    @Test void missingTimezoneRemainsExplicitlyUnknown() {
        var d=new MediaMetadataExtractor.Data();
        MediaMetadataExtractor.exifTime(d,"2024:05:18 15:30:00",null);
        assertEquals("EXIF_LOCAL",d.timeSource);assertNull(d.offset);assertEquals(d.local,d.taken);
    }
}
