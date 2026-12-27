package dev.revamped;

import org.json.JSONException;

import java.io.*;
import java.nio.charset.StandardCharsets;
import java.nio.file.*;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.*;

/** All access is serialized off the UI thread. IDs are validated before use as path components. */
final class Vault {
    static final long MAX_LIBRARY = 32L << 20;
    static final long MAX_TRACK = 512L << 20;
    static final long RESERVE = 32L << 20;
    final File root, cache, imports, downloads;
    private final String fixture;
    // Consent is affirmative, per source and per application process. No old manifest can
    // reactivate history after an opt-out, even if storage was completely unavailable.
    static final class Consent {
        private volatile boolean device, study;
        boolean allowed(boolean demo) { return demo ? study : device; }
        void set(boolean demo, boolean value) { if (demo) study = value; else device = value; }
    }
    final Consent consent;

    Vault(File root, File cache, String fixture) throws IOException {
        this(root, cache, fixture, new Consent());
    }
    Vault(File root, File cache, String fixture, Consent consent) throws IOException {
        this.consent = consent;
        this.root = root;
        this.cache = cache;
        this.fixture = fixture;
        imports = new File(root, "originals");
        downloads = new File(root, "study-retained");
        for (File dir : Arrays.asList(root, cache, imports, downloads)) {
            if (!dir.isDirectory() && !dir.mkdirs()) throw new IOException("Private storage unavailable");
        }
    }

    Library load(boolean study) throws IOException, JSONException {
        File file = metadata(study);
        if (file.length() > MAX_LIBRARY) throw new IOException("Library needs recovery");
        String data = file.exists() ? new String(Files.readAllBytes(file.toPath()), StandardCharsets.UTF_8) : null;
        Library result = Library.read(study, fixture, data);
        result.history.collect(consent.allowed(study));
        for (String id : result.retained()) {
            Track track = result.tracks.get(id);
            if (!verified(retained(track), track.bytes, result.digests.get(id))) result.damaged.add(id);
        }
        if (!study) for (Track t : result.tracks.values()) {
            if (original(t).length() != t.bytes) result.unavailable.add(t.id);
        }
        return result;
    }
    void save(Library snapshot) throws IOException, JSONException {
        byte[] data = snapshot.encode().getBytes(StandardCharsets.UTF_8);
        if (data.length > MAX_LIBRARY) throw new IOException("Library limit reached");
        write(metadata(snapshot.study), data);
    }
    File metadata(boolean study) { return new File(root, (study ? Library.STUDY : Library.DEVICE) + ".json"); }
    File original(Track t) { return new File(imports, t.id + ".audio"); }
    File artwork(Track t) { return new File(imports, t.id + ".jpg"); }
    File retained(Track t) { return toneFile(t, downloads); }
    File cached(Track t) { return toneFile(t, cache); }
    private File toneFile(Track t, File parent) {
        if (!t.study()) throw new IllegalArgumentException();
        return new File(parent, t.id + "-" + t.toneHz + "-" + t.durationMs + ".wav");
    }

    // Cache use never creates a pin. All filenames come from a bundled, versioned fixture.
    File playback(Track track, String retainedDigest) throws IOException {
        return playback(track, retainedDigest, () -> true);
    }
    File playback(Track track, String retainedDigest, java.util.function.BooleanSupplier current) throws IOException {
        if (!current.getAsBoolean()) throw new InterruptedIOException();
        if (track.remote) throw new IOException("Connected recording has no local file");
        if (!track.study()) {
            File source = original(track);
            if (!verified(source, track.bytes, track.id, current)) throw new IOException("Import needs repair");
            return source;
        }
        if (retainedDigest != null) {
            File file = retained(track);
            if (!verified(file, track.bytes, retainedDigest, current)) throw new IOException("Offline copy needs repair");
            return file;
        }
        File file = cached(track);
        byte[] source = StudyTone.render(track);
        if (!verified(file, source.length, hash(source), current)) {
            if (!current.getAsBoolean()) throw new InterruptedIOException();
            write(file, source);
        }
        return file;
    }
    String retain(Track track) throws IOException {
        byte[] source = StudyTone.render(track);
        String checksum = hash(source);
        File destination = retained(track);
        if (!verified(destination, source.length, checksum)) {
            requireSpace(destination.getParentFile(), source.length);
            write(destination, source);
        }
        if (!verified(destination, source.length, checksum)) throw new IOException("Verification failed");
        return checksum;
    }

    static void requireSpace(File directory, long additional) throws IOException {
        if (additional < 0 || directory.getUsableSpace() < RESERVE + additional) {
            throw new IOException("Low storage");
        }
    }
    static void write(File target, byte[] data) throws IOException {
        File staging = File.createTempFile("prism-", ".partial", target.getParentFile());
        try {
            try (FileOutputStream out = new FileOutputStream(staging)) {
                out.write(data);
                out.getFD().sync();
            }
            if (!verified(staging, data.length, hash(data))) throw new IOException("Incomplete write");
            promote(staging, target);
        } finally {
            Files.deleteIfExists(staging.toPath());
        }
    }
    static void promote(File tmp, File target) throws IOException {
        Files.move(tmp.toPath(), target.toPath(), StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING);
    }

    static MessageDigest digest() {
        try { return MessageDigest.getInstance("SHA-256"); }
        catch (NoSuchAlgorithmException e) { throw new AssertionError(e); }
    }
    static String hex(byte[] bytes) {
        StringBuilder value = new StringBuilder();
        for (byte b : bytes) {
            value.append(Character.forDigit((b >>> 4) & 15, 16)).append(Character.forDigit(b & 15, 16));
        }
        return value.toString();
    }
    static String hash(byte[] bytes) { return hex(digest().digest(bytes)); }

    static boolean verified(File file, long size, String checksum) throws IOException {
        return verified(file, size, checksum, () -> true);
    }
    private static boolean verified(File file, long size, String checksum,
                                    java.util.function.BooleanSupplier current) throws IOException {
        if (file.length() != size || !file.isFile()) return false;
        MessageDigest digest = digest();
        try (InputStream in = new FileInputStream(file)) {
            byte[] buffer = new byte[65536];
            int n;
            while ((n = in.read(buffer)) != -1) {
                if (!current.getAsBoolean()) throw new InterruptedIOException();
                digest.update(buffer, 0, n);
            }
        }
        return hex(digest.digest()).equals(checksum);
    }
}
