package dev.revamped;

import static org.junit.Assert.*;

import org.json.JSONArray;
import org.json.JSONObject;
import org.junit.Test;

import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.util.*;

public class DiscoveryTest {
    static String study() throws Exception {
        try (InputStream file = DiscoveryTest.class.getResourceAsStream("/study-v1.json")) {
            return new String(file.readAllBytes(), StandardCharsets.UTF_8);
        }
    }

    @Test public void scopeSignalsDoNotLeakAcrossQueries() throws Exception {
        JSONObject input = new JSONObject(study());
        JSONArray json = input.getJSONArray("tracks");
        List<Track> tracks = new ArrayList<>();
        for (int i = 0; i < json.length(); i++) tracks.add(new Track(json.getJSONObject(i), true));
        Set<String> empty = Collections.emptySet();
        List<Discovery.Hit> hits = Discovery.suggestions(tracks, Set.of("t01"), empty,
                Set.of("t01"), Set.of("t02"), empty, false, 20000, 8);
        assertFalse(hits.isEmpty());
        assertTrue(hits.stream().noneMatch(hit -> hit.track.id.equals("t01") || hit.track.id.equals("t02")));
        assertTrue(hits.stream().allMatch(hit -> !hit.reason.isEmpty()));
        assertTrue(Discovery.suggestions(tracks, empty, empty, empty, empty, empty, false, 20000, 8).isEmpty());
        List<Discovery.Hit> offline = Discovery.suggestions(tracks, empty, Set.of("t01"), empty,
                empty, Set.of("t03", "t01"), true, 20000, 8);
        assertEquals(1, offline.size());
        assertEquals("t03", offline.get(0).track.id);
        assertEquals("Also on After the light", offline.get(0).reason);
    }

    @Test public void jniRejectsMalformedSnapshots() {
        assertNull(Discovery.rank(null, 0, 5));
        assertNull(Discovery.rank(new int[7], 0, 2));
        assertNull(Discovery.rank(new int[8], 0, 2));
        assertNull(Discovery.rank(new int[8], 0, 51));
        int[] single = {1,0,0,0,0,1,0,-1};
        assertArrayEquals(new int[] {0,4,0,68}, Discovery.rank(single, 0, 1));
        assertNull(Discovery.rank(single, -1, 1));
    }
}
