package dev.revamped;

import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

import java.util.Locale;

/** Immutable source facts. A filename or fallback title never supplies an artist, genre or quality. */
final class Track {
    final String id, title, artist, album, artistID, albumID, genre, codec, container;
    final int year, toneHz, durationMs, disc, number, sourceRate;
    final int sourceBits, sourceKbps, labelRate, rating;
    final String libraryScope;
    final boolean explicit;
    final int[] art;
    final long bytes;
    final boolean cover, remote;
    private final String artworkKey;
    final TagSearch.Tags tags;

    Track(JSONObject o, boolean study) throws JSONException { this(o, study, null); }
    Track(JSONObject o, boolean study, String remoteScope) throws JSONException {
        remote = remoteScope != null;
        if (remote && !remoteScope.matches("[a-f0-9]{64}")) throw new JSONException("Invalid recording scope");
        libraryScope = remote ? remoteScope : study ? Library.STUDY : Library.DEVICE;
        if (remote && study) throw new JSONException("Mixed recording scope");
        id = o.getString("id");
        if (!id.matches(study ? "t[0-9]{2}" : "[a-f0-9]{64}")) throw new JSONException("Bad recording identity");
        artworkKey = remote ? o.optString("artworkKey", id) : "";
        if (remote && !artworkKey.matches("[a-f0-9]{64}")) throw new JSONException("Bad artwork scope");
        title = text(o, "title");
        artist = text(o, "artist");
        album = text(o, "album");
        artistID = text(o, "artistID");
        albumID = text(o, "albumID");
        genre = text(o, "genre");
        year = o.optInt("year", 0);
        durationMs = o.getInt("durationMs");
        toneHz = study ? o.getInt("toneHz") : 0;
        int hz = !remote && o.opt("sourceRate") instanceof Integer ? o.getInt("sourceRate") : 0;
        sourceRate = study ? StudyTone.RATE : hz >= 8000 && hz <= 768000 ? hz : 0;
        // Source catalogue facts can label a remote recording without changing the
        // decoder's session rate or claiming an output format.
        labelRate = remote ? positive(o, "sourceRate", 1000, 1536000) : sourceRate;
        sourceBits = study ? 16 : positive(o, "sourceBits", 1, 64);
        sourceKbps = study ? 0 : positive(o, "sourceKbps", 1, 1000000);
        rating = remote ? positive(o, "rating", 1, 10) : 0;
        explicit = SongLabels.declaredExplicit(o.opt("advisory"));
        disc = o.optInt("disc", 0);
        number = o.optInt("number", 0);
        bytes = study ? StudyTone.size(durationMs) : o.getLong("bytes");
        codec = study ? "PCM 16-bit · 44.1 kHz · mono" : text(o, "codec");
        container = study ? "WAV" : text(o, "container");
        cover = !study && !remote && o.optBoolean("cover");
        if (durationMs <= 0 || year < 0 || year > 9999 || bytes <= 0 ||
            (study && (durationMs > 30000 || toneHz < 80 || toneHz > 800))) {
            throw new JSONException("Unsupported recording");
        }
        art = new int[3];
        JSONArray colors = o.getJSONArray("art");
        for (int i = 0; i < art.length; i++) {
            String c = colors.getString(i);
            if (!c.matches("#[0-9a-fA-F]{6}")) throw new JSONException("Bad palette");
            art[i] = 0xff000000 | Integer.parseInt(c.substring(1), 16);
        }
        tags = new TagSearch.Tags(title, artist, album, genre, year,
                study ? "PCM" : remote ? codec : TagSearch.audioTag(codec), container);
    }

    private static int positive(JSONObject source, String key, int lower, int upper) {
        Object raw = source.opt(key);
        if (!(raw instanceof Integer)) return 0;
        int value = (Integer)raw;
        return value >= lower && value <= upper ? value : 0;
    }

    private static String text(JSONObject o, String key) throws JSONException {
        String v = o.opt(key) instanceof String ? o.getString(key).trim() : "";
        if (v.length() > 512) throw new JSONException("Metadata too long");
        return v;
    }

    JSONObject json() throws JSONException {
        if (remote) throw new JSONException("Remote recording cannot enter device storage");
        JSONArray colors = new JSONArray();
        for (int c : art) colors.put(String.format(Locale.ROOT, "#%06x", c & 0xffffff));
        return new JSONObject().put("id", id).put("title", title).put("artist", artist)
                .put("album", album).put("artistID", artistID).put("albumID", albumID)
                .put("genre", genre).put("year", year).put("durationMs", durationMs)
                .put("bytes", bytes).put("codec", codec).put("container", container).put("sourceRate", sourceRate)
                .put("sourceBits", sourceBits).put("sourceKbps", sourceKbps)
                .put("advisory", explicit ? "explicit" : "").put("art", colors).put("cover", cover)
                .put("disc", disc).put("number", number);
    }

    boolean study() { return toneHz > 0; }
    String scopeKey() { return remote ? "remote/" + artworkKey : study() ? "study/" + albumID : "device/" + id; }
    String title() { return title.isEmpty() ? "Untitled recording" : title; }
    String artist() { return artist.isEmpty() ? "Unknown artist" : artist; }
    String album() { return album.isEmpty() ? "Unknown album" : album; }
    String albumGroup() { return albumID.isEmpty() ? "unknown/" + id : albumID; }
}
