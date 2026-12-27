package dev.revamped;

import org.json.JSONException;
import org.junit.Test;
import org.junit.Rule;
import org.junit.rules.TemporaryFolder;
import java.io.*;
import java.nio.*;
import java.nio.file.Files;
import java.util.*;
import static org.junit.Assert.*;

public class LibraryTest {
    @Rule public TemporaryFolder folder = new TemporaryFolder();
    private Vault vault() throws Exception {
        return new Vault(folder.newFolder("library"), folder.newFolder("cache"), DiscoveryTest.study());
    }
    @Test public void sameIdentityAndPathNeverOverrideMeasuredLengthOrDigest() throws Exception {
        Vault storage = vault();
        org.json.JSONObject raw = new org.json.JSONObject(DiscoveryTest.study())
                .getJSONArray("tracks").getJSONObject(0).put("durationMs", 100);
        byte[] source = StudyTone.render(new Track(raw, true));
        assertEquals(8864, source.length);
        raw.put("id", Vault.hash(source));
        assertThrows(JSONException.class, () -> new Track(raw, false));
        Track measured = new Track(raw.put("bytes", source.length), false);
        Files.write(storage.original(measured).toPath(), source);
        assertEquals(storage.original(measured), storage.playback(measured, null));

        Track claimed = new Track(raw.put("bytes", 8866L), false);
        assertEquals(measured.id, claimed.id);
        assertEquals(storage.original(measured), storage.original(claimed));
        Library catalog = storage.load(false);
        catalog.tracks.put(claimed.id, claimed);
        catalog.queue.replace(List.of(claimed.id));
        storage.save(catalog);
        Library refreshed = storage.load(false);
        assertTrue(refreshed.unavailable.contains(claimed.id));
        assertFalse(refreshed.dispatchable(refreshed.queue.current()));
        assertThrows(IOException.class, () -> storage.playback(claimed, null));

        source[source.length - 1] ^= 1;
        Files.write(storage.original(measured).toPath(), source);
        assertThrows(IOException.class, () -> storage.playback(measured, null));
    }

    @Test public void undoOnlyRestoresEntryOrderAndPreservesSelectionWhenRepeatedOrShuffled() throws Exception {
        Library state = vault().load(true);
        Library.Queue queue = state.queue;
        queue.replace(List.of("t01","t07","t01","t10"));
        assertNull(queue.undo());
        List<Library.Entry> before = List.copyOf(queue.entries);
        assertTrue(queue.editUpcoming(before.get(2).uid, -1));
        Library.Queue.Undo move = queue.undo();
        queue.advance(true);
        queue.positionMs = 2300;
        queue.repeat = 1;
        assertTrue(queue.restore(move));
        assertEquals(before, queue.entries);
        assertSame(before.get(2), queue.current());
        assertEquals(2300, queue.positionMs);
        assertEquals(1, queue.repeat);
        assertFalse(queue.restore(move));

        queue.select(before.get(0).uid);
        queue.shuffle(new Random(17));
        Library.Queue.Undo shuffle = queue.undo();
        List<Library.Entry> shuffled = List.copyOf(queue.entries);
        queue.clearUpcoming();
        assertFalse(queue.restore(shuffle));
        assertFalse(queue.editUpcoming(before.get(2).uid, 1));
        assertTrue(queue.restore(queue.undo()));
        assertEquals(shuffled, queue.entries);
        assertEquals(before, queue.original);
        queue.shuffle(new Random(80));
        queue.advance(false);
        assertTrue(queue.restore(queue.undo()));
        assertSame(before.get(1), queue.current());
        assertEquals(shuffled, queue.entries);
        assertEquals(before, queue.original);
    }
    @Test public void insertingAnActiveOccurrenceExpiresUndoWithoutReactivationOnSkipBack() throws Exception {
        Library.Queue queue = vault().load(true).queue;
        queue.replace(List.of("t01","t07","t01"));
        Library.Entry first = queue.current();
        queue.add(List.of("t01","t10"), true);
        Library.Queue.Undo insert = queue.undo();
        assertNotNull(insert);
        assertNull(queue.copy().undo());
        assertTrue(queue.advance(false));
        assertNull(queue.undo());
        queue.select(first.uid);
        assertFalse(queue.restore(insert));
        assertEquals(5, queue.entries.size());
        queue.add(List.of("t03"), false);
        assertTrue(queue.advance(false));
        assertTrue(queue.restore(queue.undo()));
        assertEquals(5, queue.entries.size());
        assertNotSame(first, queue.current());
    }

    @Test public void duplicateOccurrenceAndQueueHaveDifferentIdentities() throws Exception {
        Vault vault = vault();
        Library state = vault.load(true);
        Library.Playlist list = state.playlists.values().iterator().next();
        state.queue.replace(list.ids());
        assertNotEquals(list.entries.get(0).uid, list.entries.get(2).uid);
        assertNotEquals(list.entries.get(0).uid, state.queue.entries.get(0).uid);
        String first = list.entries.get(0).uid, second = list.entries.get(2).uid;
        assertTrue(Library.edit(list.entries, second, -1));
        assertTrue(Library.edit(list.entries, second, 0));
        assertEquals(first, list.entries.get(0).uid);
        assertEquals(Arrays.asList("t01", "t07", "t10"), list.ids());
        assertEquals(Arrays.asList("t01", "t07", "t01", "t10"), state.queue.upcoming(true));
        assertEquals(1, list.append(Arrays.asList("t01", "t03", "t03"), true));
        assertEquals(3, list.append(Arrays.asList("t01", "t03", "t03"), false));
        state.queue.positionMs = 5023;
        state.queue.repeat = 2;
        vault.save(state);
        Library restored = vault.load(true);
        assertEquals(state.queue.current().uid, restored.queue.current().uid);
        assertEquals(state.queue.upcoming(true), restored.queue.upcoming(true));
        assertEquals(5023, restored.queue.positionMs);
        assertEquals(2, restored.queue.repeat);
        assertEquals(list.ids(), restored.playlists.get(list.key).ids());
        assertTrue(vault.load(false).tracks.isEmpty());
        assertThrows(JSONException.class, () -> Library.read(false, null, state.encode()));
    }
    @Test public void shuffleAndEditsPreserveOrderAndCurrentAcrossRestart() throws Exception {
        Library state = Library.read(true, DiscoveryTest.study(), null);
        Library.Queue queue = state.queue;
        List<String> batch = Arrays.asList("t01","t07","t01","t10");
        queue.replace(batch);
        queue.shuffle(new Random(41));
        String current = queue.current().uid;
        queue.add(Arrays.asList("t15","t14"), true);
        assertFalse(queue.editUpcoming(current, 0));
        assertFalse(queue.editUpcoming(queue.entries.get(1).uid, -1));
        assertTrue(queue.editUpcoming(queue.entries.get(2).uid, 0));
        assertEquals(current, queue.current().uid);
        Library.Queue recovered = Library.read(true, DiscoveryTest.study(), state.encode()).queue;
        recovered.shuffle(new Random(0));
        assertEquals(Arrays.asList("t01","t15","t07","t01","t10"), recovered.upcoming(true));
        assertEquals(current, recovered.current().uid);
        recovered.repeat = 2;
        assertTrue(recovered.advance(true));
        assertEquals(current, recovered.current().uid);
        assertTrue(recovered.advance(false));
        assertEquals("t15", recovered.current().id);
        recovered.clearUpcoming();
        assertTrue(recovered.upcoming(false).isEmpty());
        recovered.repeat = 1;
        assertTrue(recovered.advance(true));
        assertEquals(current, recovered.current().uid);
    }
    @Test public void verifiedOfflineCopySurvivesEvictionAndDetectsCorruption() throws Exception {
        Vault vault = vault();
        Library state = vault.load(true);
        Track track = state.tracks.get("t01");
        File disposable = vault.playback(track, null);
        String hash = vault.retain(track);
        state.pins.put("playlist/one", Arrays.asList(track.id, track.id));
        state.pins.put("track/t01", Collections.singletonList(track.id));
        state.digests.put(track.id, hash);
        assertEquals(1, state.ready().size());
        state.pins.remove("track/t01");
        vault.save(state);
        assertNotEquals(disposable, vault.retained(track));
        Files.delete(disposable.toPath());
        Library recovered = vault.load(true);
        assertTrue(recovered.ready().contains("t01"));
        assertEquals(vault.retained(track), vault.playback(track, hash));
        try (RandomAccessFile out = new RandomAccessFile(vault.retained(track), "rw")) {
            out.seek(50);
            out.writeInt(1234567);
        }
        assertTrue(vault.load(true).ready().isEmpty());
        assertThrows(IOException.class, () -> vault.playback(track, hash));
        assertEquals(hash, vault.retain(track));
        assertTrue(vault.load(true).ready().contains(track.id));
    }
    @Test public void fixtureAudioIsBoundedPcmAndNeverBundledMusic() throws Exception {
        Track track = vault().load(true).tracks.get("t01");
        byte[] wave = StudyTone.render(track);
        ByteBuffer pcm = ByteBuffer.wrap(wave).order(ByteOrder.LITTLE_ENDIAN);
        assertEquals(44100, pcm.getInt(24));
        assertEquals(1, pcm.getShort(22));
        assertEquals(16, pcm.getShort(34));
        assertEquals(12 * 44100 * 2, pcm.getInt(40));
        assertEquals(0, pcm.getShort(44));
        assertEquals(0, pcm.getShort(wave.length - 2));
        int peak = 0, rises = 0;
        for (int index = 46; index < wave.length; index += 2) {
            int sample = pcm.getShort(index);
            peak = Math.max(peak, Math.abs(sample));
            if (sample > 0 && pcm.getShort(index - 2) <= 0) rises++;
        }
        assertEquals(1250, peak);
        assertEquals(track.toneHz * 12, rises, 2);
    }
    @Test public void invalidSnapshotNeverSilentlyResets() throws Exception {
        Vault vault = vault();
        Library state = vault.load(true);
        vault.save(state);
        File metadata = vault.metadata(true);
        byte[] damaged = "{incomplete".getBytes(java.nio.charset.StandardCharsets.UTF_8);
        Files.write(metadata.toPath(), damaged);
        assertThrows(JSONException.class, () -> vault.load(true));
        assertArrayEquals(damaged, Files.readAllBytes(metadata.toPath()));
        assertTrue(vault.load(false).playlists.isEmpty());
    }
}
