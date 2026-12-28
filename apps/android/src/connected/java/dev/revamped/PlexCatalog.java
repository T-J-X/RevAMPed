package dev.revamped;

import java.nio.charset.StandardCharsets;
import java.util.*;
import org.json.*;
import static dev.revamped.PlexWire.*;

/** A short-lived, single-profile snapshot. No server ID, path or grant enters the device library. */
final class PlexCatalog {
    private static final class Recording {
        final String key, mediaID, part, path, art;
        final long bytes;
        private String tag, contentType;
        private java.net.URI firstOrigin;
        Recording(String key, String mediaID, String part, String path, String art, long bytes) {
            this.key = key; this.mediaID = mediaID;
            this.part = part; this.path = path; this.art = art; this.bytes = bytes;
        }
        synchronized String condition(PlexServer.Lease lease) throws Problem {
            if (firstOrigin != null && !firstOrigin.equals(lease.origin())) throw new Problem(Stage.PLAYBACK, Kind.VERSION);
            return tag;
        }
        synchronized void deliver(PlexServer.Lease lease, Gate gate, String validator, String type,
                                  byte[] bytes, byte[] output, int offset) throws Problem {
            String expected = condition(lease);
            if (expected != null && (!expected.equals(validator) || !contentType.equals(type))) {
                throw new Problem(Stage.PLAYBACK, Kind.VERSION);
            }
            lease.deliver(gate, bytes, output, offset);
            if (tag == null) { tag = validator; firstOrigin = lease.origin(); contentType = type; }
        }
    }
    final Library library;
    final int unsupported;
    private final PlexServer server;
    final String sectionName;
    private final String section;
    private final Map<Track, Recording> records;
    private PlexCatalog(PlexServer server, PlexServer.Section selection, Library library, Map<Track, Recording> records, int unsupported) {
        this.server = server; this.section = selection.id; this.sectionName = selection.title; this.library = library;
        this.records = Collections.unmodifiableMap(records);
        this.unsupported = unsupported;
    }
    private static String opaque(String value) {
        return Vault.hash(value.getBytes(StandardCharsets.UTF_8));
    }
    static PlexCatalog open(PlexServer server, PlexServer.Section section, Gate gate) throws Problem {
        return server.tracks(gate, section, pages -> collect(server, section, gate, pages));
    }
    private static PlexCatalog collect(PlexServer server, PlexServer.Section section, Gate gate,
                                       PlexServer.Pages pages) throws Problem {
        String scope = opaque(String.join("/", "plex", server.profile.owner, server.profile.person, server.id, section.id));
        Library library = new Library(false, scope);
        Map<Track, Recording> playable = new IdentityHashMap<>();
        Set<String> seen = new HashSet<>();
        int[] missing = {0};
        pages.read(row -> {
            gate.check(Stage.CATALOG);
            String key = digits(row.opt("ratingKey"), Stage.CATALOG);
            if (!seen.add(key)) throw new Problem(Stage.CATALOG, Kind.INVALID);
            if (row.has("librarySectionID") && !section.id.equals(digits(row.opt("librarySectionID"), Stage.CATALOG))) {
                throw new Problem(Stage.CATALOG, Kind.MISMATCH);
            }
            if (!"track".equals(row.optString("type", ""))) throw new Problem(Stage.CATALOG, Kind.INVALID);
            int duration = row.optInt("duration", -1);
            if (duration <= 0) { missing[0]++; return; }
            String album = related(row, "parentRatingKey");
            String artist = related(row, "grandparentRatingKey");
            Recording record;
            try { record = recording(row, key, artworkPath(row, key, album, artist), Stage.CATALOG); }
            catch (Problem error) {
                if (error.kind != Kind.UNSUPPORTED) throw error;
                missing[0]++;
                return;
            }
            try {
                String recording = opaque(scope + "/" + key);
                String albumID = album.isEmpty() ? "" : opaque(scope + "/album/" + album);
                String artistID = artist.isEmpty() ? "" : opaque(scope + "/artist/" + artist);
                JSONArray genres = row.optJSONArray("Genre");
                String genre = "";
                for (int i = 0; genres != null && i < genres.length(); i++) {
                    JSONObject subject = genres.optJSONObject(i);
                    if (subject == null || !(subject.opt("tag") instanceof String)) continue;
                    String tag = PlexServer.label(subject, "tag", "");
                    if (Discovery.knownGenre(tag)) { genre = tag; break; }
                }
                int year = row.optInt("year", 0);
                JSONObject media = row.getJSONArray("Media").getJSONObject(0);
                JSONObject part = media.getJSONArray("Part").getJSONObject(0);
                server.checkMachine(media, Stage.CATALOG);
                server.checkMachine(part, Stage.CATALOG);
                JSONObject audio = audioStream(part);
                String codec = PlexServer.label(media, "audioCodec", "");
                int bitrate = sourceInteger(media, "bitrate");
                if (audio != null) {
                    codec = PlexServer.label(audio, "codec", codec);
                    int streamRate = sourceInteger(audio, "bitrate");
                    if (streamRate > 0) bitrate = streamRate;
                }
                // The same authorized thumbnail may serve an entire album. Deduplicate work
                // by that exact path within this scope, never by the display title.
                JSONObject input = new JSONObject().put("id", recording)
                        .put("artworkKey", opaque(scope + "/cover/" + record.art))
                        .put("title", PlexServer.label(row, "title", ""))
                        .put("album", PlexServer.label(row, "parentTitle", "")).put("albumID", albumID)
                        .put("artist", PlexServer.label(row, "originalTitle", PlexServer.label(row, "grandparentTitle", "")))
                        .put("artistID", artistID).put("genre", genre)
                        .put("disc", row.optInt("parentIndex", 0)).put("number", row.optInt("index", 0))
                        .put("year", year >= 0 && year <= 9999 ? year : 0)
                        .put("durationMs", duration).put("codec", codec)
                        .put("container", PlexServer.label(part, "container", PlexServer.label(media, "container", "")))
                        .put("advisory", row.opt("contentRating")).put("rating", sourceInteger(row, "userRating"))
                        .put("sourceBits", sourceInteger(audio, "bitDepth"))
                        .put("sourceRate", sourceInteger(audio, "samplingRate"))
                        .put("sourceKbps", bitrate)
                        .put("bytes", record.bytes)
                        .put("art", new JSONArray().put("#246BFD").put("#D936AA").put("#101426"));
                Track track = new Track(input, false, scope);
                if (track.rating >= 8) library.rated = true;
                playable.put(track, record);
                library.tracks.put(track.id, track);
            } catch (JSONException error) { throw new Problem(Stage.CATALOG, Kind.INVALID); }
        });
        gate.check(Stage.CATALOG);
        if (playable.isEmpty()) throw new Problem(Stage.CATALOG, missing[0] == 0 ? Kind.EMPTY : Kind.UNSUPPORTED);
        return new PlexCatalog(server, section, library, playable, missing[0]);
    }
    // Only the selected catalogue version is described. A multi-audio container
    // cannot identify the stream which a later authorized decoder would select.
    private static JSONObject audioStream(JSONObject part) {
        JSONArray streams = part.optJSONArray("Stream");
        JSONObject audio = null;
        for (int i = 0; streams != null && i < streams.length(); i++) {
            JSONObject candidate = streams.optJSONObject(i);
            if (sourceInteger(candidate, "streamType") != 2) continue;
            if (audio != null) return null;
            audio = candidate;
        }
        return audio;
    }
    private static int sourceInteger(JSONObject row, String key) {
        if (row == null || !row.has(key)) return 0;
        Object raw = row.opt(key);
        if (raw instanceof String && !((String)raw).matches("[0-9]{1,9}(?:[.]0{1,6})?")) return 0;
        if (!(raw instanceof Number) && !(raw instanceof String)) return 0;
        double value = row.optDouble(key, 0);
        return value > 0 && value <= Integer.MAX_VALUE && value == (int)value ? (int)value : 0;
    }
    private static String related(JSONObject item, String key) {
        String value = scalar(item.opt(key));
        return value.matches("[0-9]{1,24}") ? value : "";
    }
    private static String artworkPath(JSONObject row, String key, String album, String artist) {
        for (String field : new String[]{"thumb", "parentThumb", "grandparentThumb"}) {
            String path = scalar(row.opt(field));
            for (String id : new String[]{key, album, artist}) {
                if (!id.isEmpty() && path.matches("/library/metadata/" + id + "/thumb(?:/[0-9]{1,24})?")) return path;
            }
        }
        return "";
    }
    // Optional server flags may be omitted. An explicit refusal or malformed flag
    // at any level must not be overridden by a matching part ID or decision code.
    private static void available(JSONObject record, Stage stage) throws Problem {
        for (String key : new String[]{"exists", "accessible"}) {
            if (!record.has(key)) continue;
            Object value = record.opt(key);
            if (!Boolean.TRUE.equals(value) && !"true".equals(scalar(value)) && !"1".equals(scalar(value))) {
                throw new Problem(stage, Kind.UNSUPPORTED);
            }
        }
    }
    private static Recording recording(JSONObject row, String key, String artwork, Stage stage) throws Problem {
        JSONArray versions = row.optJSONArray("Media");
        JSONObject version = versions == null ? null : versions.optJSONObject(0);
        JSONArray parts = version == null ? null : version.optJSONArray("Part");
        if (parts == null || parts.length() != 1 || parts.optJSONObject(0) == null) {
            throw new Problem(stage, Kind.UNSUPPORTED);
        }
        JSONObject part = parts.optJSONObject(0);
        available(row, stage);
        available(version, stage);
        available(part, stage);
        String id = digits(part.opt("id"), stage);
        String path = scalar(part.opt("key"));
        if (!path.matches("/library/parts/" + id + "/(?:[0-9]{1,24}/)?[a-zA-Z0-9_-]{1,100}(?:\\.[a-zA-Z0-9]{1,12})?")) {
            throw new Problem(stage, Kind.UNSAFE);
        }
        String size = scalar(part.opt("size"));
        if (!size.matches("[1-9][0-9]{0,15}")) throw new Problem(stage, Kind.UNSUPPORTED);
        if (stage == Stage.ITEM) directEvidence(row, version, part, size, stage);
        String mediaID = version.has("id") ? digits(version.opt("id"), stage) : "";
        return new Recording(key, mediaID, id, path, artwork, Long.parseLong(size));
    }
    private Recording authorized(Track track, Stage stage) throws Problem {
        Recording scoped = records.get(track);
        if (scoped == null || !track.remote) throw new Problem(stage, Kind.LOCKED);
        return scoped;
    }
    byte[] artwork(Gate gate, Track track) throws Problem {
        Recording record = authorized(track, Stage.ARTWORK);
        if (record.art.isEmpty()) return null;
        Response response = server.read(gate, Stage.ARTWORK, record.art,
                Collections.singletonMap("Accept", "image/jpeg, image/png, image/webp"));
        String type = response.headers.getOrDefault("Content-Type", "").split(";")[0].trim();
        if (!Arrays.asList("image/jpeg", "image/png", "image/webp").contains(type)) {
            throw new Problem(Stage.ARTWORK, Kind.INVALID);
        }
        return response.data;
    }
    private static void matches(JSONObject source, String key, String expected, Stage stage) throws Problem {
        if (source.has(key) && (expected.isEmpty() || !expected.equals(scalar(source.opt(key))))) {
            throw new Problem(stage, Kind.MISMATCH);
        }
    }
    private static void directSelection(JSONObject source, Stage stage) throws Problem {
        // The request selects the first media version and part. Metadata.index is a track number.
        matches(source, "mediaIndex", "0", stage);
        matches(source, "partIndex", "0", stage);
        matches(source, "decision", "directplay", stage);
    }
    private static void directEvidence(JSONObject item, JSONObject media, JSONObject part,
                                       String bytes, Stage stage) throws Problem {
        // MediaContainer.size counts rows. These optional sizes describe the selected file.
        for (JSONObject node : new JSONObject[]{item, media, part}) {
            directSelection(node, stage);
            matches(node, "size", bytes, stage);
        }
    }
    private void sourceIdentity(JSONObject source, Recording track, Stage stage) throws Problem {
        server.checkMachine(source, stage);
        matches(source, "librarySectionID", section, stage);
        matches(source, "ratingKey", track.key, stage);
    }
    private void itemIdentity(JSONObject source, Recording track, Stage stage) throws Problem {
        sourceIdentity(source, track, stage);
        matches(source, "key", "/library/metadata/" + track.key, stage);
        matches(source, "type", "track", stage);
    }
    Stream authorize(Gate gate, Track track) throws Problem {
        Recording expected = authorized(track, Stage.ITEM);
        PlexServer.BoundResponse lookup = server.item(gate, expected.key);
        PlexServer.Lease lease = lookup.lease();
        JSONObject data = PlexServer.container(lookup.body, Stage.ITEM);
        lease.check(gate, Stage.ITEM);
        available(data, Stage.ITEM);
        JSONArray metadata = data.optJSONArray("Metadata");
        if (metadata == null || metadata.length() != 1 || metadata.optJSONObject(0) == null) {
            throw new Problem(Stage.ITEM, Kind.INVALID);
        }
        matches(data, "size", "1", Stage.ITEM);
        directSelection(data, Stage.ITEM);
        sourceIdentity(data, expected, Stage.ITEM);
        JSONObject item = metadata.optJSONObject(0);
        if (!expected.key.equals(scalar(item.opt("ratingKey"))) || !"track".equals(scalar(item.opt("type"))) ||
                (!item.has("librarySectionID") && !data.has("librarySectionID")) ||
                item.has("librarySectionID") && !section.equals(scalar(item.opt("librarySectionID"))) ||
                data.has("librarySectionID") && !section.equals(scalar(data.opt("librarySectionID")))) {
            throw new Problem(Stage.ITEM, Kind.MISMATCH);
        }
        itemIdentity(item, expected, Stage.ITEM);
        Recording fresh = recording(item, expected.key, "", Stage.ITEM);
        // recording() validated the first media version and its single available part.
        // Other versions in fresh metadata are not candidates for this request.
        JSONObject freshVersion = item.optJSONArray("Media").optJSONObject(0);
        JSONObject freshPart = freshVersion.optJSONArray("Part").optJSONObject(0);
        sourceIdentity(freshVersion, expected, Stage.ITEM);
        sourceIdentity(freshPart, expected, Stage.ITEM);
        if ((!expected.mediaID.isEmpty() && !expected.mediaID.equals(fresh.mediaID)) ||
                !expected.part.equals(fresh.part) || !expected.path.equals(fresh.path) || expected.bytes != fresh.bytes) {
            throw new Problem(Stage.ITEM, Kind.MISMATCH);
        }
        lease.check(gate, Stage.DECISION);
        String session = UUID.randomUUID().toString();
        Map<String, String> headers = new HashMap<>();
        headers.put("X-Plex-Client-Profile-Name", "Generic");
        headers.put("X-Plex-Session-Identifier", session);
        String decisionPath = "/music/:/transcode/universal/decision?path=/library/metadata/" + expected.key +
                "&mediaIndex=0&partIndex=0&directPlay=1&directStream=0&directStreamAudio=0&protocol=http&location=" +
                (server.local() ? "lan" : "wan") + "&transcodeSessionId=" + session;
        JSONObject decision = PlexServer.container(server.read(gate, Stage.DECISION, decisionPath, headers), Stage.DECISION);
        try {
            // PMS uses 1000 for direct play and 1001 for conversion only.
            // A part marked directplay cannot override either decision code.
            if (!"1000".equals(scalar(decision.opt("generalDecisionCode"))) ||
                    (decision.has("directPlayDecisionCode") && !"1000".equals(scalar(decision.opt("directPlayDecisionCode"))))) {
                throw new Problem(Stage.DECISION, Kind.UNSUPPORTED);
            }
            JSONArray matches = decision.getJSONArray("Metadata");
            JSONObject match = matches.getJSONObject(0);
            JSONArray versions = match.getJSONArray("Media");
            JSONObject version = versions.getJSONObject(0);
            JSONArray parts = version.getJSONArray("Part");
            JSONObject selected = parts.getJSONObject(0);
            if (matches.length() != 1 || versions.length() != 1 || parts.length() != 1 ||
                    !"directplay".equals(scalar(selected.opt("decision")))) {
                throw new Problem(Stage.DECISION, Kind.UNSUPPORTED);
            }
            available(decision, Stage.DECISION);
            available(match, Stage.DECISION);
            available(version, Stage.DECISION);
            available(selected, Stage.DECISION);
            sourceIdentity(decision, expected, Stage.DECISION);
            sourceIdentity(version, expected, Stage.DECISION);
            sourceIdentity(selected, expected, Stage.DECISION);
            matches(decision, "size", "1", Stage.DECISION);
            directSelection(decision, Stage.DECISION);
            itemIdentity(match, expected, Stage.DECISION);
            matches(version, "id", fresh.mediaID, Stage.DECISION);
            directEvidence(match, version, selected, Long.toString(expected.bytes), Stage.DECISION);
            if (!expected.part.equals(scalar(selected.opt("id")))) throw new Problem(Stage.DECISION, Kind.MISMATCH);
            matches(selected, "key", expected.path, Stage.DECISION);
        } catch (JSONException error) { throw new Problem(Stage.DECISION, Kind.UNSUPPORTED); }
        lease.check(gate, Stage.DECISION);
        return new Stream(gate, lease, expected, session);
    }

    /** A read-only, revocable player source. The client writes no network audio to disk. */
    static final class Stream {
        private final Gate gate;
        private final PlexServer.Lease lease;
        private final Recording authorized;
        private final String session;
        private Stream(Gate gate, PlexServer.Lease lease, Recording record, String session) {
            this.gate = gate; this.lease = lease; authorized = record; this.session = session;
        }
        void close() { gate.retire(); }
        void checkActive() throws Problem { lease.check(gate, Stage.PLAYBACK); }
        long length() throws Problem { checkActive(); return authorized.bytes; }
        synchronized int read(long position, byte[] buffer, int offset, int size) throws Problem {
            checkActive();
            if (position < 0 || buffer == null || offset < 0 || size < 0 || size > buffer.length - offset) {
                throw new Problem(Stage.PLAYBACK, Kind.INVALID);
            }
            if (size == 0) return 0;
            if (position >= authorized.bytes) return -1;
            int count = (int)Math.min(authorized.bytes - position, Math.min(256 << 10, size));
            String range = position + "-" + (position + count - 1);
            Map<String, String> headers = new HashMap<>();
            headers.put("X-Plex-Session-Identifier", session);
            headers.put("Accept", "audio/*, application/ogg, application/octet-stream");
            headers.put("Range", "bytes=" + range);
            try {
                String expected = authorized.condition(lease);
                if (expected != null) headers.put("If-Match", expected);
                Response reply = lease.range(gate, authorized.path, headers);
                if (reply.status != 206 || reply.data.length != count ||
                        !Integer.toString(count).equals(reply.headers.get("Content-Length")) ||
                        !("bytes " + range + "/" + authorized.bytes).equals(reply.headers.get("Content-Range"))) {
                    throw new Problem(Stage.PLAYBACK, Kind.INVALID);
                }
                String validator = reply.headers.get("ETag");
                if (!strongTag(validator)) throw new Problem(Stage.PLAYBACK, Kind.VERSION);
                String type = reply.headers.getOrDefault("Content-Type", "").split(";", 2)[0].trim().toLowerCase(Locale.ROOT);
                if ((!type.matches("audio/[a-z0-9.+_-]+") || type.contains("mpegurl") || type.equals("audio/x-scpls")) &&
                        !type.equals("application/octet-stream") && !type.equals("application/ogg")) {
                    throw new Problem(Stage.PLAYBACK, Kind.INVALID);
                }
                authorized.deliver(lease, gate, validator, type, reply.data, buffer, offset);
                return count;
            } catch (Problem failure) {
                close();
                throw failure;
            }
        }
    }
}
