package dev.revamped;

import java.nio.charset.StandardCharsets;
import java.util.*;

/** One scoped, immutable catalogue is translated to ordinals before entering PrismCore. */
final class Discovery {
    static { System.loadLibrary("prismcore"); }

    static native int[] rank(int[] rows, int options, int limit);
    enum Basis { PERSONAL, CURRENT, LISTS, PLAYLIST, SONG }

    static final class Hit {
        static final int SAME_ARTIST = 1;
        final Track track, anchor;
        final int relation;
        final String reason;
        Hit(Track track, Track anchor, int relation, String reason) {
            this.track = track; this.anchor = anchor; this.relation = relation; this.reason = reason;
        }
    }

    static final class Selection {
        static final Selection EMPTY = new Selection(Collections.emptyList(), Basis.PERSONAL);
        final List<Hit> hits;
        final Basis basis;
        Selection(List<Hit> hits, Basis basis) { this.hits = hits; this.basis = basis; }
        boolean empty() { return hits.isEmpty(); }
    }

    static List<Hit> suggestions(List<Track> tracks, Set<String> favourites, Set<String> seeds,
                                 Set<String> excluded, Set<String> unavailable, Set<String> retained,
                                 boolean offline, long utcDay, int limit) {
        if (tracks.isEmpty()) return Collections.emptyList();
        Catalog input = new Catalog(tracks.get(0).libraryScope, tracks, favourites, excluded, unavailable,
                retained, offline, utcDay, Collections.emptySet(), Collections.emptyMap());
        return input.select(seeds.isEmpty() ? Basis.PERSONAL : Basis.PLAYLIST, seeds, limit).hits;
    }

    private static boolean meaningful(String value, String placeholder) {
        return !value.isEmpty() && !"unknown".equals(value) && !value.equals(placeholder);
    }
    static boolean knownGenre(String name) {
        return name.length() <= 256 && name.getBytes(StandardCharsets.UTF_8).length <= 256 &&
                meaningful(TagSearch.fold(name), "unknown genre");
    }

    /** Order is deliberately independent of input page or picker order. Each fallback changes
     * only the seed flags on this worker's rows. Nothing is cached across listener changes. */
    static final class Catalog {
        private final List<Track> records;
        private final Set<String> favourites, hidden;
        private final int[] rows;
        private final int options;
        private boolean valid;
        private static final int STRIDE = 8, FLAGS = 5;

        Catalog(String scope, List<Track> tracks, Set<String> favourites, Set<String> excluded,
                Set<String> unavailable, Set<String> retained, boolean offline, long utcDay,
                Set<String> hidden, Map<String, ListeningHistory.Evidence> observed) {
            if (tracks.size() > 250000) throw new IllegalArgumentException("Catalogue limit");
            this.favourites = favourites;
            this.hidden = hidden;
            options = (offline ? 1 : 0) | (((int)utcDay & 65535) << 2);
            records = new ArrayList<>(tracks);
            records.sort(Comparator.comparing(track -> track.id));
            int count = 0;
            for (Track next : records) {
                if (count > 0 && next.id.equals(records.get(count - 1).id)) {
                    if (next != records.get(count - 1)) { rows = new int[0]; return; }
                    continue;
                }
                records.set(count++, next);
            }
            records.subList(count, records.size()).clear();
            rows = new int[records.size() * STRIDE];
            Map<String, Integer> codes = new HashMap<>();
            for (int index = 0; index < records.size(); index++) {
                if ((index & 255) == 0 && Thread.currentThread().isInterrupted()) return;
                Track track = records.get(index);
                if (!scope.equals(track.libraryScope)) return;
                String id = track.id;
                int start = index * STRIDE;
                rows[start] = index + 1;
                // A compilation can use the same server artist ID for several distinct credits.
                if (!track.artistID.isEmpty() && meaningful(track.tags.artist, "unknown artist")) {
                    rows[start + 1] = code(codes, track.artistID + "\0" + track.artist);
                }
                if (!track.albumID.isEmpty() && meaningful(track.tags.album, "unknown album")) {
                    rows[start + 2] = code(codes, track.albumID);
                }
                if (meaningful(track.tags.genre, "unknown genre") && track.genre.length() <= 256 &&
                        track.genre.getBytes(StandardCharsets.UTF_8).length <= 256) {
                    rows[start + 3] = code(codes, track.tags.genre);
                }
                rows[start + 4] = track.year;
                boolean liked = favourites.contains(id);
                boolean downrated = track.rating > 0 && track.rating <= 2 && !liked;
                rows[start + FLAGS] = (liked || track.rating >= 8 ? 1 : 0)
                        | (excluded.contains(id) ? 4 : 0)
                        | (retained.contains(id) || !track.study() && !track.remote ? 8 : 0)
                        | (unavailable.contains(id) ? 16 : 0)
                        | (hidden.contains(id) || downrated ? 32 : 0);
                rows[start + 7] = -1;
                ListeningHistory.Evidence plays = observed.get(id);
                if (plays == null || plays.count <= 0 || plays.age < 0 || plays.age >= ListeningHistory.DAYS) continue;
                boolean repeat = plays.count >= 2 && plays.age >= 30;
                if (!repeat && rows[start + 1] == 0 && rows[start + 2] == 0 && rows[start + 3] == 0) continue;
                rows[start + 6] = plays.count;
                rows[start + 7] = plays.age;
            }
            valid = !records.isEmpty();
        }

        Selection select(Basis basis, Set<String> seeds, int limit) {
            if (!valid || Thread.currentThread().isInterrupted()) return Selection.EMPTY;
            if (limit < 1 || limit > 50) throw new IllegalArgumentException("Mix limit");
            boolean seeded = basis != Basis.PERSONAL;
            if (seeded && seeds.isEmpty() || basis == Basis.SONG && seeds.size() != 1) return Selection.EMPTY;
            int explicit = -1, former = 0;
            for (int i = 0; i < records.size(); i++) {
                if ((i & 255) == 0 && Thread.currentThread().isInterrupted()) return Selection.EMPTY;
                int slot = i * STRIDE + FLAGS;
                rows[slot] &= ~2;
                if (!seeded) continue;
                String id = records.get(i).id;
                if (!seeds.contains(id)) continue;
                if (basis == Basis.SONG) {
                    if (hidden.contains(id) || (rows[slot] & 16) != 0 ||
                            (options & 1) != 0 && (rows[slot] & 8) == 0) return Selection.EMPTY;
                    // A deliberate request can use a low-rated source. It never changes a rating.
                    explicit = slot;
                    former = rows[slot];
                    rows[slot] &= ~32;
                }
                rows[slot] |= 2;
            }
            if (basis == Basis.SONG && explicit < 0) return Selection.EMPTY;
            int[] result = rank(rows, options | (seeded ? 2 : 0), limit);
            if (explicit >= 0) rows[explicit] = former;
            if (result == null) throw new IllegalArgumentException("Unsupported recommendation snapshot");
            if (Thread.currentThread().isInterrupted()) return Selection.EMPTY;
            List<Hit> hits = new ArrayList<>();
            for (int i = 0; i < result.length; i += 4) {
                Track track = records.get(result[i]), anchor = records.get(result[i + 2]);
                int code = result[i + 1];
                if (seeded && (code < 1 || code > 3 || !seeds.contains(anchor.id))) continue;
                String reason;
                switch (code) {
                    case Hit.SAME_ARTIST: reason = "More from " + track.artist; break;
                    case 2: reason = "Also on " + track.album; break;
                    case 3: reason = track.genre + " like “" + anchor.title() + "”"; break;
                    case 4: reason = favourites.contains(track.id) ?
                            "In your favourites" : "Rated highly in this library"; break;
                    case 5: reason = "Played more than once, last heard at least 30 days ago"; break;
                    default: continue;
                }
                hits.add(new Hit(track, anchor, code, reason));
            }
            return hits.isEmpty() ? Selection.EMPTY : new Selection(hits, basis);
        }
    }

    private static int code(Map<String, Integer> codes, String value) {
        Integer existing = codes.get(value);
        if (existing != null) return existing;
        int ordinal = codes.size() + 1;
        codes.put(value, ordinal);
        return ordinal;
    }
}
