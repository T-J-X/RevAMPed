package dev.revamped;

import java.io.*;
import java.nio.charset.StandardCharsets;
import java.nio.file.*;
import java.util.*;
import java.util.concurrent.atomic.AtomicInteger;
import org.json.*;
import org.junit.Test;
import static org.junit.Assert.*;

public class SearchContractTest {
    @Test public void matchesTheWholeSharedSearchContractInSourceOrder() throws Exception {
        JSONObject contract;
        try (InputStream file = getClass().getResourceAsStream("/search-v1.json")) {
            assertNotNull(file);
            contract = new JSONObject(new String(file.readAllBytes(), StandardCharsets.UTF_8));
        }
        assertEquals(1, contract.getInt("schemaVersion"));
        assertEquals(TagSearch.BYTES, contract.getInt("maxUTF8Bytes"));
        assertEquals(TagSearch.LIMIT, contract.getInt("maxTerms"));
        LinkedHashMap<String, TagSearch.Tags> rows = new LinkedHashMap<>();
        JSONArray records = contract.getJSONArray("tracks");
        for (int i = 0; i < records.length(); i++) {
            JSONObject t = records.getJSONObject(i);
            rows.put(t.getString("id"), new TagSearch.Tags(t.optString("title"), t.optString("artist"),
                    t.optString("album"), t.optString("genre"), t.optInt("year"), t.optString("codec"),
                    t.optString("container")));
        }
        JSONArray vectors = contract.getJSONArray("vectors");
        assertEquals(24, vectors.length());
        JSONArray outcomes = new JSONArray();
        for (int i = 0; i < vectors.length(); i++) {
            JSONObject vector = vectors.getJSONObject(i);
            TagSearch matcher = TagSearch.parse(vector.getString("query"));
            JSONArray expected = vector.getJSONArray("matches");
            List<String> wanted = new ArrayList<>(), actual = new ArrayList<>();
            for (int j = 0; j < expected.length(); j++) wanted.add(expected.getString(j));
            for (Map.Entry<String, TagSearch.Tags> row : rows.entrySet()) {
                if (matcher.matches(row.getValue())) actual.add(row.getKey());
            }
            assertEquals("Vector " + (i + 1), wanted, actual);
            outcomes.put(new JSONObject().put("index", i + 1).put("orderedMatches", actual.size()));
        }
        String folder = System.getProperty("study.output");
        if (folder != null) Files.writeString(Path.of(folder, "search-vectors.json"), outcomes.toString(2));
    }

    @Test public void boundedQueryRetainsLiteralPrefixesAndNeverCombinesFieldsInsideAPhrase() {
        TagSearch.Tags row = new TagSearch.Tags("missing:Snow", "Cafe\u0301　Arcade",
                "Night　Rooms", "Modern jazz", 2026, "flac", "ogg");
        assertTrue(TagSearch.parse("missing:Snow").matches(row));
        assertTrue(TagSearch.parse("ＡＲＴＩＳＴ:“ＣＡＦÉ   arcade” album:night").matches(row));
        assertFalse(TagSearch.parse("“arcade night”").matches(row));
        assertTrue(TagSearch.parse("snow arcade night").matches(row));
        assertFalse(TagSearch.parse("year:2026-2000").matches(row));
        assertFalse(TagSearch.parse("year:2026-").matches(row));
        assertFalse(TagSearch.parse("year:-2026").matches(row));
        assertFalse(TagSearch.parse("year:02026").matches(row));
        assertFalse(TagSearch.parse("artist:").matches(row));
        assertTrue(TagSearch.parse("year:2026-2026").matches(row));
        assertFalse(TagSearch.parse("codec:ogg").matches(row));
        assertTrue(TagSearch.parse("format:ogg").matches(row));
        assertTrue(TagSearch.parse("snow ".repeat(32)).matches(row));
        assertNotNull(TagSearch.parse("snow ".repeat(33)).error);
        assertNull(TagSearch.parse("é".repeat(256)).error);
        assertNotNull(TagSearch.parse("é".repeat(257)).error);
        assertNotNull(TagSearch.parse("\ud83d\udc9c".repeat(129)).error);
        assertFalse(TagSearch.parse("x".repeat(513)).matches(row));
    }
    @Test public void knownTagsExcludeMissingValuesPathsAndPlaceholders() throws Exception {
        JSONObject source = new JSONObject().put("id", "a".repeat(64)).put("durationMs", 10)
                .put("bytes", 1024).put("albumID", "non-display-identity").put("artistID", "non-display-name")
                .put("art", new JSONArray(List.of("#000000", "#000000", "#000000")));
        Track missing = new Track(source, false);
        assertEquals("Unknown artist", missing.artist());
        for (String query : List.of("unknown", "untitled", "non-display", "aaaaaaaaaa", "year:0", "format:mp3", "title:recording")) {
            assertFalse(TagSearch.parse(query).matches(missing.tags));
        }
        Track local = new Track(source.put("codec", "audio/flac").put("container", "ogg"), false);
        assertTrue(TagSearch.parse("codec:flac format:ogg").matches(local.tags));
        assertFalse(TagSearch.parse("codec:ogg").matches(local.tags));
        assertEquals("ogg", new Track(local.json(), false).container);
        Track wrapped = new Track(source.put("codec", ""), false);
        assertFalse(TagSearch.parse("codec:ogg").matches(wrapped.tags));
        assertTrue(TagSearch.parse("format:ogg").matches(wrapped.tags));
        assertEquals("PCM", TagSearch.audioTag("audio/raw"));
        assertEquals("", PersonalImport.container("unknown"));
        assertEquals("MP4", PersonalImport.container("audio/mp4"));
    }
    @Test public void frozenEditionRetainsOrderAndDuplicateRowsWithNoCrossRecordingMatch() throws Exception {
        Library lib = Library.read(true, DiscoveryTest.study(), null);
        Library.Playlist live = lib.playlists.values().iterator().next();
        String reason = "playlist/" + live.key;
        List<String> order = List.copyOf(live.ids());
        lib.pins.put(reason, order);
        lib.savedNames.put(reason, live.name);
        for (String id : order) lib.digests.put(id, "a".repeat(64));
        live.rename("Altered");
        live.entries.clear();
        live.append(List.of("t03"),false);
        LibrarySearch.Edition saved = LibrarySearch.Edition.get(lib, live.key,true);
        assertEquals("Night train", saved.name);
        assertTrue(saved.snapshot);
        assertEquals(order, Library.ids(saved.entries));
        assertNotEquals(saved.entries.get(0).uid, saved.entries.get(2).uid);
        LibrarySearch.Result repeated = LibrarySearch.Source.within(lib, saved).filter(TagSearch.parse("title:first"), () -> true);
        assertEquals(List.of("t01","t01"), repeated.ids());
        assertEquals(2, repeated.positions.cardinality());
        assertTrue(repeated.positions.get(0) && repeated.positions.get(2));
        LibrarySearch.Source downloads = LibrarySearch.Source.browse(lib, true, false, true);
        assertTrue(downloads.filter(TagSearch.parse("first relay"), () -> true).collections.isEmpty());
        assertEquals(1, downloads.filter(TagSearch.parse("title:first"), () -> true).collections.size());
        assertEquals(1, downloads.filter(TagSearch.parse("night train"), () -> true).collections.size());
        assertTrue(downloads.filter(TagSearch.parse("altered"), () -> true).collections.isEmpty());
        lib.damaged.add("t07");
        LibrarySearch.Edition partial = LibrarySearch.Edition.get(lib, live.key, true);
        assertEquals(4, partial.total);
        assertEquals(3, partial.entries.size());
        assertEquals(3, partial.ordinal(1));
        lib.damaged.clear();
        lib.playlists.clear();
        Library restored = Library.read(true, DiscoveryTest.study(), lib.encode());
        assertEquals("Night train", LibrarySearch.Edition.get(restored, live.key, true).name);
        assertNull(LibrarySearch.Edition.get(restored, live.key, false));
        assertEquals(order, Library.ids(LibrarySearch.Edition.get(restored, live.key, true).entries));
    }

    @Test public void orderedScanCancelsAndRetainedQueueCannotDowngradeAfterReload() throws Exception {
        Library lib = Library.read(true, DiscoveryTest.study(), null);
        List<String> batch = List.of("t01","t07","t01");
        String digest = "a".repeat(64);
        lib.pins.put("playlist/frozen",batch);
        for (String id : batch) lib.digests.put(id, digest);
        lib.queue.replace(batch, lib.savedEdition(batch));
        Library restored = Library.read(true, DiscoveryTest.study(), lib.encode());
        assertEquals(digest, restored.queue.current().savedDigest);
        assertTrue(restored.available(restored.queue.current()));
        restored.digests.put("t01","b".repeat(64));
        assertFalse(restored.available(restored.queue.current()));
        restored.digests.remove("t01");
        assertFalse(restored.available(restored.queue.current()));
        assertNull(restored.savedEdition(batch));
        LibrarySearch.Source scope = new LibrarySearch.Source();
        scope.records.addAll(Collections.nCopies(50_000, lib.current()));
        AtomicInteger checks = new AtomicInteger();
        assertNull(scope.filter(TagSearch.parse("title:first"), () -> checks.incrementAndGet() < 3));
        assertEquals(3, checks.get());
        assertEquals(50000, scope.filter(TagSearch.parse("title:first codec:pcm format:wav"), () -> true).records.size());
    }
}
