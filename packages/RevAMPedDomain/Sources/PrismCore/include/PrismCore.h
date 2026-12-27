#ifndef REVAMPED_PRISM_CORE_H
#define REVAMPED_PRISM_CORE_H

/* Pure, reentrant ranking over one already authorized library snapshot.
   IDs are positive integer codes valid only for this call. No paths, names,
   credentials or playback handles cross this boundary. All integers are int32.
   Rows sorted by unique ascending recording ordinal, zero means unknown for
   artist, album, genre or year. The host deduplicates recordings, never
   queue or playlist occurrences. Select the first known genre for v1. */
enum PrismColumn {
    PRISM_TRACK, PRISM_ARTIST, PRISM_ALBUM, PRISM_GENRE, PRISM_YEAR,
    PRISM_FLAGS, PRISM_PLAYS, PRISM_DAYS_SINCE_PLAY, PRISM_ROW_WIDTH
};
enum PrismFlag {
    PRISM_FAVOURITE = 1, PRISM_SEED = 2, PRISM_EXCLUDE = 4,
    PRISM_LOCAL_READY = 8, PRISM_UNAVAILABLE = 16, PRISM_DISLIKED = 32
};
enum PrismOption {
    PRISM_OFFLINE = 1, PRISM_PLAYLIST = 2, PRISM_DAY_SHIFT = 2
};
enum PrismReason {
    PRISM_SAME_ARTIST = 1, PRISM_SAME_ALBUM, PRISM_SAME_GENRE,
    PRISM_SAVED_FAVOURITE, PRISM_REDISCOVER
};
enum PrismBounds {
    PRISM_RESULT_WIDTH = 4, PRISM_MAX_RESULTS = 50, PRISM_MAX_ROWS = 250000
};

#if defined(_WIN32) && defined(PRISM_BUILD_DLL)
#define PRISM_API __declspec(dllexport)
#elif defined(__GNUC__)
#define PRISM_API __attribute__((visibility("default")))
#else
#define PRISM_API
#endif

#ifdef __cplusplus
extern "C" {
#endif

/* 'rows' has count * 8 elements, 'result' has room for limit * 4
   non-overlapping elements. Validate both lengths at managed-code boundaries.
   Options bits 2..17 optionally carry (UTC days since 1970 modulo 65536).
   Day 0 gives the fixed, unrotated order. Days since play = -1 if unknown.
   Returns -1 for a malformed snapshot or bounds, otherwise the number of
   suggestions. Each tuple is [row index, reason, evidence row index, score].
   Indices are zero-based. Use reasons, never scores, for presentation.
   A result is a suggestion only. Revalidate access before any action. */
PRISM_API int prism_recommend_v1(const int *rows, int count, int options,
                                 int *result, int limit);
#ifdef __cplusplus
}
#endif
#endif
