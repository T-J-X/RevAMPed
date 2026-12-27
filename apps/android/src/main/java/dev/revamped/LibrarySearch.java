package dev.revamped;

import java.util.*;
import java.util.concurrent.*;
import java.util.function.*;

/** A captured metadata view. Background matching never walks a live catalog or a live playlist. */
final class LibrarySearch {
    static final class Edition {
        final String key, name;
        final boolean offline, snapshot;
        final int total;
        final List<Library.Entry> entries;
        private final int[] offsets;

        int ordinal(int index) { return offsets == null ? index + 1 : offsets[index] + 1; }

        private Edition(Library library, String key, Set<String> ready) {
            this.key = key;
            offline = ready != null;
            Library.Playlist live = library.playlists.get(key);
            String reason = "playlist/" + key;
            List<String> frozen = offline ? library.pins.get(reason) : null;
            snapshot = frozen != null;
            entries = new ArrayList<>();
            if (snapshot) {
                name = library.savedNames.getOrDefault(reason, live == null ? "" : live.name);
                total = frozen.size();
                offsets = new int[total];
                for (int i = 0; i < total; i++) {
                    String id = frozen.get(i);
                    // Snapshot row keys distinguish duplicates for focus. They are never persisted
                    // into the editable list or reused as a playback occurrence.
                    if (ready.contains(id)) {
                        offsets[entries.size()] = i;
                        entries.add(new Library.Entry("saved/" + i, id, library.digests.get(id)));
                    }
                }
            } else {
                name = live.name;
                total = live.entries.size();
                offsets = offline ? new int[total] : null;
                for (int i = 0; i < total; i++) {
                    Library.Entry entry = live.entries.get(i);
                    if (offline && !ready.contains(entry.id)) continue;
                    if (offline) offsets[entries.size()] = i;
                    entries.add(entry);
                }
            }
        }
        static Edition get(Library library, String key, boolean offline) {
            if (!library.playlists.containsKey(key) &&
                    !(offline && library.pins.containsKey("playlist/" + key))) return null;
            return new Edition(library, key, offline ? library.ready() : null);
        }
        String heading() { return name.isEmpty() ? "Saved playlist" : name; }
        String availability() {
            return entries.size() + " of " + total + " ready · " + (snapshot ? "Saved playlist" : "Current playlist");
        }
    }

    static final class Source {
        final List<Track> records = new ArrayList<>();
        final List<Edition> collections = new ArrayList<>();

        static Source browse(Library library, boolean offline, boolean favourites, boolean playlists) {
            Source source = new Source();
            Set<String> ready = offline ? library.ready() : null;
            for (Track track : library.tracks.values()) {
                if (offline && !ready.contains(track.id)) continue;
                if (favourites && !library.favourites.contains(track.id)) continue;
                source.records.add(track);
            }
            if (playlists) {
                LinkedHashSet<String> keys = new LinkedHashSet<>(library.playlists.keySet());
                if (offline) for (String reason : library.pins.keySet()) {
                    if (reason.startsWith("playlist/")) keys.add(reason.substring("playlist/".length()));
                }
                for (String key : keys) {
                    Edition edition = new Edition(library, key, ready);
                    if (!offline || !edition.entries.isEmpty()) source.collections.add(edition);
                }
            }
            return source;
        }
        static Source within(Library library, Edition edition) {
            Source source = new Source();
            for (Library.Entry entry : edition.entries) source.records.add(library.tracks.get(entry.id));
            return source;
        }
        Result all() { return new Result(records, collections, null, Collections.emptySet()); }

        Result filter(TagSearch query, BooleanSupplier current) {
            if (query.empty()) return all();
            List<Track> matching = new ArrayList<>();
            List<Edition> lists = new ArrayList<>();
            Set<String> hitIDs = new HashSet<>(), byContents = new HashSet<>();
            BitSet positions = new BitSet(records.size());
            for (int i = 0; i < records.size(); i++) {
                if ((i & 63) == 0 && !current.getAsBoolean()) return null;
                Track track = records.get(i);
                if (!query.matches(track.tags)) continue;
                matching.add(track);
                positions.set(i);
                if (!collections.isEmpty()) hitIDs.add(track.id);
            }
            for (Edition edition : collections) {
                if (!current.getAsBoolean()) return null;
                if (query.matchesName(edition.name)) {
                    lists.add(edition);
                } else if (!hitIDs.isEmpty()) {
                    int count = 0;
                    for (Library.Entry entry : edition.entries) {
                        if ((count++ & 63) == 0 && !current.getAsBoolean()) return null;
                        if (!hitIDs.contains(entry.id)) continue;
                        lists.add(edition);
                        byContents.add(edition.key);
                        break;
                    }
                }
            }
            return new Result(matching, lists, positions, byContents);
        }
    }

    static final class Result {
        final List<Track> records;
        final List<Edition> collections;
        final BitSet positions; // Null only for an unfiltered presentation.
        final Set<String> byContents;
        Result(List<Track> records, List<Edition> collections, BitSet positions, Set<String> byContents) {
            this.records = records; this.collections = collections;
            this.positions = positions; this.byContents = byContents;
        }
        boolean filtered() { return positions != null; }
        List<String> ids() {
            List<String> ids = new ArrayList<>(records.size());
            for (Track track : records) ids.add(track.id);
            return ids;
        }
    }

    // One running scan and one most-recent pending request. A newer presentation, stop
    // or source switch invalidates both queued work and any posted UI callback.
    final ThreadPoolExecutor worker = new ThreadPoolExecutor(1, 1, 15L, TimeUnit.SECONDS, new LinkedBlockingQueue<>());
    private volatile long generation;
    private Future<?> pending;
    LibrarySearch() { worker.allowCoreThreadTimeOut(true); }
    long version() { return generation; }
    boolean busy() { return pending != null; }
    void retire() {
        generation++;
        if (pending != null) {
            pending.cancel(false);
            if (pending instanceof Runnable) worker.remove((Runnable)pending);
            pending = null;
        }
    }
    void close() { retire(); worker.shutdownNow(); }
    void run(RevAMPed app, Source source, TagSearch query, Consumer<Result> complete) {
        retire();
        if (query.empty()) { complete.accept(source.all()); return; }
        long ticket = generation;
        Library library = app.library;
        pending = worker.submit(() -> {
            Result result = source.filter(query, () -> generation == ticket);
            if (result == null || generation != ticket) return;
            app.main.post(() -> {
                if (generation == ticket && library == app.library) {
                    pending = null;
                    complete.accept(result);
                }
            });
        });
    }
}
