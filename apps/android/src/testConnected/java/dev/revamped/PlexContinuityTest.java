package dev.revamped;

import java.util.*;
import org.junit.Test;
import static dev.revamped.PlexWire.*;
import static org.junit.Assert.*;

/** Exercise the catalog and decoder-facing contract against deterministic, generated PCM. */
public class PlexContinuityTest {
    private static Track first(PlexCatalog catalog) {
        return catalog.library.tracks.values().iterator().next();
    }
    private static void rejected(SyntheticPlex f, PlexCatalog.Stream stream, Kind reason) {
        byte[] bytes = new byte[19];
        Arrays.fill(bytes, (byte)0x5a);
        byte[] sentinel = bytes.clone();
        int calls = f.stages.size();
        assertEquals(reason, assertThrows(Problem.class, () -> stream.read(31, bytes, 2, 15)).kind);
        assertArrayEquals(sentinel, bytes);
        assertEquals(Kind.CANCELLED, assertThrows(Problem.class, () -> stream.read(0, bytes, 0, 1)).kind);
        assertArrayEquals(sentinel, bytes);
        assertEquals(calls + 1, f.stages.size());
    }

    @Test public void conditionalSeeksAndReopeningKeepOneFileVersion() throws Exception {
        SyntheticPlex f = new SyntheticPlex();
        PlexCatalog catalog = f.catalog();
        Track track = first(catalog);
        PlexCatalog.Stream source = catalog.authorize(new Gate(), track);
        byte[] bytes = new byte[32];
        assertEquals(32, source.read(512, bytes, 0, bytes.length));
        assertArrayEquals(Arrays.copyOfRange(f.tone, 512, 544), bytes);
        assertNull(f.conditional);
        String firstVersion = f.entityTag;
        assertEquals(32, source.read(0, bytes, 0, bytes.length));
        assertArrayEquals(Arrays.copyOf(f.tone, 32), bytes);
        assertEquals(firstVersion, f.conditional);
        source.close();
        PlexCatalog.Stream reopened = catalog.authorize(new Gate(), track);
        f.entityTag = "\"tone-v2\"";
        f.tone[42] ^= 1;
        rejected(f, reopened, Kind.VERSION);
        assertEquals(firstVersion, f.conditional);
        rejected(f, catalog.authorize(new Gate(), track), Kind.VERSION);
        assertEquals(firstVersion, f.conditional);
    }

    @Test public void firstReadRequiresOneStrongValidatorAndAnAudioResponse() throws Exception {
        SyntheticPlex f = new SyntheticPlex();
        PlexCatalog catalog = f.catalog();
        for (String tag : new String[]{null, "", "W/\"v1\"", "*", "no-quotes", "\"a\", \"b\"",
                "\"a\r\nb\"", "\"one two\"", "\"\"", "\"" + "x".repeat(256) + "\""}) {
            f.entityTag = tag;
            rejected(f, catalog.authorize(new Gate(), first(catalog)), Kind.VERSION);
            assertNull(f.conditional);
        }
        f.entityTag = "\"tone-v1\"";
        for (String type : new String[]{"text/html", "application/vnd.apple.mpegurl", "audio/x-mpegurl", "audio/x-scpls"}) {
            f.contentType = type;
            rejected(f, catalog.authorize(new Gate(), first(catalog)), Kind.INVALID);
        }
    }

    @Test public void failedPreconditionAndMissingWeakOrChangedHeadersNeverCopy() throws Exception {
        SyntheticPlex f = new SyntheticPlex();
        PlexCatalog catalog = f.catalog();
        Track track = first(catalog);
        String firstVersion = f.entityTag;
        PlexCatalog.Stream initial = catalog.authorize(new Gate(), track);
        assertEquals(9, initial.read(0, new byte[9], 0, 9));
        initial.close();
        for (String tag : new String[]{null, "W/\"tone-v1\"", "\"TONE-v1\""}) {
            f.entityTag = tag;
            rejected(f, catalog.authorize(new Gate(), track), Kind.VERSION);
            assertEquals(firstVersion, f.conditional);
        }
        f.entityTag = firstVersion;
        f.conditionFailed = true;
        rejected(f, catalog.authorize(new Gate(), track), Kind.VERSION);
        f.conditionFailed = false;
        f.contentType = "audio/aac";
        rejected(f, catalog.authorize(new Gate(), track), Kind.VERSION);
    }

    @Test public void onlyAnAffirmativeDirectDecisionMayOpenThePlayerSource() throws Exception {
        SyntheticPlex f = new SyntheticPlex();
        PlexCatalog catalog = f.catalog();
        Track track = first(catalog);
        for (String code : new String[]{"1000", "\"1000\""}) {
            String general = "\"generalDecisionCode\":" + code + ",";
            f.decisionCodes = general;
            catalog.authorize(new Gate(), track).close();
            f.decisionCodes = general + "\"directPlayDecisionCode\":" + code + ",";
            catalog.authorize(new Gate(), track).close();
        }

        // All of these responses still describe a matching, directly playable part.
        // The part label must never override a refusal, conversion or unknown code.
        for (String bad : new String[]{"1001", "\"1001\"", "1999", "3000", "null", "true",
                "1000.5", "1000.0", "1e3", "\"1e3\"", "\"01000\"", "\"1000 \"", "[]", "{}"}) {
            for (String fields : new String[]{
                    "\"generalDecisionCode\":" + bad + ",\"directPlayDecisionCode\":1000,",
                    "\"generalDecisionCode\":1000,\"directPlayDecisionCode\":" + bad + ","}) {
                f.decisionCodes = fields;
                Problem refusal = assertThrows(Problem.class, () -> catalog.authorize(new Gate(), track));
                assertEquals(Stage.DECISION, refusal.stage);
                assertEquals(Kind.UNSUPPORTED, refusal.kind);
            }
        }
        for (String fields : new String[]{"", "\"directPlayDecisionCode\":1000,"}) {
            f.decisionCodes = fields;
            Problem refusal = assertThrows(Problem.class, () -> catalog.authorize(new Gate(), track));
            assertEquals(Stage.DECISION, refusal.stage);
            assertEquals(Kind.UNSUPPORTED, refusal.kind);
        }
        assertFalse(f.stages.contains(Stage.PLAYBACK));
    }

    @Test public void directDecisionMayOmitOptionalEvidenceButCannotContradictIt() throws Exception {
        SyntheticPlex f = new SyntheticPlex();
        PlexCatalog catalog = f.catalog();
        Track track = first(catalog);
        catalog.authorize(new Gate(), track).close();
        f.decisionItemFields = "\"type\":\"track\",\"librarySectionID\":4,\"ratingKey\":31,\"key\":\"/library/metadata/31\",";
        f.decisionPartFields = ",\"key\":\"" + SyntheticPlex.KEY + "\",\"size\":" + SyntheticPlex.BYTES;
        f.decisionMediaFields = "\"decision\":\"directplay\",";
        catalog.authorize(new Gate(), track).close();
        for (String field : new String[]{",\"key\":\"/library/parts/77/999/file.wav\"", ",\"size\":1", ",\"size\":null"}) {
            f.decisionPartFields = field;
            assertEquals(Kind.MISMATCH, assertThrows(Problem.class, () -> catalog.authorize(new Gate(), track)).kind);
        }
        f.decisionPartFields = "";
        for (String field : new String[]{"\"type\":\"movie\",", "\"librarySectionID\":5,", "\"ratingKey\":32,",
                "\"key\":\"/library/metadata/32\","}) {
            f.decisionItemFields = field;
            assertEquals(Kind.MISMATCH, assertThrows(Problem.class, () -> catalog.authorize(new Gate(), track)).kind);
        }
        f.decisionItemFields = "";
        for (String field : new String[]{"\"id\":5,", "\"decision\":\"transcode\","}) {
            f.decisionMediaFields = field;
            assertEquals(Kind.MISMATCH, assertThrows(Problem.class, () -> catalog.authorize(new Gate(), track)).kind);
        }
        f.decisionMediaFields = "";
        f.decisionPartFields = "},{\"decision\":\"directplay\",\"id\":78";
        assertEquals(Kind.UNSUPPORTED, assertThrows(Problem.class, () -> catalog.authorize(new Gate(), track)).kind);
        assertFalse(f.stages.contains(Stage.PLAYBACK));
    }

    private static void mismatchBeforeRead(SyntheticPlex f, PlexCatalog catalog, Stage stage) {
        f.stages.clear();
        Problem failure = assertThrows(Problem.class, () -> catalog.authorize(new Gate(), first(catalog)));
        assertEquals(stage, failure.stage);
        assertEquals(Kind.MISMATCH, failure.kind);
        assertEquals(stage == Stage.ITEM ? List.of(Stage.ITEM) : List.of(Stage.ITEM, Stage.DECISION), f.stages);
    }

    @Test public void freshVersionAndPartMustBelongToTheSelectedServerSectionAndTrack() throws Exception {
        SyntheticPlex f = new SyntheticPlex();
        PlexCatalog catalog = f.catalog();
        for (String field : new String[]{"\"machineIdentifier\":\"OTHER\"", "\"librarySectionID\":5",
                "\"ratingKey\":32", "\"librarySectionID\":null", "\"ratingKey\":null", "\"machineIdentifier\":null"}) {
            f.freshMediaFields = field + ",";
            mismatchBeforeRead(f, catalog, Stage.ITEM);
            f.freshMediaFields = "";
            f.freshPartFields = "," + field;
            mismatchBeforeRead(f, catalog, Stage.ITEM);
            f.freshPartFields = "";
            f.freshContainerFields = field + ",";
            mismatchBeforeRead(f, catalog, Stage.ITEM);
            f.freshContainerFields = "";
        }
        f.freshItemFields = "\"machineIdentifier\":\"OTHER\",";
        mismatchBeforeRead(f, catalog, Stage.ITEM);
    }

    @Test public void freshContainerDecisionMustPermitTheFirstVersion() throws Exception {
        SyntheticPlex f = new SyntheticPlex();
        f.catalogueMediaFields = "\"id\":7,";
        PlexCatalog catalog = f.catalog();
        f.freshMediaFields = "\"id\":7,";
        for (String refusal : new String[]{"\"transcode\"", "null", "false"}) {
            f.freshContainerFields = "\"decision\":" + refusal + ",";
            mismatchBeforeRead(f, catalog, Stage.ITEM);
        }
        String same = "\"machineIdentifier\":\"SYNTHETIC\",\"librarySectionID\":\"4\",\"ratingKey\":31";
        f.freshContainerFields = same + ",\"decision\":\"directplay\",";
        f.freshItemFields = "\"machineIdentifier\":\"SYNTHETIC\",\"index\":7,\"parentIndex\":2,";
        f.freshMediaFields = same + ",\"id\":\"7\",";
        f.freshPartFields = "," + same;
        // The client selects the first version. Other legitimate versions may coexist.
        f.additionalFreshMedia = ",{\"id\":8,\"Part\":[{\"id\":78,\"key\":\"/library/parts/78/1000/other.wav\"," +
                "\"size\":2048}]}";
        f.decisionMediaFields = "\"id\":7,";
        f.stages.clear();
        catalog.authorize(new Gate(), first(catalog)).close();
        assertEquals(List.of(Stage.ITEM, Stage.DECISION), f.stages);
    }

    @Test public void unavailableFreshMediaNeverRequestsADecision() throws Exception {
        SyntheticPlex f = new SyntheticPlex();
        PlexCatalog catalog = f.catalog();
        for (String field : new String[]{"\"accessible\":false", "\"exists\":0", "\"accessible\":null"}) {
            for (int level = 0; level < 4; level++) {
                f.freshContainerFields = level == 0 ? field + "," : "";
                f.freshItemFields = level == 1 ? field + "," : "";
                f.freshMediaFields = level == 2 ? field + "," : "";
                f.freshPartFields = level == 3 ? "," + field : "";
                f.stages.clear();
                Problem refusal = assertThrows(Problem.class, () -> catalog.authorize(new Gate(), first(catalog)));
                assertEquals(Stage.ITEM, refusal.stage);
                assertEquals(Kind.UNSUPPORTED, refusal.kind);
                assertEquals(List.of(Stage.ITEM), f.stages);
            }
        }
    }

    @Test public void containerSizeCountsRowsWhileMediaSizeCountsBytes() throws Exception {
        SyntheticPlex f = new SyntheticPlex();
        PlexCatalog catalog = f.catalog();
        f.freshContainerFields = "\"size\":1,";
        f.decisionContainerFields = "\"size\":\"1\",";
        f.decisionItemFields = "\"size\":" + SyntheticPlex.BYTES + ",";
        f.decisionMediaFields = "\"size\":\"" + SyntheticPlex.BYTES + "\",";
        catalog.authorize(new Gate(), first(catalog)).close();
        for (String value : new String[]{"2", "\"0\"", "null", "true", "1.5", "\"01\""}) {
            f.decisionContainerFields = "\"size\":" + value + ",";
            mismatchBeforeRead(f, catalog, Stage.DECISION);
            f.decisionContainerFields = "";
            f.freshContainerFields = "\"size\":" + value + ",";
            mismatchBeforeRead(f, catalog, Stage.ITEM);
            f.freshContainerFields = "";
        }
    }

    @Test public void matchingPartCannotOverrideRowOrMediaEvidence() throws Exception {
        SyntheticPlex f = new SyntheticPlex();
        PlexCatalog catalog = f.catalog();
        String approval = "\"decision\":\"directplay\",\"size\":" + SyntheticPlex.BYTES + ",";
        f.freshItemFields = f.freshMediaFields = approval;
        f.decisionItemFields = f.decisionMediaFields = approval;
        catalog.authorize(new Gate(), first(catalog)).close();
        for (String field : new String[]{"\"decision\":\"transcode\",", "\"decision\":null,",
                "\"decision\":true,", "\"size\":" + (SyntheticPlex.BYTES + 1) + ",", "\"size\":null,", "\"size\":1,"}) {
            f.decisionItemFields = field;
            mismatchBeforeRead(f, catalog, Stage.DECISION);
            f.decisionItemFields = approval;
            f.decisionMediaFields = field;
            mismatchBeforeRead(f, catalog, Stage.DECISION);
            f.decisionMediaFields = approval;
            f.freshItemFields = field;
            mismatchBeforeRead(f, catalog, Stage.ITEM);
            f.freshItemFields = approval;
            f.freshMediaFields = field;
            mismatchBeforeRead(f, catalog, Stage.ITEM);
            f.freshMediaFields = approval;
        }
        f.freshPartFields = ",\"decision\":\"transcode\"";
        mismatchBeforeRead(f, catalog, Stage.ITEM);
        f.freshPartFields = "";
        f.decisionContainerFields = "\"decision\":\"transcode\",";
        mismatchBeforeRead(f, catalog, Stage.DECISION);
        f.decisionContainerFields = "\"machineIdentifier\":\"SYNTHETIC\",\"decision\":\"directplay\",";
        f.decisionItemFields = "\"machineIdentifier\":\"OTHER\",";
        mismatchBeforeRead(f, catalog, Stage.DECISION);
        f.decisionItemFields = approval;
        f.decisionMediaFields = "\"librarySectionID\":5,";
        mismatchBeforeRead(f, catalog, Stage.DECISION);
        f.decisionMediaFields = approval;
        f.decisionPartFields = ",\"ratingKey\":32";
        mismatchBeforeRead(f, catalog, Stage.DECISION);
        f.decisionPartFields = ",\"ratingKey\":31";
        catalog.authorize(new Gate(), first(catalog)).close();
    }

    @Test public void selectionIndexesAreZeroBasedAndIndependentOfTheTrackNumber() throws Exception {
        SyntheticPlex f = new SyntheticPlex();
        PlexCatalog catalog = f.catalog();
        f.decisionContainerFields = "\"mediaIndex\":\"0\",\"partIndex\":0,";
        f.freshItemFields = f.decisionItemFields = "\"index\":7,";
        catalog.authorize(new Gate(), first(catalog)).close();
        for (String key : new String[]{"mediaIndex", "partIndex"}) {
            for (String value : new String[]{"1", "\"00\"", "null", "false"}) {
                String field = "\"" + key + "\":" + value + ",";
                f.decisionContainerFields = field;
                mismatchBeforeRead(f, catalog, Stage.DECISION);
                f.decisionContainerFields = "";
                f.freshContainerFields = field;
                mismatchBeforeRead(f, catalog, Stage.ITEM);
                f.freshContainerFields = "";
            }
        }
        f.freshItemFields = "\"mediaIndex\":1,";
        mismatchBeforeRead(f, catalog, Stage.ITEM);
        f.freshItemFields = "";
        f.decisionMediaFields = "\"mediaIndex\":1,";
        mismatchBeforeRead(f, catalog, Stage.DECISION);
        f.decisionMediaFields = "";
        f.decisionPartFields = ",\"partIndex\":1";
        mismatchBeforeRead(f, catalog, Stage.DECISION);
        f.decisionPartFields = "";
        f.decisionMediaFields = "\"Part\":[{\"id\":77,\"decision\":\"directplay\"}]},{";
        Problem duplicate = assertThrows(Problem.class, () -> catalog.authorize(new Gate(), first(catalog)));
        assertEquals(Stage.DECISION, duplicate.stage);
        assertEquals(Kind.UNSUPPORTED, duplicate.kind);
        assertFalse(f.stages.contains(Stage.PLAYBACK));
    }

    @Test public void selectedVersionCannotDisappearOrChangeUnderTheSamePart() throws Exception {
        SyntheticPlex f = new SyntheticPlex();
        f.catalogueMediaFields = "\"id\":7,";
        PlexCatalog catalog = f.catalog();
        mismatchBeforeRead(f, catalog, Stage.ITEM);
        f.freshMediaFields = "\"id\":8,";
        mismatchBeforeRead(f, catalog, Stage.ITEM);
        f.freshMediaFields = "\"id\":null,";
        f.stages.clear();
        Problem malformed = assertThrows(Problem.class, () -> catalog.authorize(new Gate(), first(catalog)));
        assertEquals(Stage.ITEM, malformed.stage);
        assertEquals(Kind.INVALID, malformed.kind);
        assertEquals(List.of(Stage.ITEM), f.stages);
        f.freshMediaFields = "\"id\":\"7\",";
        catalog.authorize(new Gate(), first(catalog)).close();
        f.decisionMediaFields = "\"id\":7,";
        catalog.authorize(new Gate(), first(catalog)).close();
        for (String value : new String[]{"8", "null", "true", "\"\""}) {
            f.decisionMediaFields = "\"id\":" + value + ",";
            mismatchBeforeRead(f, catalog, Stage.DECISION);
        }
        // A sparse catalog can learn the version from fresh metadata.
        f.catalogueMediaFields = "";
        PlexCatalog sparse = f.catalog();
        f.decisionMediaFields = "\"id\":7,";
        sparse.authorize(new Gate(), first(sparse)).close();
        f.decisionMediaFields = "\"id\":8,";
        mismatchBeforeRead(f, sparse, Stage.DECISION);
    }

    @Test public void matchingPartStillRequiresPresentAccessibleMediaAndAnExactSize() throws Exception {
        SyntheticPlex f = new SyntheticPlex();
        PlexCatalog catalog = f.catalog();
        Track track = first(catalog);
        String identity = ",\"key\":\"" + SyntheticPlex.KEY + "\",\"size\":" + SyntheticPlex.BYTES;
        String allowed = ",\"exists\":true,\"accessible\":1";
        f.freshPartFields = allowed;
        f.decisionPartFields = identity + allowed;
        catalog.authorize(new Gate(), track).close();
        for (String field : new String[]{"\"accessible\":false", "\"exists\":false", "\"accessible\":0",
                "\"exists\":\"false\"", "\"exists\":null", "\"accessible\":\"unknown\""}) {
            f.freshPartFields = "," + field;
            f.decisionPartFields = identity;
            int decisions = Collections.frequency(f.stages, Stage.DECISION);
            assertEquals(Kind.UNSUPPORTED, assertThrows(Problem.class, () -> catalog.authorize(new Gate(), track)).kind);
            assertEquals(decisions, Collections.frequency(f.stages, Stage.DECISION));
            f.freshPartFields = allowed;
            f.decisionPartFields = identity + "," + field;
            assertEquals(Kind.UNSUPPORTED, assertThrows(Problem.class, () -> catalog.authorize(new Gate(), track)).kind);
            f.decisionPartFields = identity;
            f.decisionMediaFields = field + ",";
            assertEquals(Kind.UNSUPPORTED, assertThrows(Problem.class, () -> catalog.authorize(new Gate(), track)).kind);
            f.decisionMediaFields = "";
            f.decisionItemFields = field + ",";
            assertEquals(Kind.UNSUPPORTED, assertThrows(Problem.class, () -> catalog.authorize(new Gate(), track)).kind);
            f.decisionItemFields = "";
        }
        f.freshSize++;
        assertEquals(Kind.MISMATCH, assertThrows(Problem.class, () -> catalog.authorize(new Gate(), track)).kind);
        f.freshSize--;
        f.decisionPartFields = ",\"key\":\"" + SyntheticPlex.KEY + "\",\"size\":" + (SyntheticPlex.BYTES + 1);
        assertEquals(Kind.MISMATCH, assertThrows(Problem.class, () -> catalog.authorize(new Gate(), track)).kind);
        assertFalse(f.stages.contains(Stage.PLAYBACK));
    }

    @Test public void catalogRenewalDiscardsEarlierPagesEvenWhenTheCountIsStable() throws Exception {
        for (boolean unknown : new boolean[]{false, true}) {
            SyntheticPlex f = new SyntheticPlex();
            f.pageCap = 1;
            f.omitPageMetadata = unknown;
            List<Integer> offsets = new ArrayList<>();
            f.returning = (request, gate, reply) -> {
                if (request.stage != Stage.CATALOG) return reply;
                offsets.add(Integer.parseInt(request.headers.get("X-Plex-Container-Start")));
                if (offsets.size() != 2) return reply;
                f.catalogueTags = "\"userRating\":10,";
                return SyntheticPlex.refusal(401);
            };
            PlexCatalog catalog = f.catalog();
            assertEquals(2, catalog.library.tracks.size());
            assertEquals("The first row came from the retired grant", 10, first(catalog).rating);
            assertEquals(unknown ? List.of(0, 1, 0, 1, 2) : List.of(0, 1, 0, 1), offsets);
            assertEquals(2, Collections.frequency(f.stages, Stage.RESOURCES));
            assertEquals(2, Collections.frequency(f.stages, Stage.IDENTITY));
        }
    }

    @Test public void catalogRefusesAnotherDenialWithoutAThirdGrant() throws Exception {
        SyntheticPlex f = new SyntheticPlex();
        f.pageCap = 1;
        List<Integer> offsets = new ArrayList<>();
        f.returning = (request, gate, reply) -> {
            if (request.stage != Stage.CATALOG) return reply;
            int at = Integer.parseInt(request.headers.get("X-Plex-Container-Start"));
            offsets.add(at);
            return at == 1 ? SyntheticPlex.refusal(401) : reply;
        };
        assertEquals(Kind.DENIED, assertThrows(Problem.class, f::catalog).kind);
        assertEquals(List.of(0, 1, 0, 1), offsets);
        assertEquals(2, Collections.frequency(f.stages, Stage.RESOURCES));
        assertFalse(f.stages.contains(Stage.ITEM));
    }

    @Test public void catalogRejectsTheWrongSectionEvenWhenEmpty() throws Exception {
        SyntheticPlex f = new SyntheticPlex();
        byte[] wrong = "{\"MediaContainer\":{\"librarySectionID\":9,\"size\":0,\"totalSize\":0}}"
                .getBytes(java.nio.charset.StandardCharsets.UTF_8);
        f.returning = (request, gate, reply) -> request.stage == Stage.CATALOG ?
                new Response(200, wrong, Map.of()) : reply;
        assertEquals(Kind.MISMATCH, assertThrows(Problem.class, f::catalog).kind);
        assertEquals(1, Collections.frequency(f.stages, Stage.CATALOG));
    }

    @Test public void catalogSectionListRestartsWithOneVerifiedGrant() throws Exception {
        SyntheticPlex f = new SyntheticPlex();
        List<Integer> offsets = new ArrayList<>();
        f.returning = (request, gate, reply) -> {
            if (request.stage != Stage.SECTIONS) return reply;
            int at = Integer.parseInt(request.headers.get("X-Plex-Container-Start"));
            offsets.add(at);
            if (offsets.size() == 2) return SyntheticPlex.refusal(401);
            String title = offsets.size() == 1 ? "Retired" : "Collection " + at;
            String page = "{\"MediaContainer\":{\"offset\":" + at + ",\"size\":1,\"totalSize\":2," +
                    "\"Directory\":[{\"type\":\"artist\",\"key\":" + (3 + at) + ",\"title\":\"" + title + "\"}]}}";
            return new Response(200, page.getBytes(java.nio.charset.StandardCharsets.UTF_8), Map.of());
        };
        List<PlexServer.Section> sections = f.server().music(f.gate);
        assertEquals("Collection 0", sections.get(0).title);
        assertEquals("Collection 1", sections.get(1).title);
        assertEquals(List.of(0, 1, 0, 1), offsets);
        assertEquals(2, Collections.frequency(f.stages, Stage.RESOURCES));
    }

    @Test public void catalogCancellationAndForbiddenPagesNeverRediscover() throws Exception {
        for (boolean cancel : new boolean[]{true, false}) {
            SyntheticPlex f = new SyntheticPlex();
            f.pageCap = 1;
            f.returning = (request, gate, reply) -> {
                if (request.stage != Stage.CATALOG ||
                        !"1".equals(request.headers.get("X-Plex-Container-Start"))) return reply;
                if (cancel) gate.retire();
                return SyntheticPlex.refusal(cancel ? 401 : 403);
            };
            Problem failure = assertThrows(Problem.class, f::catalog);
            assertEquals(cancel ? Kind.CANCELLED : Kind.FORBIDDEN, failure.kind);
            assertEquals(1, Collections.frequency(f.stages, Stage.RESOURCES));
            assertEquals(2, Collections.frequency(f.stages, Stage.CATALOG));
        }
    }

    private static Response withMachine(Response reply, Stage stage, boolean row, String machine) throws Problem {
        org.json.JSONObject page = PlexServer.container(reply, stage);
        try {
            org.json.JSONObject target = page;
            if (row) {
                org.json.JSONArray entries = page.getJSONArray(stage == Stage.SECTIONS ? "Directory" : "Metadata");
                target = entries.getJSONObject(entries.length() - 1);
            }
            target.put("machineIdentifier", machine == null ? org.json.JSONObject.NULL : machine);
            byte[] body = new org.json.JSONObject().put("MediaContainer", page).toString()
                    .getBytes(java.nio.charset.StandardCharsets.UTF_8);
            return new Response(reply.status, body, reply.headers);
        } catch (org.json.JSONException error) { throw new AssertionError(error); }
    }

    private static void refusedMachine(SyntheticPlex f, Stage stage) {
        Problem failure = assertThrows(Problem.class, f::catalog);
        assertEquals(stage, failure.stage);
        assertEquals(Kind.MISMATCH, failure.kind);
        if (stage == Stage.SECTIONS) assertFalse(f.stages.contains(Stage.CATALOG));
        assertFalse(f.stages.contains(Stage.ITEM));
        assertFalse(f.stages.contains(Stage.PLAYBACK));
    }

    @Test public void catalogScopeChecksDirectoryPagesAndTheirMusicRows() throws Exception {
        for (boolean row : new boolean[]{false, true}) {
            SyntheticPlex f = new SyntheticPlex();
            f.returning = (request, gate, reply) -> request.stage == Stage.SECTIONS ?
                    withMachine(reply, request.stage, row, "OTHER") : reply;
            refusedMachine(f, Stage.SECTIONS);
            assertEquals(1, Collections.frequency(f.stages, Stage.RESOURCES));
        }
    }

    @Test public void catalogScopeChecksEveryPageAndRowBeforeAdmission() throws Exception {
        for (boolean row : new boolean[]{false, true}) {
            for (String marker : new String[]{"OTHER", null}) {
                SyntheticPlex f = new SyntheticPlex();
                f.pageCap = 1;
                f.returning = (request, gate, reply) -> request.stage == Stage.CATALOG &&
                        "1".equals(request.headers.get("X-Plex-Container-Start")) ?
                        withMachine(reply, request.stage, row, marker) : reply;
                refusedMachine(f, Stage.CATALOG);
                assertEquals(2, Collections.frequency(f.stages, Stage.CATALOG));
            }
        }
    }

    @Test public void catalogScopeRejectsForeignEmptyProofOrEmptyLibrary() throws Exception {
        for (boolean empty : new boolean[]{false, true}) {
            SyntheticPlex f = new SyntheticPlex();
            f.noTracks = empty;
            f.omitPageMetadata = true;
            f.returning = (request, gate, reply) -> request.stage == Stage.CATALOG &&
                    (empty || "2".equals(request.headers.get("X-Plex-Container-Start"))) ?
                    withMachine(reply, request.stage, false, "OTHER") : reply;
            refusedMachine(f, Stage.CATALOG);
            assertEquals(empty ? 1 : 2, Collections.frequency(f.stages, Stage.CATALOG));
        }
    }

    @Test public void catalogScopeChecksTheFirstRowAgainOnRenewal() throws Exception {
        SyntheticPlex f = new SyntheticPlex();
        f.pageCap = 1;
        f.returning = (request, gate, reply) -> {
            if (request.stage != Stage.CATALOG) return reply;
            int page = Collections.frequency(f.stages, Stage.CATALOG);
            if (page == 2) return SyntheticPlex.refusal(401);
            return page == 3 ? withMachine(reply, request.stage, true, "OTHER") : reply;
        };
        refusedMachine(f, Stage.CATALOG);
        assertEquals(3, Collections.frequency(f.stages, Stage.CATALOG));
        assertEquals(2, Collections.frequency(f.stages, Stage.RESOURCES));
    }

    @Test public void catalogScopeAllowsMatchingAndAbsentMarkersButRequiresTheCurrentChoice() throws Exception {
        SyntheticPlex f = new SyntheticPlex();
        f.catalogueMediaFields = "\"machineIdentifier\":\"SYNTHETIC\",";
        f.cataloguePart = "\"machineIdentifier\":\"SYNTHETIC\",";
        PlexServer server = f.server();
        PlexServer.Section prior = server.music(f.gate).get(0);
        f.returning = (request, gate, reply) -> {
            if (request.stage != Stage.CATALOG && request.stage != Stage.SECTIONS) return reply;
            Response page = withMachine(reply, request.stage, false, f.machine);
            return withMachine(page, request.stage, true, f.machine);
        };
        PlexServer.Section current = server.music(f.gate).get(0);
        assertEquals(Kind.LOCKED, assertThrows(Problem.class, () -> PlexCatalog.open(server, prior, f.gate)).kind);
        assertFalse(f.stages.contains(Stage.CATALOG));
        assertEquals(2, PlexCatalog.open(server, current, f.gate).library.tracks.size());
    }

    @Test public void catalogScopeRejectsAForeignSelectedMediaVersionOrPart() throws Exception {
        for (boolean part : new boolean[]{false, true}) {
            SyntheticPlex f = new SyntheticPlex();
            if (part) f.cataloguePart = "\"machineIdentifier\":\"OTHER\",";
            else f.catalogueMediaFields = "\"machineIdentifier\":\"OTHER\",";
            refusedMachine(f, Stage.CATALOG);
        }
    }

    @Test public void unknownTotalsRequireMoreThanOneFullPageAndRefuseRepetition() throws Exception {
        SyntheticPlex f = new SyntheticPlex();
        f.omitPageMetadata = true;
        for (int count : new int[]{199, 200, 201, 400, 401}) {
            f.trackCount = count;
            f.stages.clear();
            assertEquals(count, f.catalog().library.tracks.size());
            assertEquals(1 + (count + 199) / 200, Collections.frequency(f.stages, Stage.CATALOG));
        }
        f.stages.clear();
        f.pageCap = 100;
        assertEquals(401, f.catalog().library.tracks.size());
        assertEquals(6, Collections.frequency(f.stages, Stage.CATALOG));
        f.stages.clear();
        f.repeatPage = true;
        assertEquals(Kind.INVALID, assertThrows(Problem.class, f::catalog).kind);
        assertEquals(2, Collections.frequency(f.stages, Stage.CATALOG));
    }

    @Test public void refreshedGrantNeedsANewDecoderAndTheSameVersion() throws Exception {
        SyntheticPlex f = new SyntheticPlex();
        PlexCatalog catalog = f.catalog();
        Track track = first(catalog);
        PlexCatalog.Stream old = catalog.authorize(new Gate(), track);
        assertEquals(1, old.read(0, new byte[1], 0, 1));
        f.denyOnce = Stage.ARTWORK;
        f.art = new byte[]{7, 9};
        assertArrayEquals(f.art, catalog.artwork(new Gate(), track));
        assertEquals(2, Collections.frequency(f.stages, Stage.RESOURCES));
        int calls = f.stages.size();
        assertEquals(Kind.CANCELLED, assertThrows(Problem.class, () -> old.read(1, new byte[1], 0, 1)).kind);
        assertEquals(calls, f.stages.size());
        PlexCatalog.Stream next = catalog.authorize(new Gate(), track);
        assertEquals(1, next.read(1, new byte[1], 0, 1));
        assertEquals(f.entityTag, f.conditional);
    }

    @Test public void aNewGrantNeedsItsOwnMatchingItemAndDecision() throws Exception {
        SyntheticPlex f = new SyntheticPlex();
        PlexCatalog catalog = f.catalog();
        Track track = first(catalog);
        f.denyOnce = Stage.ITEM;
        catalog.authorize(new Gate(), track).close();
        f.denyOnce = Stage.DECISION;
        assertEquals(Kind.CANCELLED, assertThrows(Problem.class, () -> catalog.authorize(new Gate(), track)).kind);
        assertFalse(f.stages.contains(Stage.PLAYBACK));
        PlexCatalog.Stream fresh = catalog.authorize(new Gate(), track);
        assertEquals(8, fresh.read(0, new byte[8], 0, 8));
    }

    @Test public void interruptedRediscoveryCannotResurrectThePreviousGrant() throws Exception {
        SyntheticPlex f = new SyntheticPlex();
        PlexCatalog catalog = f.catalog();
        Track track = first(catalog);
        PlexCatalog.Stream old = catalog.authorize(new Gate(), track);
        f.denyOnce = Stage.ARTWORK;
        f.fail = Stage.RESOURCES;
        assertEquals(Kind.NETWORK, assertThrows(Problem.class, () -> catalog.artwork(new Gate(), track)).kind);
        assertEquals(Kind.CANCELLED, assertThrows(Problem.class, old::length).kind);
        assertEquals(Kind.NETWORK, assertThrows(Problem.class, () -> catalog.authorize(new Gate(), track)).kind);
        f.fail = null;
        PlexCatalog.Stream next = catalog.authorize(new Gate(), track);
        assertEquals(1, next.read(0, new byte[1], 0, 1));
        assertEquals(Kind.CANCELLED, assertThrows(Problem.class, old::length).kind);
    }
}
