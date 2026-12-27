package dev.revamped;

import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.*;
import java.util.*;
import java.util.function.Supplier;
import org.json.*;
import org.junit.Test;
import static org.junit.Assert.*;

/** Probe the actual JNI input adapter using only invented metadata. */
public class MixEligibilityTest {
    private static final int DAY = 20000;
    private static final String SCOPE = "a".repeat(64);
    private static int[] packed(JSONArray matrix) {
        List<Integer> numbers = new ArrayList<>();
        for (int i = 0; i < matrix.length(); i++) {
            JSONArray row = matrix.getJSONArray(i);
            for (int col = 0; col < row.length(); col++) numbers.add(row.getInt(col));
        }
        return numbers.stream().mapToInt(Integer::intValue).toArray();
    }
    private static void evidence(String file, JSONObject data) throws Exception {
        String dir = System.getProperty("study.output");
        if (dir != null) Files.writeString(Path.of(dir,file+".json"), data.toString(2));
    }
    private static Library study() throws Exception {
        return Library.read(true, DiscoveryTest.study(), null);
    }
    private static List<String> ids(Discovery.Selection selection) {
        List<String> ids = new ArrayList<>();
        for (Discovery.Hit hit : selection.hits) {
            assertFalse(hit.reason.isEmpty());
            ids.add(hit.track.id);
        }
        assertEquals(ids.size(), new HashSet<>(ids).size());
        return ids;
    }
    private static Discovery.Selection around(Library library, Track anchor, boolean offline) {
        Supplier<Discovery.Selection> request = library.selectionRequest(null, anchor, offline, DAY, true);
        return request == null ? Discovery.Selection.EMPTY : request.get();
    }

    @Test public void sharedVectorsMatchCThroughJNI() throws Exception {
        try (InputStream file = getClass().getResourceAsStream("/discovery-vectors-v1.json")) {
            assertNotNull(file);
            JSONObject contract = new JSONObject(new String(file.readAllBytes(), StandardCharsets.UTF_8));
            JSONArray cases = contract.getJSONArray("cases");
            int rejected = 0;
            assertEquals(8, cases.length());
            for (int i = 0; i < cases.length(); i++) {
                JSONObject test = cases.getJSONObject(i);
                int[] raw = Discovery.rank(packed(test.getJSONArray("rows")),test.getInt("options"),test.getInt("limit"));
                if (test.optBoolean("invalid")) { assertNull(test.getString("name"), raw); rejected++; }
                else assertArrayEquals(test.getString("name"), packed(test.getJSONArray("expected")), raw);
            }
            evidence("discovery-contract", new JSONObject().put("vectors", cases.length()).put("rejected", rejected));
        }
    }

    @Test public void sharedCoreRotatesBeyondTheFirstHalfAndDiversifiesCompilations() throws Exception {
        int[] data = new int[5001 * 8];
        for (int i = 0; i <= 5000; i++) {
            int start = i * 8;
            data[start] = i + 1; data[start + 1] = i + 1; data[start + 2] = i + 1;
            data[start + 3] = 1; data[start + 5] = i == 0 ? 2 : 0; data[start + 7] = -1;
        }
        Set<Integer> reached = new HashSet<>();
        int second = 0;
        for (int day = DAY; day < DAY + 365; day++) {
            int[] picks = Discovery.rank(data, (day << 2) | 2, 12);
            assertEquals(48, picks.length);
            for (int i = 0; i < 48; i += 4) {
                assertEquals(3,picks[i+1]); assertEquals(0,picks[i+2]);
                reached.add(picks[i]);
                if (picks[i] > 2500) second++;
            }
        }
        assertTrue(reached.size() > 2200);
        assertTrue(second > 1600 && second < 2750);
        for (int i = 1; i <= 5000; i++) {
            data[i * 8 + 1] = 2;
            data[i * 8 + 2] = i < 4977 ? 2 : i;
        }
        int[] picks = Discovery.rank(data,(DAY << 2) | 2,12);
        Set<Integer> albums = new HashSet<>();
        for (int i = 0; i < picks.length; i += 4) albums.add(data[picks[i] * 8 + 2]);
        assertEquals(12, albums.size());
        evidence("discovery-rotation", new JSONObject().put("candidates",5000).put("days",365)
                .put("distinctRecordings",reached.size()).put("secondHalfPicks",second).put("albums",albums.size()));
    }

    @Test public void selectedSongOnlyExcludesPastCurrentFutureAndHiddenAndIsOrderIndependent() throws Exception {
        Library l = study();
        Track anchor = l.tracks.get("t01");
        l.favourites.add("t16");
        l.queue.replace(List.of("t02","t01","t07","t07","t10"));
        l.queue.advance(true);
        l.hidden.add("t08"); l.unavailable.add("t13"); l.damaged.add("t14");
        Discovery.Selection selected = around(l, anchor, false);
        assertEquals(Discovery.Basis.SONG, selected.basis);
        Set<String> actual = new HashSet<>(ids(selected));
        assertEquals(Set.of("t03","t09","t11","t12","t15"), actual);
        for (Discovery.Hit hit : selected.hits) {
            assertSame(anchor, hit.anchor);
            assertTrue(Set.of(1,2,3).contains(hit.relation));
        }
        List<Track> reversed = new ArrayList<>(l.tracks.values());
        Collections.reverse(reversed);
        l.tracks.clear();
        for (Track t : reversed) l.tracks.put(t.id,t);
        assertEquals(ids(selected),ids(around(l, anchor,false)));
        assertTrue(around(l,study().tracks.get(anchor.id),false).empty());
        l.tracks.remove(anchor.id);
        assertTrue(around(l,anchor,false).empty());
        assertEquals(5,l.queue.entries.size()); assertEquals(0,l.history.count());
    }

    @Test public void dailyFallbackUsesCredibleCurrentAndAuthoredPlaylistsWithoutFakingListening() throws Exception {
        Library l = study();
        l.favourites.clear(); l.favourites.add("t16");
        l.queue.replace(List.of("t01","t03"));
        l.pins.put("album/mix", List.of("t02","t03"));
        l.digests.put("t02","1".repeat(64)); l.digests.put("t03","2".repeat(64));
        assertTrue(l.suggestions(null,true,DAY).isEmpty());
        Discovery.Selection daily = l.selectionRequest(null,null,true,DAY,true).get();
        assertEquals(Discovery.Basis.CURRENT,daily.basis);
        assertEquals(List.of("t02"),ids(daily));
        assertTrue(around(l,l.current(),true).empty());
        l.queue.replace(List.of());
        daily = l.selectionRequest(null,null,true,DAY,true).get();
        assertEquals(Discovery.Basis.LISTS,daily.basis);
        assertEquals(Set.of("t02","t03"),new HashSet<>(ids(daily)));
        l.playlists.clear(); l.favourites.clear();
        assertNull(l.selectionRequest(null,null,false,DAY,true));
        assertEquals(0,l.history.count());
    }

    private static Track source(int n, String artist, String album, String genre, int rating) {
        return new Track(new JSONObject().put("id",String.format(Locale.ROOT,"%064x",n))
                .put("artistID","compilation").put("artist",artist).put("album",album).put("albumID","a"+n)
                .put("genre",genre).put("title","Invented study "+n).put("rating",rating)
                .put("durationMs",12000).put("bytes",512).put("art",new JSONArray(List.of("#101426","#521776","#124680"))),
                false,SCOPE);
    }
    @Test public void compilationCreditsUnknownTagsRatingsAndDifferentLibrariesRemainDistinct() throws Exception {
        Library l = new Library(false,SCOPE);
        Track low = source(1,"Performer A","Album A","Unknown Genre",2);
        Track same = source(2,"Performer A","Album B","Unknown",0);
        Track other = source(3,"Performer B","Album C","",10);
        Track lower = source(4,"Performer A","Album C","",1);
        for (Track track : List.of(low,same,other,lower)) l.tracks.put(track.id,track);
        l.rated = true;
        assertEquals(List.of(same.id),ids(around(l,low,false)));
        assertEquals(2,low.rating); assertTrue(l.favourites.isEmpty());
        Discovery.Selection personal = l.selectionRequest(null,null,false,DAY,true).get();
        assertEquals(List.of(other.id),ids(personal));
        assertEquals("Rated highly in this library",personal.hits.get(0).reason);
        l.favourites.add(lower.id);
        assertEquals(Set.of(same.id,lower.id),new HashSet<>(ids(around(l,low,false))));
        l.hidden.add(low.id);
        assertTrue(around(l,low,false).empty());
        l.hidden.clear();
        Track unknownA=source(5,"Unknown artist","","Unknown genre",0);
        Track unknownB=source(6,"Unknown artist","","unknown",0);
        l.tracks.put(unknownA.id,unknownA);l.tracks.put(unknownB.id,unknownB);
        assertTrue(around(l,unknownA,false).empty());
        Track miss=source(7,"","","",0);
        Track miss2=source(8,"","","",0);
        l.tracks.put(miss.id,miss);l.tracks.put(miss2.id,miss2);
        assertTrue(around(l,miss,false).empty());
        l.tracks.put("foreign",study().tracks.get("t01"));
        assertTrue(around(l,low,false).empty());
    }

    @Test public void genreFoldsAndPlaylistSuggestionsOmitAllQueueOccurrences() throws Exception {
        Library l = new Library(false,SCOPE);
        Track anchor = source(1,"A","Album A","Électronique",0);
        Track other = source(2,"B","Album B","electronique",0);
        l.tracks.put(anchor.id,anchor);l.tracks.put(other.id,other);
        assertEquals(3,around(l,anchor,false).hits.get(0).relation);
        Library.Playlist list = l.create("Two signals", List.of(anchor.id,anchor.id));
        assertEquals(1,l.suggestions(list,false,DAY).size());
        l.queue.replace(List.of(other.id,anchor.id)); l.queue.advance(true);
        assertTrue(l.suggestions(list,false,DAY).isEmpty());
        assertTrue(Discovery.suggestions(List.of(anchor,source(1,"Wrong","","",0),other),
                Set.of(),Set.of(anchor.id),Set.of(),Set.of(),Set.of(),false,DAY,12).isEmpty());
        assertThrows(IllegalArgumentException.class,() -> Discovery.suggestions(Collections.nCopies(250001,anchor),
                Set.of(),Set.of(anchor.id),Set.of(),Set.of(),Set.of(),false,DAY,12));
    }
}
