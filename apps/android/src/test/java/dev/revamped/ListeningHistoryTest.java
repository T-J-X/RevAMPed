package dev.revamped;

import org.junit.Test;

import java.util.List;
import static org.junit.Assert.*;

public class ListeningHistoryTest {
    private static final int DAY = 20000;
    private Library study() throws Exception {
        Library lib = Library.read(true, DiscoveryTest.study(), null);
        lib.queue.replace(List.of("t01"));
        return lib;
    }
    private void qualify(Library library, int day) {
        Library.Entry entry = library.queue.current();
        for (int i = 0; i <= 6; i++) {
            assertEquals(i == 6, library.history.observe(entry, 12000, 1000 * i, 1000 * i, 1000 * i, day));
        }
    }
    @Test public void offByDefaultRejectsJumpsSuspensionAndPausedTime() throws Exception {
        Library state = study();
        ListeningHistory h = state.history;
        Library.Entry e = state.queue.current();
        assertFalse(h.enabled());
        for (int i = 0; i <= 12; i++) assertFalse(h.observe(e, 12000, 1000*i, 1000*i, 1000*i, DAY));
        h.collect(true);
        assertFalse(h.observe(e, 12000, 0, 0, 0, DAY));
        assertFalse(h.observe(e, 12000, 8000, 500, 500, DAY));
        assertFalse(h.observe(e, 12000, 9000, 1500, 540, DAY));
        h.interrupt();
        assertFalse(h.observe(e, 12000, 10000, 2500, 1540, DAY));
        assertFalse(h.observe(e, 12000, 11000, 7500, 6540, DAY));
        assertFalse(h.observe(e, 12000, 0, 8500, 7540, DAY));
        h.collect(false);
        for (int i = 0; i <= 12; i++) assertFalse(h.observe(e, 12000, 1000*i, 1000*i, 1000*i, DAY));
        state.completed();
        assertEquals(0, h.count());
        assertTrue(h.finished(DAY).isEmpty());
        h.collect(true);
        qualify(state, DAY);
        assertEquals(1, h.count());
    }
    @Test public void thresholdPersistsAndDeduplicatesAcrossPauseReloadRepeatAndReset() throws Exception {
        Library state = study();
        state.history.collect(true);
        Library.Entry entry = state.queue.current();
        for (int i = 0; i <= 4; i++) assertFalse(state.history.observe(entry, 12000, 1000 * i, 1000 * i, 1000 * i, DAY));
        state.history.interrupt();
        Library resumed = Library.read(true, DiscoveryTest.study(), state.encode());
        assertFalse(resumed.history.enabled());
        resumed.history.collect(true);
        assertFalse(resumed.history.observe(entry, 12000, 4000, 21000, 21000, DAY));
        assertFalse(resumed.history.observe(entry, 12000, 5000, 22000, 22000, DAY));
        assertTrue(resumed.history.observe(entry, 12000, 6000, 23000, 23000, DAY));
        Library relaunch = Library.read(true, DiscoveryTest.study(), resumed.encode());
        assertFalse(relaunch.history.enabled());
        relaunch.history.collect(true);
        assertEquals(1, relaunch.history.count());
        assertFalse(relaunch.history.observe(entry, 12000, 7000, 24000, 24000, DAY));
        relaunch.completed();
        assertEquals(List.of("t01"), relaunch.history.finished(DAY));
        qualify(relaunch, DAY + 2);
        assertEquals(2, relaunch.history.evidence(DAY + 12).get("t01").count);
        assertEquals(10, relaunch.history.evidence(DAY + 12).get("t01").age);
        relaunch.hidden.add("t09");
        relaunch.history.clear();
        assertEquals(0, relaunch.history.count());
        assertTrue(relaunch.hidden.contains("t09"));
        assertTrue(relaunch.favourites.contains("t01"));
        assertEquals(1, relaunch.playlists.size());
    }
    @Test public void fourMinuteCapAndRetention() throws Exception {
        Library library = study();
        ListeningHistory h = library.history;
        h.collect(true);
        Library.Entry e = library.queue.current();
        for (int i = 0; i <= 240; i++) {
            assertEquals(i == 240, h.observe(e, 600_000, 1000*i, 1000*i, 1000*i, DAY));
        }
        h.finish(e);
        assertFalse(h.prune(DAY + 364));
        assertTrue(h.prune(DAY + 365));
        assertTrue(h.evidence(DAY + 365).isEmpty());
        for (int i = 0; i < 10_001; i++) {
            h.observe(e, 1000, 0, 0, 0, DAY);
            h.observe(e, 1000, 500, 500, 500, DAY);
            h.finish(e);
        }
        assertEquals(10_000, h.count());
        assertEquals(100, h.finished(DAY).size());
    }
    @Test public void localExportContainsOnlyGroupedDaysAndCompletion() throws Exception {
        Library library = study();
        library.history.collect(true);
        qualify(library, DAY);
        library.completed();
        qualify(library, DAY + 1);
        String text = new String(library.history.export(DAY + 1), java.nio.charset.StandardCharsets.UTF_8);
        assertFalse(text.contains(library.queue.current().id));
        assertFalse(text.contains(library.queue.current().uid));
        assertFalse(text.contains(library.current().title()));
        assertFalse(text.contains(library.current().artist()));
        assertFalse(text.contains(library.scope()));
        org.json.JSONArray recordings = new org.json.JSONObject(text).getJSONArray("playsByRecording");
        assertEquals(1, recordings.length());
        assertEquals(2, recordings.getJSONArray(0).length());
        assertEquals(2, recordings.getJSONArray(0).getJSONObject(0).length());
        assertTrue(recordings.getJSONArray(0).getJSONObject(0).getBoolean("finished"));
        assertFalse(recordings.getJSONArray(0).getJSONObject(1).getBoolean("finished"));
    }
    @Test public void actualSignalsAndHiddenTracksOnlyAffectThisLibrary() throws Exception {
        Library state = study();
        state.favourites.clear();
        assertTrue(state.suggestions(null, false, DAY).isEmpty());
        state.history.collect(true);
        qualify(state, DAY);
        List<Discovery.Hit> hits = state.suggestions(null, false, DAY);
        assertFalse(hits.isEmpty());
        String hidden = hits.get(0).track.id;
        state.hidden.add(hidden);
        Library reopened = Library.read(true, DiscoveryTest.study(), state.encode());
        assertTrue(reopened.hidden.contains(hidden));
        assertTrue(reopened.suggestions(null, false, DAY).stream().noneMatch(hit -> hit.track.id.equals(hidden)));
        reopened.history.clear();
        assertTrue(reopened.suggestions(null, false, DAY).isEmpty());
        Library device = Library.read(false, null, null);
        assertFalse(device.history.enabled());
        assertTrue(device.hidden.isEmpty());
    }
}
