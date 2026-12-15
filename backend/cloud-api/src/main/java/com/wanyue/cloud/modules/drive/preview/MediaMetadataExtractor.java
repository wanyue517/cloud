package com.wanyue.cloud.modules.drive.preview;

import com.drew.imaging.ImageMetadataReader;
import com.drew.metadata.exif.ExifIFD0Directory;
import com.drew.metadata.exif.ExifSubIFDDirectory;
import com.drew.metadata.exif.GpsDirectory;
import java.nio.file.*;
import java.time.*;
import java.time.format.DateTimeFormatter;
import java.util.concurrent.TimeUnit;
import javax.imageio.ImageIO;
import tools.jackson.databind.json.JsonMapper;

final class MediaMetadataExtractor {
    static final DateTimeFormatter EXIF = DateTimeFormatter.ofPattern("uuuu:MM:dd HH:mm:ss");
    static final class Data {
        LocalDateTime taken, local;
        Integer offset, width, height, orientation, iso;
        Long duration;
        Double lat, lon, altitude, aperture, exposure, focal;
        String timeSource, locationSource, make, model, lens;
        boolean parsed;
    }
    static String text(String s) { return s == null ? null : s.substring(0, Math.min(128, s.length())); }
    static Double finite(Double x) { return x != null && Double.isFinite(x) ? x : null; }
    static void exifTime(Data d, String date, String offset) {
        if (date == null) return;
        try {
            d.local = LocalDateTime.parse(date.strip(), EXIF);
            d.taken = d.local;
            d.timeSource = "EXIF_LOCAL";
            if (offset != null) {
                ZoneOffset zone = ZoneOffset.of(offset.strip());
                d.offset = zone.getTotalSeconds() / 60;
                d.taken = LocalDateTime.ofInstant(d.local.toInstant(zone), ZoneOffset.UTC);
                d.timeSource = "EXIF_OFFSET";
            }
        } catch (RuntimeException ignored) { }
    }
    static Data image(Path path) throws java.io.IOException {
        Data d = new Data();
        try {
            var metadata = ImageMetadataReader.readMetadata(path.toFile());
            d.parsed = true;
            var root = metadata.getFirstDirectoryOfType(ExifIFD0Directory.class);
            var exif = metadata.getFirstDirectoryOfType(ExifSubIFDDirectory.class);
            var gps = metadata.getFirstDirectoryOfType(GpsDirectory.class);
            if (root != null) {
                d.make = text(root.getString(ExifIFD0Directory.TAG_MAKE));
                d.model = text(root.getString(ExifIFD0Directory.TAG_MODEL));
                d.orientation = root.getInteger(ExifIFD0Directory.TAG_ORIENTATION);
            }
            if (exif != null) {
                exifTime(d, exif.getString(ExifSubIFDDirectory.TAG_DATETIME_ORIGINAL), exif.getString(0x9011));
                d.width = exif.getInteger(ExifSubIFDDirectory.TAG_EXIF_IMAGE_WIDTH);
                d.height = exif.getInteger(ExifSubIFDDirectory.TAG_EXIF_IMAGE_HEIGHT);
                d.lens = text(exif.getString(0xA434));
                d.iso = exif.getInteger(ExifSubIFDDirectory.TAG_ISO_EQUIVALENT);
                d.aperture = finite(exif.getDoubleObject(ExifSubIFDDirectory.TAG_FNUMBER));
                d.exposure = finite(exif.getDoubleObject(ExifSubIFDDirectory.TAG_EXPOSURE_TIME));
                d.focal = finite(exif.getDoubleObject(ExifSubIFDDirectory.TAG_FOCAL_LENGTH));
            }
            if (gps != null) {
                var point = gps.getGeoLocation();
                if (point != null && Math.abs(point.getLatitude()) <= 90 && Math.abs(point.getLongitude()) <= 180) {
                    d.lat = point.getLatitude(); d.lon = point.getLongitude(); d.locationSource = "EXIF";
                    d.altitude = finite(gps.getDoubleObject(GpsDirectory.TAG_ALTITUDE));
                    if (d.altitude != null && Integer.valueOf(1).equals(gps.getInteger(GpsDirectory.TAG_ALTITUDE_REF))) d.altitude = -d.altitude;
                }
            }
        } catch (com.drew.imaging.ImageProcessingException ignored) { }
        try (var input = ImageIO.createImageInputStream(path.toFile())) {
            if (input != null) {
                var readers = ImageIO.getImageReaders(input);
                if (readers.hasNext()) {
                    var reader = readers.next();
                    try { reader.setInput(input,true,true); d.width=reader.getWidth(0); d.height=reader.getHeight(0); d.parsed=true; }
                    finally { reader.dispose(); }
                }
            }
        } catch (java.io.IOException | RuntimeException ignored) { }
        if (d.orientation != null && d.orientation >= 5 && d.orientation <= 8) {
            Integer w=d.width; d.width=d.height; d.height=w;
        }
        return d;
    }
    static Data probe(Path path, String ffprobe, Data d) throws Exception {
        Path output = Files.createTempFile("cloudlane-media-", ".json");
        Process process = null;
        try {
            process = new ProcessBuilder(ffprobe, "-v","error","-protocol_whitelist","file,crypto",
                    "-format_whitelist","mov,matroska,webm,avi,mpeg,mpegts,flv,image2,jpeg_pipe,png_pipe,webp_pipe,tiff_pipe,heif,avif,gif,bmp_pipe",
                    "-show_entries","format=duration:format_tags=creation_time,location,com.apple.quicktime.location.ISO6709,com.apple.quicktime.creationdate,com.apple.quicktime.make,com.apple.quicktime.model:stream=codec_type,width,height,duration:stream_tags=creation_time,rotate:stream_side_data=rotation",
                    "-of","json",path.toAbsolutePath().toString()).redirectOutput(output.toFile()).redirectError(ProcessBuilder.Redirect.DISCARD).start();
            if (!process.waitFor(35,TimeUnit.SECONDS)) { process.destroyForcibly(); throw new java.io.IOException("media probe timeout"); }
            if (process.exitValue()!=0 || Files.size(output)>1024*1024) return d;
            var root = new JsonMapper().readTree(Files.readString(output));
            d.parsed=true;
            var format=root.path("format"); var tags=format.path("tags");
            if (d.taken==null) {
                String date=tags.path("com.apple.quicktime.creationdate").asString("");
                if (date.isBlank()) date=tags.path("creation_time").asString("");
                try {
                    var time=OffsetDateTime.parse(date);
                    d.taken=LocalDateTime.ofInstant(time.toInstant(),ZoneOffset.UTC);
                    d.local=time.toLocalDateTime(); d.offset=time.getOffset().getTotalSeconds()/60; d.timeSource="QUICKTIME";
                } catch (RuntimeException ignored) { }
            }
            String location=tags.path("com.apple.quicktime.location.ISO6709").asString("");
            if (location.isBlank()) location=tags.path("location").asString("");
            if (d.lat==null) {
                var match=java.util.regex.Pattern.compile("^([+-]\\d{2}(?:\\.\\d+)?)([+-]\\d{3}(?:\\.\\d+)?)([+-]\\d+(?:\\.\\d+)?)?/?$").matcher(location);
                if(match.matches()) {
                    double lat=Double.parseDouble(match.group(1)), lon=Double.parseDouble(match.group(2));
                    if(Math.abs(lat)<=90 && Math.abs(lon)<=180) {
                        d.lat=lat; d.lon=lon; d.locationSource="QUICKTIME";
                        if(match.group(3)!=null) d.altitude=finite(Double.parseDouble(match.group(3)));
                    }
                }
            }
            if(d.make==null) d.make=text(tags.path("com.apple.quicktime.make").asString(null));
            if(d.model==null) d.model=text(tags.path("com.apple.quicktime.model").asString(null));
            double duration=format.path("duration").asDouble(-1);
            if(Double.isFinite(duration)&&duration>=0&&duration<=31536000) d.duration=Math.round(duration*1000);
            for(var stream:root.path("streams")) {
                if(!"video".equals(stream.path("codec_type").asString())) continue;
                if(d.width==null||d.height==null) {
                    int w=stream.path("width").asInt(), h=stream.path("height").asInt();
                    int rotation=stream.path("tags").path("rotate").asInt();
                    for(var side:stream.path("side_data_list")) rotation=side.path("rotation").asInt(rotation);
                    if(w>0&&h>0) { d.width=Math.abs(rotation)%180==90?h:w; d.height=Math.abs(rotation)%180==90?w:h; }
                }
                break;
            }
            return d;
        } finally {
            if(process!=null&&process.isAlive()) process.destroyForcibly();
            Files.deleteIfExists(output);
        }
    }
}
