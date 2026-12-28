package dev.revamped;

import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

import java.util.*;

/** One person's ordered curation snapshot. Queue, playlist and recording identities never alias. */
final class Library {
    static final String STUDY = "study-v1", DEVICE = "device-v1";
    static final class Entry {
        final String uid, id;
        // Set only when the listener picked a retained edition through Downloads.
        final String savedDigest;
        Entry(String id) { this(UUID.randomUUID().toString(), id, null); }
        Entry(String uid, String id, String savedDigest) { this.uid = uid; this.id = id; this.savedDigest = savedDigest; }
    }

    static final class Playlist {
        final String key;
        String name;
        final List<Entry> entries = new ArrayList<>();

        Playlist(String key, String name) {
            this.key = key;
            rename(name);
        }

        void rename(String value) {
            if (value.trim().isEmpty() || value.length() > 128) throw new IllegalArgumentException();
            name = value.trim();
        }

        List<String> ids() { return Library.ids(entries); }

        int append(List<String> selected, boolean skipExisting) {
            Set<String> present = new HashSet<>(ids());
            int before = entries.size();
            for (String id : selected) {
                if (!skipExisting || present.add(id)) entries.add(new Entry(id));
            }
            return entries.size() - before;
        }
        Playlist copy() {
            Playlist copy = new Playlist(key, name);
            copy.entries.addAll(entries);
            return copy;
        }
    }

    static final class Queue {
        final List<Entry> entries = new ArrayList<>();
        final List<Entry> original = new ArrayList<>();
        int index, positionMs, repeat; // 0 Off, 1 All, 2 One

        // One reversible order change, scoped to this queue in memory. Never capture
        // the transport, current selection, cursor, listening credit or repeat mode.
        static final class Undo {
            private final List<Entry> order, unshuffled;
            private final Set<Entry> added;
            private Undo(Queue queue, List<Entry> additions) {
                order = new ArrayList<>(queue.entries);
                unshuffled = new ArrayList<>(queue.original);
                added = additions.isEmpty() ? Collections.emptySet() : new HashSet<>(additions);
            }
        }
        private Undo pending;
        Undo undo() { return pending; }
        void forgetUndo() { pending = null; }
        private void remember() { pending = new Undo(this, Collections.emptyList()); }
        private void selected() {
            // Once an inserted occurrence becomes current, dropping it would undo
            // playback itself. Expire this action even if the listener skips back.
            if (pending != null && pending.added.contains(current())) pending = null;
        }
        boolean restore(Undo operation) {
            if (operation == null || operation != pending) return false;
            pending = null;
            // Entry instances are immutable and intentionally unique for repeats.
            int cursor = operation.order.indexOf(current());
            if (cursor < 0) return false;
            entries.clear();
            entries.addAll(operation.order);
            original.clear();
            original.addAll(operation.unshuffled);
            index = cursor;
            return true;
        }
        Queue copy() {
            Queue copy = new Queue();
            copy.entries.addAll(entries);
            copy.original.addAll(original);
            copy.index = index;
            copy.positionMs = positionMs;
            copy.repeat = repeat;
            return copy;
        }
        Entry current() { return entries.isEmpty() ? null : entries.get(index); }
        List<String> upcoming(boolean includeCurrent) {
            if (entries.isEmpty()) return Collections.emptyList();
            return ids(entries.subList(index + (includeCurrent ? 0 : 1), entries.size()));
        }
        void replace(List<String> ids) { replace(ids, null); }
        void replace(List<String> ids, Map<String, String> saved) {
            forgetUndo();
            entries.clear();
            original.clear();
            index = 0;
            positionMs = 0;
            add(ids, false, saved);
        }
        void add(List<String> ids, boolean next) { add(ids, next, null); }
        void add(List<String> ids, boolean next, Map<String, String> saved) {
            if (ids.isEmpty()) return;
            List<Entry> additions = new ArrayList<>();
            for (String id : ids) additions.add(saved == null ? new Entry(id) :
                    new Entry(UUID.randomUUID().toString(), id, Objects.requireNonNull(saved.get(id))));
            pending = entries.isEmpty() ? null : new Undo(this, additions);
            if (!original.isEmpty()) {
                original.addAll(next ? original.indexOf(current()) + 1 : original.size(), additions);
            }
            entries.addAll(next && current() != null ? index + 1 : entries.size(), additions);
        }
        void select(String uid) {
            int selection = locate(entries, uid);
            if (selection < 0) return;
            index = selection;
            positionMs = 0;
            selected();
        }
        boolean advance(boolean ended) {
            if (current() == null) return false;
            positionMs = 0;
            if (ended && repeat == 2) return true;
            if (index + 1 < entries.size()) { index++; selected(); return true; }
            if (repeat == 1) { index = 0; selected(); return true; }
            return false;
        }
        void clearUpcoming() {
            if (entries.size() <= index + 1) return;
            remember();
            original.removeAll(entries.subList(index + 1, entries.size()));
            entries.subList(index + 1, entries.size()).clear();
        }
        boolean editUpcoming(String uid, int step) {
            int target = locate(entries, uid);
            if (target <= index || target + step <= index || target + step >= entries.size()) return false;
            remember();
            if (step == 0) original.remove(entries.get(target));
            return edit(entries, uid, step);
        }
        void shuffle(Random random) {
            if (original.isEmpty()) {
                if (entries.size() - index < 3) return;
                remember();
                original.addAll(entries);
                Collections.shuffle(entries.subList(index + 1, entries.size()), random);
            } else {
                remember();
                Entry playing = current();
                entries.clear();
                entries.addAll(original);
                original.clear();
                index = entries.indexOf(playing);
            }
        }
    }

    final boolean study, connected;
    private final String remoteScope;
    final Map<String, Track> tracks = new LinkedHashMap<>();
    final Map<String, Playlist> playlists = new LinkedHashMap<>();
    final Set<String> favourites = new LinkedHashSet<>();
    // High ratings are supplied only by the in-memory connected catalogue.
    boolean rated;
    ListeningHistory history = new ListeningHistory();
    final Set<String> hidden = new LinkedHashSet<>();
    // Keys are retention reasons. A playlist pin is a frozen snapshot, including duplicates.
    final Map<String, List<String>> pins = new LinkedHashMap<>();
    final Map<String, String> savedNames = new HashMap<>();
    final Map<String, String> digests = new HashMap<>();
    final Set<String> unavailable = new HashSet<>();
    final Set<String> damaged = new HashSet<>();
    Queue queue = new Queue();

    Library(boolean study) { this(study, null); }
    Library(boolean study, String remoteScope) {
        if (study && remoteScope != null) throw new IllegalArgumentException();
        this.study = study;
        this.remoteScope = remoteScope;
        connected = remoteScope != null;
    }
    String scope() { return connected ? remoteScope : study ? STUDY : DEVICE; }
    Track current() { return queue.current() == null ? null : tracks.get(queue.current().id); }

    Library copy() {
        Library result = new Library(study, remoteScope);
        result.tracks.putAll(tracks);
        for (Playlist playlist : playlists.values()) result.playlists.put(playlist.key, playlist.copy());
        result.favourites.addAll(favourites);
        result.rated = rated;
        result.history = history.copy();
        result.hidden.addAll(hidden);
        result.pins.putAll(pins);
        result.savedNames.putAll(savedNames);
        result.digests.putAll(digests);
        result.unavailable.addAll(unavailable);
        result.damaged.addAll(damaged);
        result.queue = queue.copy();
        return result;
    }

    static List<String> ids(List<Entry> entries) {
        List<String> ids = new ArrayList<>();
        for (Entry entry : entries) ids.add(entry.id);
        return ids;
    }

    static int locate(List<Entry> entries, String uid) {
        for (int i = 0; i < entries.size(); i++) if (entries.get(i).uid.equals(uid)) return i;
        return -1;
    }

    static boolean edit(List<Entry> entries, String uid, int step) {
        int index = locate(entries, uid);
        if (index < 0 || index + step < 0 || index + step >= entries.size()) return false;
        if (step == 0) entries.remove(index);
        else Collections.swap(entries, index, index + step);
        return true;
    }

    Playlist create(String name, List<String> ids) {
        Playlist playlist = new Playlist(UUID.randomUUID().toString(), name);
        playlist.append(ids, false);
        playlists.put(playlist.key, playlist);
        return playlist;
    }

    void completed() { history.finish(queue.current()); }

    Set<String> retained() {
        Set<String> ids = new HashSet<>();
        for (List<String> pin : pins.values()) ids.addAll(pin);
        return ids;
    }
    Set<String> ready() {
        Set<String> ids = retained();
        ids.retainAll(digests.keySet());
        ids.removeAll(damaged);
        return ids;
    }

    Map<String, String> savedEdition(List<String> ids) {
        if (!study || ids.isEmpty() || !ready().containsAll(ids)) return null;
        Map<String, String> binding = new HashMap<>();
        for (String id : ids) binding.put(id, digests.get(id));
        return binding;
    }
    boolean available(Entry entry) {
        return entry.savedDigest == null || (study && entry.savedDigest.equals(digests.get(entry.id)) &&
                !damaged.contains(entry.id) && retained().contains(entry.id));
    }

    private boolean playableRecording(String id) {
        Track track = tracks.get(id);
        return track != null && track.libraryScope.equals(scope()) &&
                !unavailable.contains(id) && !damaged.contains(id);
    }

    // Admit the whole selection before changing the queue. Preserve order and duplicates.
    boolean acceptsQueue(List<String> ids, Map<String, String> saved) {
        if (ids.isEmpty() || saved != null && !saved.equals(savedEdition(ids))) return false;
        for (String id : ids) if (!playableRecording(id)) return false;
        return true;
    }

    // Recheck at dispatch. The file is still verified on the preparation worker before decoding.
    boolean dispatchable(Entry entry) {
        return entry != null && playableRecording(entry.id) && available(entry);
    }

    boolean hasEvidence(Playlist source) {
        return source == null ? rated || !favourites.isEmpty() || history.count() > 0 : !source.entries.isEmpty();
    }

    boolean allowsMix(Track track, boolean offline) {
        return track != null && scope().equals(track.libraryScope) && tracks.get(track.id) == track &&
                !unavailable.contains(track.id) && !damaged.contains(track.id) && !hidden.contains(track.id) &&
                (!offline || ready().contains(track.id));
    }

    /** Capture references to immutable tracks and copy the signals on this thread. The worker
     * receives no live collection, account, decoder or permission to play. */
    java.util.function.Supplier<Discovery.Selection> selectionRequest(
            Playlist source, Track anchor, boolean offline, long day, boolean dailyFallback) {
        boolean personal = hasEvidence(null);
        if (source != null && (playlists.get(source.key) != source || source.entries.isEmpty())) return null;
        if (anchor != null && !allowsMix(anchor, offline)) return null;
        boolean daily = dailyFallback && anchor == null && source == null;
        Entry now = queue.current();
        String current = daily && now != null && available(now) ? now.id : null;
        if (anchor == null && source == null && !personal && current == null && (!daily || playlists.isEmpty())) {
            return null;
        }
        String scope = scope();
        List<Track> catalog = new ArrayList<>(tracks.values());
        Set<String> seeds = new HashSet<>();
        if (anchor != null) seeds.add(anchor.id);
        else if (source != null) seeds.addAll(source.ids());
        else if (daily) for (Playlist list : playlists.values()) {
            for (Entry item : list.entries) seeds.add(item.id);
        }
        Set<String> excluded = new HashSet<>();
        for (Entry item : queue.entries) excluded.add(item.id);
        Set<String> blocked = new HashSet<>(unavailable);
        blocked.addAll(damaged);
        Set<String> liked = new HashSet<>(favourites), omitted = new HashSet<>(hidden), local = ready();
        ListeningHistory plays = history.copy();
        boolean explicit = anchor != null, playlist = source != null;
        return () -> {
            Discovery.Catalog input = new Discovery.Catalog(scope, catalog, liked, excluded, blocked, local, offline,
                    day, omitted, plays.evidence((int)day));
            if (explicit) return input.select(Discovery.Basis.SONG, seeds, 12);
            if (playlist) return input.select(Discovery.Basis.PLAYLIST, seeds, 8);
            if (personal) {
                Discovery.Selection picks = input.select(Discovery.Basis.PERSONAL, Collections.emptySet(), 8);
                if (!picks.empty()) return picks;
            }
            if (current != null) {
                Discovery.Selection picks = input.select(Discovery.Basis.CURRENT, Collections.singleton(current), 8);
                if (!picks.empty()) return picks;
            }
            return daily ? input.select(Discovery.Basis.LISTS, seeds, 8) : Discovery.Selection.EMPTY;
        };
    }

    // Personal-only requests keep the distinction between a preference and a fallback.
    java.util.function.Supplier<List<Discovery.Hit>> mixRequest(Playlist source, boolean offline, long day) {
        java.util.function.Supplier<Discovery.Selection> request = selectionRequest(source, null, offline, day, false);
        return request == null ? Collections::emptyList : () -> request.get().hits;
    }
    List<Discovery.Hit> suggestions(Playlist source, boolean offline, long day) {
        return mixRequest(source, offline, day).get();
    }

    static Library read(boolean study, String fixture, String saved) throws JSONException {
        Library result = new Library(study);
        JSONObject stored = saved == null ? null : new JSONObject(saved);
        if (stored != null) requireScope(result, stored);
        if (study || stored != null) {
            JSONObject catalog = study ? new JSONObject(fixture) : stored;
            requireScope(result, catalog);
            JSONArray tracks = catalog.getJSONArray("tracks");
            for (int i = 0; i < tracks.length(); i++) {
                Track track = new Track(tracks.getJSONObject(i), study);
                if (result.tracks.put(track.id, track) != null) throw new JSONException("Repeated recording");
            }
            if (study && stored == null) {
                result.favourites.addAll(result.readIds(catalog.getJSONArray("favourites")));
                result.create("Night train", result.readIds(catalog.getJSONArray("playlist")));
            }
        }
        if (stored == null) return result;
        result.favourites.addAll(result.readIds(stored.getJSONArray("favourites")));
        if (stored.has("hidden")) result.hidden.addAll(result.readIds(stored.getJSONArray("hidden")));
        JSONArray playlistData = stored.getJSONArray("playlists");
        Set<String> occurrences = new HashSet<>();
        for (int i = 0; i < playlistData.length(); i++) {
            JSONObject item = playlistData.getJSONObject(i);
            Playlist playlist = new Playlist(uuid(item.getString("key")), item.getString("name"));
            playlist.entries.addAll(result.readEntries(item.getJSONArray("entries"), occurrences, false));
            if (result.playlists.put(playlist.key, playlist) != null) throw new JSONException("Repeated playlist");
        }
        JSONObject q = stored.getJSONObject("queue");
        Queue queue = result.queue;
        queue.entries.addAll(result.readEntries(q.getJSONArray("entries"), occurrences, true));
        queue.index = q.getInt("index");
        queue.positionMs = q.getInt("positionMs");
        queue.repeat = q.getInt("repeat");
        if (queue.index < 0 || queue.index >= Math.max(1, queue.entries.size()) ||
            queue.repeat < 0 || queue.repeat > 2 || queue.positionMs < 0 ||
            (result.current() != null && queue.positionMs > result.current().durationMs)) {
            throw new JSONException("Invalid queue");
        }
        JSONArray original = q.getJSONArray("original");
        if (original.length() != 0) {
            Map<String, Entry> byKey = new HashMap<>();
            for (Entry e : queue.entries) byKey.put(e.uid, e);
            for (int i = 0; i < original.length(); i++) {
                Entry e = byKey.remove(original.getString(i));
                if (e == null) throw new JSONException("Unknown occurrence");
                queue.original.add(e);
            }
            if (!byKey.isEmpty()) throw new JSONException("Incomplete queue");
        }
        result.history.read(stored.optJSONObject("localHistory"), result);
        JSONObject pins = stored.getJSONObject("pins");
        Iterator<String> keys = pins.keys();
        while (keys.hasNext()) {
            String key = keys.next();
            if (!study || key.length() > 128) throw new JSONException("Invalid retention scope");
            result.pins.put(key, Collections.unmodifiableList(result.readIds(pins.getJSONArray(key))));
        }
        JSONObject labels = stored.optJSONObject("savedPlaylistNames");
        if (labels != null) for (String reason : result.pins.keySet()) {
            Object value = labels.opt(reason);
            if (reason.startsWith("playlist/") && value instanceof String && ((String)value).length() <= 128 &&
                    !((String)value).trim().isEmpty()) result.savedNames.put(reason, (String)value);
        }
        JSONObject digests = stored.getJSONObject("digests");
        for (String id : result.retained()) {
            String hash = digests.getString(id);
            if (!hash.matches("[0-9a-f]{64}")) throw new JSONException("Invalid study checksum");
            result.digests.put(id, hash);
        }
        return result;
    }
    private static void requireScope(Library result, JSONObject object) throws JSONException {
        if (object.getInt("schemaVersion") != 1 || !result.scope().equals(object.getString("scope"))) {
            throw new JSONException("Unsupported library");
        }
    }
    private static String uuid(String id) throws JSONException {
        if (!id.matches("[0-9a-f-]{36}") || !UUID.fromString(id).toString().equals(id)) {
            throw new JSONException("Invalid identity");
        }
        return id;
    }
    private List<String> readIds(JSONArray data) throws JSONException {
        List<String> ids = new ArrayList<>();
        for (int i = 0; i < data.length(); i++) {
            String id = data.getString(i);
            if (!tracks.containsKey(id)) throw new JSONException("Unknown recording");
            ids.add(id);
        }
        return ids;
    }
    private List<Entry> readEntries(JSONArray data, Set<String> occurrences, boolean queue) throws JSONException {
        List<Entry> entries = new ArrayList<>();
        for (int i = 0; i < data.length(); i++) {
            JSONObject item = data.getJSONObject(i);
            String uid = uuid(item.getString("uid")), id = item.getString("id");
            if (!tracks.containsKey(id) || !occurrences.add(uid)) throw new JSONException("Invalid occurrence");
            String digest = item.has("savedDigest") ? item.getString("savedDigest") : null;
            if (digest != null && (!study || !queue || !digest.matches("[a-f0-9]{64}"))) {
                throw new JSONException("Invalid saved occurrence");
            }
            entries.add(new Entry(uid, id, digest));
        }
        return entries;
    }
    private static JSONArray entries(List<Entry> entries) throws JSONException {
        JSONArray encoded = new JSONArray();
        for (Entry entry : entries) {
            JSONObject item = new JSONObject().put("uid", entry.uid).put("id", entry.id);
            if (entry.savedDigest != null) item.put("savedDigest", entry.savedDigest);
            encoded.put(item);
        }
        return encoded;
    }
    String encode() throws JSONException {
        if (connected) throw new JSONException("Connected catalogs are memory-only");
        JSONArray savedTracks = new JSONArray(), lists = new JSONArray(), original = new JSONArray();
        if (!study) for (Track track : tracks.values()) savedTracks.put(track.json());
        for (Playlist playlist : playlists.values()) {
            lists.put(new JSONObject().put("key", playlist.key).put("name", playlist.name)
                    .put("entries", entries(playlist.entries)));
        }
        for (Entry entry : queue.original) original.put(entry.uid);
        JSONObject savedQueue = new JSONObject().put("entries", entries(queue.entries))
                .put("original", original).put("index", queue.index).put("positionMs", queue.positionMs)
                .put("repeat", queue.repeat);
        JSONObject savedPins = new JSONObject();
        for (String pin : pins.keySet()) savedPins.put(pin, new JSONArray(pins.get(pin)));
        return new JSONObject().put("schemaVersion", 1).put("scope", scope()).put("tracks", savedTracks)
                .put("favourites", new JSONArray(favourites)).put("hidden", new JSONArray(hidden))
                .put("localHistory", history.json()).put("playlists", lists).put("queue", savedQueue)
                .put("pins", savedPins).put("digests", new JSONObject(digests))
                .put("savedPlaylistNames", new JSONObject(savedNames)).toString();
    }
}
