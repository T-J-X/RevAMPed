package dev.revamped;

import android.content.ContentResolver;
import android.graphics.*;
import android.media.MediaExtractor;
import android.media.MediaFormat;
import android.media.MediaMetadataRetriever;
import android.net.Uri;

import org.json.JSONArray;
import org.json.JSONObject;

import java.io.*;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.security.MessageDigest;
import java.util.Locale;
import java.util.concurrent.atomic.AtomicBoolean;

import static android.media.MediaMetadataRetriever.*;

/** One explicitly selected, read-only document. No persistent URI, URI telemetry or external write. */
final class PersonalImport {
    static Track copy(ContentResolver resolver, Uri uri, Vault vault, AtomicBoolean cancelled) throws Exception {
        if (!ContentResolver.SCHEME_CONTENT.equals(uri.getScheme()) || uri.getAuthority() == null) {
            throw new IOException("Not a document");
        }
        File temp = File.createTempFile("prism-", ".partial", vault.imports);
        try {
            long size = 0;
            MessageDigest hash = Vault.digest();
            try (InputStream in = resolver.openInputStream(uri); FileOutputStream out = new FileOutputStream(temp)) {
                if (in == null) throw new IOException("Unavailable document");
                byte[] buffer = new byte[65536];
                int count;
                while ((count = in.read(buffer)) >= 0) {
                    if (cancelled.get()) throw new InterruptedIOException();
                    if (count == 0 || size + count > Vault.MAX_TRACK) throw new IOException("Invalid size");
                    if (size % (4L << 20) < count) Vault.requireSpace(vault.imports, 4L << 20);
                    hash.update(buffer, 0, count);
                    out.write(buffer, 0, count);
                    size += count;
                }
                out.getFD().sync();
            }
            String id = Vault.hex(hash.digest());
            if (size == 0 || !Vault.verified(temp, size, id)) throw new IOException("Incomplete import");
            Track track = probe(temp, id, size, vault);
            if (cancelled.get()) throw new InterruptedIOException();
            File target = vault.original(track);
            if (!Vault.verified(target, size, id)) Vault.promote(temp, target);
            return track;
        } finally {
            Files.deleteIfExists(temp.toPath());
        }
    }

    private static Track probe(File path, String id, long size, Vault vault) throws Exception {
        String codec = "";
        int sampleRate = 0;
        boolean multipleTracks = false;
        MediaExtractor extractor = new MediaExtractor();
        try {
            extractor.setDataSource(path.getAbsolutePath());
            if (extractor.getDrmInitData() != null) throw new IOException("Protected file");
            for (int i = 0; i < extractor.getTrackCount(); i++) {
                MediaFormat format = extractor.getTrackFormat(i);
                String mime = format.getString(MediaFormat.KEY_MIME);
                if (mime != null && mime.startsWith("video/")) throw new IOException("Video unsupported");
                if (mime != null && mime.startsWith("audio/")) {
                    if (codec.isEmpty()) {
                        codec = mime;
                        try { sampleRate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE, 0); }
                        catch (ClassCastException malformed) { sampleRate = 0; }
                    } else {
                        multipleTracks = true;
                        sampleRate = 0;
                    }
                }
            }
            if (codec.isEmpty()) throw new IOException("No audio");
        } finally { extractor.release(); }

        try (MediaMetadataRetriever metadata = new MediaMetadataRetriever()) {
            metadata.setDataSource(path.getAbsolutePath());
            String artist = tag(metadata, METADATA_KEY_ARTIST);
            String albumArtist = tag(metadata, METADATA_KEY_ALBUMARTIST);
            String album = tag(metadata, METADATA_KEY_ALBUM);
            int year = number(metadata, METADATA_KEY_YEAR);
            if (year > 9999) year = 0;
            String albumKey = album.isEmpty() ? "" : identity(albumArtist.isEmpty() ? artist : albumArtist, album, year);
            JSONObject result = new JSONObject().put("id", id).put("title", tag(metadata, METADATA_KEY_TITLE))
                    .put("album", album).put("albumID", albumKey)
                    .put("artist", artist).put("artistID", artist.isEmpty() ? "" : identity(artist, "", 0))
                    .put("year", year).put("genre", tag(metadata, METADATA_KEY_GENRE))
                    .put("number", number(metadata, METADATA_KEY_CD_TRACK_NUMBER))
                    .put("disc", number(metadata, METADATA_KEY_DISC_NUMBER))
                    .put("durationMs", number(metadata, METADATA_KEY_DURATION))
                    .put("codec", multipleTracks ? "" : codec).put("sourceRate", sampleRate).put("bytes", size)
                    .put("sourceBits", !multipleTracks && android.os.Build.VERSION.SDK_INT >= 31 ?
                            sourceNumber(metadata, METADATA_KEY_BITS_PER_SAMPLE) : 0)
                    .put("sourceKbps", multipleTracks ? 0 : sourceNumber(metadata, METADATA_KEY_BITRATE) / 1000)
                    .put("container", container(tag(metadata, METADATA_KEY_MIMETYPE)));
            JSONArray colors = new JSONArray().put("#246BFD").put("#D936AA").put("#101426");
            Bitmap cover = thumbnail(metadata);
            if (cover != null) {
                try {
                    ByteArrayOutputStream jpeg = new ByteArrayOutputStream();
                    if (cover.compress(Bitmap.CompressFormat.JPEG, 92, jpeg)) {
                        Vault.write(new File(vault.imports, id + ".jpg"), jpeg.toByteArray());
                        result.put("cover", true);
                        colors = palette(cover);
                    }
                } finally { cover.recycle(); }
            }
            return new Track(result.put("art", colors), false);
        }
    }

    // The data-source MIME describes the wrapper. An elementary track MIME alone cannot.
    static String container(String value) {
        switch (value.toLowerCase(Locale.ROOT)) {
            case "audio/wav": case "audio/x-wav": case "audio/wave": return "WAV";
            case "audio/ogg": case "application/ogg": return "Ogg";
            case "audio/flac": case "audio/x-flac": return "FLAC";
            case "audio/mp4": case "video/mp4": return "MP4";
            case "audio/webm": case "video/webm": return "WebM";
            case "audio/x-matroska": case "video/x-matroska": return "Matroska";
            case "audio/aiff": case "audio/x-aiff": return "AIFF";
            default: return "";
        }
    }

    private static String identity(String artist, String album, int year) {
        return Vault.hash((artist + "\0" + album + "\0" + year).getBytes(StandardCharsets.UTF_8));
    }
    private static String tag(MediaMetadataRetriever source, int key) {
        String data = source.extractMetadata(key);
        if (data == null || data.length() > 512) return "";
        return data.replaceAll("[\\p{Cntrl}]", " ").trim();
    }
    private static int sourceNumber(MediaMetadataRetriever source, int key) {
        try { return Math.max(0, Integer.parseInt(tag(source, key))); }
        catch (RuntimeException unknown) { return 0; }
    }
    private static int number(MediaMetadataRetriever source, int key) {
        try { return Math.max(0, Integer.parseInt(tag(source, key).split("/")[0])); }
        catch (RuntimeException unknown) { return 0; }
    }
    private static Bitmap thumbnail(MediaMetadataRetriever source) {
        try {
            byte[] picture = source.getEmbeddedPicture();
            if (picture == null || picture.length > (8 << 20)) return null;
            BitmapFactory.Options bounds = new BitmapFactory.Options();
            bounds.inJustDecodeBounds = true;
            BitmapFactory.decodeByteArray(picture, 0, picture.length, bounds);
            int size = Math.max(bounds.outWidth, bounds.outHeight);
            if (size < 1 || size > 16384) return null;
            bounds.inJustDecodeBounds = false;
            bounds.inSampleSize = 1;
            while (size / bounds.inSampleSize > 768) bounds.inSampleSize *= 2;
            return BitmapFactory.decodeByteArray(picture, 0, picture.length, bounds);
        } catch (RuntimeException invalidPicture) { return null; }
    }
    private static JSONArray palette(Bitmap thumbnail) {
        Bitmap sample = Bitmap.createScaledBitmap(thumbnail, 18, 18, true);
        JSONArray colors = new JSONArray();
        for (int y = 0; y < 18; y += 6) {
            int red = 0, green = 0, blue = 0;
            for (int row = y; row < y + 6; row++) for (int x = 0; x < 18; x++) {
                int pixel = sample.getPixel(x, row);
                red += Color.red(pixel); green += Color.green(pixel); blue += Color.blue(pixel);
            }
            colors.put(String.format(Locale.ROOT, "#%02x%02x%02x", red / 108, green / 108, blue / 108));
        }
        if (sample != thumbnail) sample.recycle();
        return colors;
    }
}
