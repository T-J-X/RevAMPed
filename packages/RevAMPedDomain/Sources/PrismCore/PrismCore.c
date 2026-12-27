#include "PrismCore.h"

typedef char PrismRequires32BitInt[sizeof(int) == 4 ? 1 : -1];
enum { signalBudget = 48, optionMask = 0x3ffff, flagMask = 0x3f };
typedef struct { int index, weight; unsigned int shuffle; } Signal;
typedef struct { int index, reason, anchor, score; unsigned int shuffle; } Hit;

static const int *item(const int *rows, int index) {
    return rows + index * PRISM_ROW_WIDTH;
}

/* Rotate only within a modest score window. A date alone can never
   qualify a track or imply a preference. This is a deterministic shuffle. */
static unsigned int shuffledOrder(int ordinal, unsigned int day) {
    if (day == 0) return 0;
    unsigned int n = (unsigned int)ordinal * 747796405u + day * 2891336453u;
    n ^= n >> 16;
    n *= 2246822519u;
    return n ^ (n >> 13);
}

static int valid(const int *row, int previous) {
    return row[PRISM_TRACK] > previous && row[PRISM_ARTIST] >= 0 &&
        row[PRISM_ALBUM] >= 0 && row[PRISM_GENRE] >= 0 &&
        row[PRISM_YEAR] >= 0 && row[PRISM_YEAR] <= 9999 &&
        (row[PRISM_FLAGS] & ~flagMask) == 0 &&
        row[PRISM_PLAYS] >= 0 && row[PRISM_DAYS_SINCE_PLAY] >= -1;
}

static int affinity(const int *row, int options) {
    const int flags = row[PRISM_FLAGS];
    if (flags & (PRISM_UNAVAILABLE | PRISM_DISLIKED)) return 0;
    if (flags & PRISM_SEED) return 65;
    if (options & PRISM_PLAYLIST) return 0;
    if (flags & PRISM_FAVOURITE) return 45;
    const int plays = row[PRISM_PLAYS];
    if (!plays) return 0;
    return 14 + (plays < 8 ? plays * 3 : 24);
}

/* Retain a bounded set of high-signal tracks, with a small day-specific
   shuffle across equally strong evidence. No listening events are stored. */
static int stronger(Signal next, Signal prior) {
    /* Seventeen score bins alone used to make the first ordinals monopolize
       the signal budget in large, equally weighted playlists. */
    return next.weight > prior.weight ||
        (next.weight == prior.weight && next.shuffle > prior.shuffle);
}

static void retainSignal(Signal *signals, int *length, Signal next) {
    int pos = *length;
    if (pos == signalBudget && !stronger(next, signals[pos - 1])) return;
    while (pos > 0 && stronger(next, signals[pos - 1])) {
        if (pos < signalBudget) signals[pos] = signals[pos - 1];
        --pos;
    }
    signals[pos] = next;
    if (*length < signalBudget) ++*length;
}

static int same(const int *a, const int *b, int column) {
    return a[column] != 0 && a[column] == b[column];
}

static Hit evaluate(const int *rows, int index, const Signal *signals,
                    int signalCount, int options, unsigned int day) {
    const int *track = item(rows, index);
    const int flags = track[PRISM_FLAGS];
    Hit best = {index, 0, index, 0, 0};
    if ((flags & (PRISM_SEED | PRISM_EXCLUDE | PRISM_UNAVAILABLE | PRISM_DISLIKED)) ||
        ((options & PRISM_OFFLINE) && !(flags & PRISM_LOCAL_READY))) return best;

    if (!(options & PRISM_PLAYLIST)) {
        if (flags & PRISM_FAVOURITE) {
            best.reason = PRISM_SAVED_FAVOURITE;
            best.score = 68;
        }
        if (track[PRISM_PLAYS] >= 2 && track[PRISM_DAYS_SINCE_PLAY] >= 30) {
            best.reason = PRISM_REDISCOVER;
            best.score = 82;
        }
    }

    int supporting = 0;
    for (int s = 0; s < signalCount; ++s) {
        const int anchor = signals[s].index;
        if (index == anchor) continue;
        const int *seed = item(rows, anchor);
        const int album = same(track, seed, PRISM_ALBUM);
        const int artist = same(track, seed, PRISM_ARTIST);
        const int genre = same(track, seed, PRISM_GENRE);
        if (!album && !artist && !genre) continue;

        /* Album is stronger than an artist or genre coincidence. Era is
           at most a tie-breaker and can never be the explanation. */
        int score = affinity(seed, options) + (album ? 61 : artist ? 49 : 25);
        if (genre && (album || artist)) score += 6;
        if (track[PRISM_YEAR] && seed[PRISM_YEAR]) {
            const int years = track[PRISM_YEAR] - seed[PRISM_YEAR];
            if (years >= -3 && years <= 3) score += 3;
        }
        if (supporting < 4) ++supporting;
        if (score > best.score) {
            best.score = score;
            best.anchor = anchor;
            best.reason = album ? PRISM_SAME_ALBUM :
                          artist ? PRISM_SAME_ARTIST : PRISM_SAME_GENRE;
        }
    }
    if (best.reason) {
        best.shuffle = shuffledOrder(track[PRISM_TRACK], day);
        best.score += supporting * 3 + (int)(best.shuffle % 17u);
        if (track[PRISM_PLAYS] > 0 && track[PRISM_DAYS_SINCE_PLAY] >= 0 &&
            track[PRISM_DAYS_SINCE_PLAY] < 3) best.score -= 22;
    }
    return best;
}

static int ahead(Hit a, Hit b) {
    if (a.score != b.score) return a.score > b.score;
    if (a.shuffle != b.shuffle) return a.shuffle > b.shuffle;
    return a.index < b.index;
}

/* Separately retain artist leaders, album leaders and global leaders.
   Unknown album and performer tags never imply a match. */
static void retain(Hit *hits, int *length, int limit, Hit hit,
                   const int *rows, int distinctColumn) {
    int pos = *length;
    if (pos == limit && !ahead(hit, hits[limit - 1])) return;
    if (distinctColumn && item(rows, hit.index)[distinctColumn] != 0) {
        for (int k = 0; k < *length; ++k) {
            if (!same(item(rows, hit.index), item(rows, hits[k].index), distinctColumn)) continue;
            if (!ahead(hit, hits[k])) return;
            pos = k;
            break;
        }
    }
    if (pos == *length && *length < limit) ++*length;
    while (pos > 0 && ahead(hit, hits[pos - 1])) {
        if (pos < limit) hits[pos] = hits[pos - 1];
        --pos;
    }
    hits[pos] = hit;
}

int prism_recommend_v1(const int *rows, int count, int options, int *result, int limit) {
    if (count < 0 || count > PRISM_MAX_ROWS || (count && !rows) || !result ||
        limit < 1 || limit > PRISM_MAX_RESULTS || (options & ~optionMask)) return -1;
    const unsigned int day = (unsigned int)options >> PRISM_DAY_SHIFT;
    Signal signals[signalBudget];
    int signalCount = 0, previous = 0;
    for (int i = 0; i < count; ++i) {
        const int *row = item(rows, i);
        if (!valid(row, previous)) return -1;
        previous = row[PRISM_TRACK];
        const int weight = affinity(row, options);
        if (weight) {
            const unsigned int shuffle = shuffledOrder(previous, day);
            retainSignal(signals, &signalCount, (Signal){i, weight * 20 + (int)(shuffle % 17u), shuffle});
        }
    }
    if (signalCount == 0) return 0;
    Hit artists[PRISM_MAX_RESULTS], albums[PRISM_MAX_RESULTS], global[PRISM_MAX_RESULTS];
    int artistCount = 0, albumCount = 0, globalCount = 0;
    for (int i = 0; i < count; ++i) {
        const Hit hit = evaluate(rows, i, signals, signalCount, options, day);
        if (hit.reason == 0) continue;
        retain(artists, &artistCount, limit, hit, rows, PRISM_ARTIST);
        retain(albums, &albumCount, limit, hit, rows, PRISM_ALBUM);
        retain(global, &globalCount, limit, hit, rows, 0);
    }
    int written = 0;
    /* The first pass varies both dimensions, the next prefers a new
       performer, then a new release. Finally fill from the global leaders.
       The three bounded arrays are already sorted, so no extra allocation
       or pass over the whole library is needed. */
    for (int pass = 0; pass < 4 && written < limit; ++pass) {
        const int varyArtist = pass == 0 || pass == 1;
        const int varyAlbum = pass == 0 || pass == 2;
        int a = 0, b = 0, g = 0;
        while ((a < artistCount || b < albumCount || g < globalCount) && written < limit) {
            Hit hit;
            if (a < artistCount && (b == albumCount || !ahead(albums[b], artists[a])) &&
                (g == globalCount || !ahead(global[g], artists[a]))) hit = artists[a++];
            else if (b < albumCount && (g == globalCount || !ahead(global[g], albums[b]))) hit = albums[b++];
            else hit = global[g++];
            const int *track = item(rows, hit.index);
            int skip = 0;
            for (int j = 0; j < written; ++j) {
                const int placed = result[j * PRISM_RESULT_WIDTH];
                const int *prior = item(rows, placed);
                if (placed == hit.index ||
                    (varyArtist && same(track, prior, PRISM_ARTIST)) ||
                    (varyAlbum && same(track, prior, PRISM_ALBUM))) {
                    skip = 1;
                    break;
                }
            }
            if (skip) continue;
            int *tuple = result + written * PRISM_RESULT_WIDTH;
            tuple[0] = hit.index;
            tuple[1] = hit.reason;
            tuple[2] = hit.anchor;
            tuple[3] = hit.score;
            ++written;
        }
    }
    return written;
}
