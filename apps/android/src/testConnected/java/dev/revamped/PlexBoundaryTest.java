package dev.revamped;

import org.junit.Test;
import org.json.JSONException;
import java.util.*;

import static org.junit.Assert.*;
import static dev.revamped.PlexWire.*;

public class PlexBoundaryTest {
    @Test public void browserPinPollsUntilVerifiedAndRefreshPreservesHomeLock() throws Exception {
        SyntheticPlex f = new SyntheticPlex();
        PlexDevice.Challenge pin = f.device.begin(f.gate);
        assertEquals("app.plex.tv", pin.hostedPage().getHost());
        assertNull(pin.hostedPage().getQuery());
        f.notYet = true;
        assertNull(f.device.poll(f.gate, pin));
        assertFalse(f.saved());
        f.notYet = false;
        PlexDevice.Device approved = f.device.poll(f.gate, pin);
        assertEquals("7", approved.owner);
        assertTrue(f.saved());
        f.now += 7 * 86400;
        assertEquals(approved.owner, f.device.restore(f.gate).owner);
        assertTrue(f.renewed);
        assertFalse(f.stages.contains(Stage.RESOURCES));
        assertFalse(f.stages.contains(Stage.SECTIONS));
        f.refreshWrong = true;
        assertEquals(Kind.MISMATCH, assertThrows(Problem.class, () -> f.device.restore(f.gate)).kind);
        assertEquals(approved.owner, f.stored.owner);
    }
    @Test public void expiryCancellationAndRedirectionCannotMintSession() throws Exception {
        SyntheticPlex f = new SyntheticPlex();
        PlexDevice.Challenge ticket = f.device.begin(f.gate);
        f.now += 121;
        assertEquals(Kind.EXPIRED, assertThrows(Problem.class, () -> f.device.poll(f.gate, ticket)).kind);
        assertFalse(f.stages.contains(Stage.POLL));
        PlexDevice.Challenge renewed = f.device.begin(f.gate);
        f.redirect = Stage.OWNER;
        assertEquals(Kind.UNSAFE, assertThrows(Problem.class, () -> f.device.poll(f.gate, renewed)).kind);
        assertFalse(f.saved());
        f.redirect = null;
        f.cancel = Stage.OWNER;
        assertEquals(Kind.CANCELLED, assertThrows(Problem.class, () -> f.device.poll(f.gate, renewed)).kind);
        assertFalse(f.saved());
        assertFalse(f.stages.contains(Stage.DIRECTORY));
    }
    @Test public void missingProtectionDuplicateOrUnsafeXmlLocksHome() throws Exception {
        for (String invalid : List.of("{\"users\":[{\"id\":21}]}", "{\"users\":[" + SyntheticPlex.MEMBER +
                "," + SyntheticPlex.MEMBER + "]}", "{\"users\":[{\"id\":\"./21\",\"protected\":false}]}",
                "<!DOCTYPE profiles><MediaContainer/>", "<MediaContainer size=\"2\"><User id=\"21\" protected=\"0\"/></MediaContainer>")) {
            SyntheticPlex f = new SyntheticPlex();
            f.profiles = invalid;
            assertThrows(Problem.class, f::home);
            assertFalse(f.stages.contains(Stage.SWITCH));
            assertFalse(f.stages.contains(Stage.RESOURCES));
        }
    }
    @Test public void explicitProfilePinIsTransientAndVerificationMustMatch() throws Exception {
        SyntheticPlex f = new SyntheticPlex();
        f.profiles = "<MediaContainer size=\"1\"><User id=\"21\" title=\"Study listener\" protected=\"1\"/></MediaContainer>";
        f.selected = "<user id=\"21\" authenticationToken=\"synthetic-person\"/>";
        PlexHome home = f.home();
        assertFalse(f.stages.contains(Stage.RESOURCES));
        char[] bad = "9/99".toCharArray();
        assertEquals(Kind.LOCKED, assertThrows(Problem.class,
                () -> home.select(f.wire, f.gate, home.members.get(0), bad)).kind);
        assertArrayEquals(new char[4], bad);
        assertFalse(f.stages.contains(Stage.SWITCH));
        char[] entered = "2468".toCharArray();
        f.verifiedID = "7";
        Problem wrong = assertThrows(Problem.class, () -> home.select(f.wire, f.gate, home.members.get(0), entered));
        assertArrayEquals(new char[4], entered);
        assertEquals(Stage.VERIFY, wrong.stage);
        assertEquals(Kind.MISMATCH, wrong.kind);
        assertFalse(f.stages.contains(Stage.RESOURCES));
        f.verifiedID = "21";
        assertEquals("21", home.select(f.wire, f.gate, home.members.get(0), "2468".toCharArray()).person);
    }
    @Test public void switchFailureDoesNotBorrowOwnerOrRetryWithOtherCredentials() throws Exception {
        for (Stage stage : List.of(Stage.SWITCH, Stage.VERIFY, Stage.RESOURCES)) {
            SyntheticPlex f = new SyntheticPlex();
            f.deny = stage;
            assertEquals(stage, assertThrows(Problem.class, f::catalog).stage);
            assertEquals(1, Collections.frequency(f.stages, stage));
            assertFalse(f.stages.contains(Stage.IDENTITY));
            assertFalse(f.stages.contains(Stage.REFRESH));
            assertEquals(SyntheticPlex.BOOTSTRAP, f.stored.token);
        }
    }
    @Test public void resourceOriginsAndServerIdentityAreRequiredBeforeAnyPrivateRead() throws Exception {
        for (String invalid : List.of("http://synthetic.invalid", "https://someone@synthetic.invalid",
                "https://synthetic.invalid/../jump", "https://synthetic.invalid#fragment",
                "https://synthetic.invalid?other", "https://synthetic.invalid:70000", "https://plex.tv")) {
            assertNull(PlexWire.server(invalid));
        }
        SyntheticPlex f = new SyntheticPlex();
        f.machine = "other";
        assertEquals(Kind.MISMATCH, assertThrows(Problem.class, f::catalog).kind);
        assertFalse(f.stages.contains(Stage.SECTIONS));
        assertTrue(f.wire.receipts().stream().anyMatch(r -> r.stage == Stage.IDENTITY && r.disposition == Kind.MISMATCH));
    }
    @Test public void onlyServerGrantIsRediscoveredOnceAfterDenial() throws Exception {
        SyntheticPlex f = new SyntheticPlex();
        f.declinedReads = 1;
        assertEquals(2, f.catalog().library.tracks.size());
        assertEquals(2, Collections.frequency(f.stages, Stage.RESOURCES));
        assertEquals(2, Collections.frequency(f.stages, Stage.IDENTITY));
        assertFalse(f.stages.contains(Stage.REFRESH));
        SyntheticPlex rejected = new SyntheticPlex();
        rejected.deny = Stage.SECTIONS;
        assertEquals(Stage.SECTIONS, assertThrows(Problem.class, rejected::catalog).stage);
        assertEquals(2, Collections.frequency(rejected.stages, Stage.SECTIONS));
        assertFalse(rejected.stages.contains(Stage.CATALOG));
    }
    @Test public void sectionIsolationPaginationAndEmptyStatesRemainDistinct() throws Exception {
        SyntheticPlex f = new SyntheticPlex();
        f.malformedPage = true;
        assertEquals(Kind.INVALID, assertThrows(Problem.class, f::catalog).kind);
        f.malformedPage = false;
        f.returnedSection = "3";
        assertEquals(Kind.MISMATCH, assertThrows(Problem.class, f::catalog).kind);
        f.returnedSection = "4";
        f.noTracks = true;
        assertEquals(Kind.EMPTY, assertThrows(Problem.class, f::catalog).kind);
        f.noTracks = false;
        f.keyPath = "/library/parts/77/file.wav?x-plex-token=invalid";
        assertEquals(Kind.UNSAFE, assertThrows(Problem.class, f::catalog).kind);
        assertFalse(f.stages.contains(Stage.PLAYBACK));
    }
    @Test public void directPlayerOnlyAcceptsFreshSamePartAndMatchingBoundedRanges() throws Exception {
        SyntheticPlex f = new SyntheticPlex();
        PlexCatalog catalog = f.catalog();
        Track track = catalog.library.tracks.values().iterator().next();
        assertTrue(track.remote);
        assertTrue(catalog.library.connected);
        assertThrows(JSONException.class, catalog.library::encode);
        assertThrows(JSONException.class, track::json);
        f.replaced = true;
        assertEquals(Kind.MISMATCH, assertThrows(Problem.class, () -> catalog.authorize(f.gate, track)).kind);
        f.replaced = false; f.itemSection = "2";
        assertEquals(Kind.MISMATCH, assertThrows(Problem.class, () -> catalog.authorize(f.gate, track)).kind);
        f.itemSection = "4";
        f.decision = "transcode";
        assertEquals(Kind.UNSUPPORTED, assertThrows(Problem.class, () -> catalog.authorize(f.gate, track)).kind);
        assertFalse(f.stages.contains(Stage.PLAYBACK));
        f.decision = "directplay";
        Gate listening = new Gate();
        PlexCatalog.Stream stream = catalog.authorize(listening, track);
        assertEquals(f.tone.length, stream.length());
        byte[] data = new byte[512];
        assertEquals(122, stream.read(900, data, 3, 122));
        assertArrayEquals(Arrays.copyOfRange(f.tone, 900, 1022), Arrays.copyOfRange(data, 3, 125));
        assertEquals(0, stream.read(0, data, 0, 0));
        assertEquals(3, stream.read(stream.length() - 3, data, 0, 12));
        assertEquals(-1, stream.read(stream.length(), data, 0, 12));
        f.truncated = true;
        assertEquals(Kind.INVALID, assertThrows(Problem.class, () -> stream.read(0, data, 0, 7)).kind);
        f.truncated = false;
        f.rangeIgnored = true;
        assertEquals(Kind.CANCELLED, assertThrows(Problem.class, () -> stream.read(0, data, 0, 7)).kind);
        PlexCatalog.Stream retry = catalog.authorize(new Gate(), track);
        assertEquals(Kind.INVALID, assertThrows(Problem.class, () -> retry.read(0, data, 0, 7)).kind);
        stream.close();
        int before = f.stages.size();
        assertEquals(Kind.CANCELLED, assertThrows(Problem.class, () -> stream.read(0, data, 0, 7)).kind);
        assertEquals(before, f.stages.size());
    }
    @Test public void artworkBelongsToTheRecordingAndServerCannotBeUsedForDownloads() throws Exception {
        SyntheticPlex f = new SyntheticPlex();
        PlexServer server = f.server();
        for (String wrong : List.of("https://synthetic.invalid/proxy", "/library/metadata/999/thumb/777",
                "/library/metadata/40/thumb/1234?access=denied", "/library/parts/77/file.wav")) {
            f.thumb = wrong;
            PlexCatalog catalog = PlexCatalog.open(server, server.music(f.gate).get(0), f.gate);
            Track track = catalog.library.tracks.values().iterator().next();
            assertNull(catalog.artwork(f.gate, track));
        }
        assertFalse(f.stages.contains(Stage.ARTWORK));
        for (String wrong : List.of(SyntheticPlex.KEY + "?download=1", "/library/metadata/40/thumb",
                SyntheticPlex.KEY + "?X-Plex-Token=synthetic", "//synthetic.invalid/parts/77", SyntheticPlex.KEY)) {
            assertEquals(Kind.UNSAFE, assertThrows(Problem.class, () ->
                    server.read(f.gate, Stage.PLAYBACK, wrong, Collections.emptyMap())).kind);
        }
        assertFalse(f.stages.contains(Stage.PLAYBACK));
    }
    @Test public void rejectionEvidenceContainsOnlyStageDispositionAndStatus() throws Exception {
        org.json.JSONArray evidence = new org.json.JSONArray();
        for (Stage stage : List.of(Stage.DIRECTORY, Stage.SWITCH, Stage.VERIFY, Stage.RESOURCES,
                Stage.IDENTITY, Stage.SECTIONS, Stage.CATALOG, Stage.ITEM, Stage.DECISION, Stage.ARTWORK, Stage.PLAYBACK)) {
            SyntheticPlex f = new SyntheticPlex();
            f.deny = stage;
            Problem error = assertThrows(Problem.class, () -> {
                PlexCatalog catalog = f.catalog();
                Track sample = catalog.library.tracks.values().iterator().next();
                if (stage == Stage.ARTWORK) catalog.artwork(f.gate, sample);
                else catalog.authorize(f.gate, sample).read(0, new byte[64], 0, 64);
            });
            assertEquals(stage, error.stage);
            assertEquals(Kind.DENIED, error.kind);
            List<Receipt> journal = f.wire.receipts();
            Receipt event = journal.get(journal.size() - 1);
            assertEquals(401, event.status);
            assertEquals(stage, event.stage);
            assertEquals(Kind.DENIED, event.disposition);
            assertFalse(f.stages.contains(Stage.REFRESH));
            int attempts = Collections.frequency(f.stages, stage);
            boolean renew = stage == Stage.SECTIONS || stage == Stage.CATALOG || stage == Stage.ITEM ||
                    stage == Stage.DECISION || stage == Stage.ARTWORK;
            assertEquals(renew ? 2 : 1, attempts);
            evidence.put(new org.json.JSONObject().put("stage", event.stage.name()).put("status", event.status)
                    .put("expected", Kind.DENIED.name()).put("observed", event.disposition.name())
                    .put("attempts", attempts));
        }
        String dir = System.getProperty("study.output");
        if (dir != null) java.nio.file.Files.writeString(java.nio.file.Path.of(dir, "rejections.json"), evidence.toString(2));
    }
    @Test public void largeCatalogBoundsPagingAndSnapshotsRankingSignalsBeforeDispatch() throws Exception {
        SyntheticPlex f = new SyntheticPlex();
        f.trackCount = 50_001;
        assertEquals(Kind.UNSUPPORTED, assertThrows(Problem.class, f::catalog).kind);
        assertEquals(1, Collections.frequency(f.stages, Stage.CATALOG));
        f.stages.clear();
        f.trackCount = 50_000;
        long start = System.nanoTime();
        Library library = f.catalog().library;
        long opened = System.nanoTime();
        assertEquals(50_000, library.tracks.size());
        assertEquals(250, Collections.frequency(f.stages, Stage.CATALOG));
        assertTrue(library.suggestions(null, false, 20000).isEmpty());
        long cold = System.nanoTime();
        List<Track> catalog = new ArrayList<>(library.tracks.values());
        assertEquals(catalog.get(0).scopeKey(), catalog.get(1).scopeKey());
        assertNotEquals(catalog.get(0).scopeKey(), catalog.get(9).scopeKey());
        for (int i = 0; i < catalog.size(); i += 509) library.favourites.add(catalog.get(i).id);
        long requested = System.nanoTime();
        var immutable = library.mixRequest(null, false, 20000);
        long captured = System.nanoTime();
        library.favourites.clear();
        assertTrue(library.suggestions(null, false, 20000).isEmpty());
        long[] samples = new long[5];
        for (int i = 0; i < samples.length; i++) {
            long before = System.nanoTime();
            List<Discovery.Hit> ranked = immutable.get();
            samples[i] = System.nanoTime() - before;
            assertEquals(8, ranked.size());
            assertEquals(8, ranked.stream().map(hit -> hit.track.id).distinct().count());
        }
        assertFalse(f.stages.contains(Stage.ITEM));
        assertFalse(f.stages.contains(Stage.PLAYBACK));
        Arrays.sort(samples);
        String dir = System.getProperty("study.output");
        if (dir != null) java.nio.file.Files.writeString(java.nio.file.Path.of(dir, "scale.json"),
                new org.json.JSONObject().put("environment", "Linux JVM synthetic fixture")
                        .put("rows", library.tracks.size()).put("pages", Collections.frequency(f.stages, Stage.CATALOG))
                        .put("overLimit", "REJECTED").put("openUs", (opened - start) / 1000)
                        .put("noSignalsUs", (cold - opened) / 1000).put("snapshotUs", (captured - requested) / 1000)
                        .put("rankMedianUs", samples[2] / 1000).put("samples", samples.length).toString(2));
    }
    @Test public void selectedCatalogueClaimsAreBoundToOneProfileAndOneAudioStream() throws Exception {
        SyntheticPlex peer = new SyntheticPlex();
        peer.catalogueTags = "\"contentRating\":\"Explicit\",\"userRating\":9.0," +
                "\"Genre\":[{\"tag\":\"Unknown genre\"},{\"tag\":\"Electronic\"}],";
        peer.cataloguePart = "\"Stream\":[{\"streamType\":1},{\"streamType\":2,\"samplingRate\":44100," +
                "\"bitDepth\":16,\"codec\":\"pcm_s16le\",\"bitrate\":706}],";
        Library profile = peer.catalog().library;
        Track source = profile.tracks.values().iterator().next();
        assertEquals("Electronic",source.genre);
        assertTrue(source.explicit); assertEquals(9,source.rating);
        assertEquals(44100,source.labelRate); assertEquals(16,source.sourceBits);
        assertEquals(0,source.sourceRate); // A catalogue value must not reconfigure the active DSP.
        assertEquals("Explicit · PCM · 16-bit · 44.1 kHz",new SongLabels(true,true,true).format(source));
        assertTrue(profile.suggestions(null,false,20000).stream().anyMatch(
                hit -> hit.track == source && hit.reason.equals("Rated highly in this library")));
        assertNull(new SyntheticPlex().catalog().library.selectionRequest(null,source,false,20000,true));
        assertThrows(JSONException.class,source::json);
        SyntheticPlex malformed = new SyntheticPlex();
        malformed.catalogueTags = "\"contentRating\":1,\"userRating\":8.5,";
        malformed.cataloguePart = "\"Stream\":[{\"streamType\":2,\"samplingRate\":44100}," +
                "{\"streamType\":2,\"samplingRate\":48000}],";
        Track other = malformed.catalog().library.tracks.values().iterator().next();
        assertFalse(other.explicit); assertEquals(0,other.rating); assertEquals(0,other.labelRate);
        assertEquals("",new SongLabels(true,false,true).format(other));
    }

    @Test public void differentSessionCannotReplayCatalogReferenceAndJournalIsBounded() throws Exception {
        SyntheticPlex f = new SyntheticPlex();
        PlexCatalog first = f.catalog();
        Track stale = first.library.tracks.values().iterator().next();
        PlexCatalog next = f.catalog();
        int before = f.stages.size();
        assertEquals(Kind.LOCKED, assertThrows(Problem.class, () -> next.authorize(f.gate, stale)).kind);
        assertEquals(before, f.stages.size());
        f.art = new byte[]{1};
        Track current = next.library.tracks.values().iterator().next();
        for (int i = 0; i < 100; i++) assertArrayEquals(f.art, next.artwork(new Gate(), current));
        assertEquals(64, f.wire.receipts().size());
        f.wire.reset();
        assertTrue(f.wire.receipts().isEmpty());
    }
}
