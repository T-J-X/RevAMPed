// Synthetic diagnostics for the real PCM renderer and recommendation library.
#include "AudioDSP.h"
#include "PrismCore.h"
#include <assert.h>
#include <math.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>

enum { aFrames = 4093, bFrames = 4109, overlap = 997, block = 257 };

#ifdef REV_CHECK_ALLOCATION
static _Thread_local volatile int armed;
static _Thread_local volatile unsigned calls;
void *__real_malloc(size_t);
void *__real_calloc(size_t, size_t);
void *__real_realloc(void *, size_t);
void __real_free(void *);
void *__wrap_malloc(size_t n) {
    if (armed) ++calls;
    return __real_malloc(n);
}
void *__wrap_calloc(size_t n, size_t size) {
    if (armed) ++calls;
    return __real_calloc(n, size);
}
void *__wrap_realloc(void *p, size_t n) {
    if (armed) ++calls;
    return __real_realloc(p, n);
}
void __wrap_free(void *p) {
    if (armed) ++calls;
    __real_free(p);
}
static void arm(void) { calls = 0; armed = 1; }
static unsigned disarm(void) { armed = 0; return calls; }
static void calibration(void) {
    arm();
    void *p = malloc(24);
    p = realloc(p, 48);
    assert(p);
    free(p);
    p = calloc(8, 4);
    assert(p);
    free(p);
    assert(disarm() == 5);
}
#else
static void arm(void) {}
static unsigned disarm(void) { return 0; }
static void calibration(void) {}
#endif

// Independent division of both normalized equal-power gains used to
// overshoot by one double-precision unit for these exact durations.
static void protectedGainSums(void) {
    const AudioStreamBasicDescription format = {
        192000, kAudioFormatLinearPCM, kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
        16, 1, 16, 2, 64, 0
    };
    REVEQState *state = REVEQCreate();
    assert(state && REVEQPrepare(state, &format));
    REVPCMTransitionGain table[4095];
    const REVPCMTransitionCurve curves[] = {REVPCMLinear, REVPCMEqualPower, REVPCMSmoothEqualGain};
    const unsigned lengths[] = {2730, 4095};
    for (unsigned c = 0; c < 3; ++c) {
        for (unsigned k = 0; k < 2; ++k) {
            const unsigned n = lengths[k];
            REVPCMTransitionPlan plan = {0};
            assert(REVPCMPrepareTransition(state, &format, 8191, 11027, n, 71, block, curves[c],
                                           true, table, 4095, &plan) == REVPCMOK);
            assert(plan.overlapFrames == n);
            assert(table[0].outgoing == 1 && table[n - 1].incoming == 1);
            for (unsigned j = 0; j < n; ++j) {
                assert(table[j].incoming >= 0 && table[j].outgoing >= 0);
                assert(table[j].incoming + table[j].outgoing == 1.0);
                if (j) assert(table[j].incoming >= table[j - 1].incoming);
            }
        }
    }
    REVEQRelease(state);
    puts("PASS 20,475 exact protected stereo gain sums at 192 kHz");
}

static void render(int n, REVPCMTransitionCurve curve) {
    const AudioStreamBasicDescription format = {
        48000, kAudioFormatLinearPCM, kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
        4, 1, 4, 1, 32, 0
    };
    REVEQState *state = REVEQCreate();
    assert(state && REVEQPrepare(state, &format));
    REVEQSetVisualizationEnabled(state, true);
    REVPCMTransitionGain table[overlap] = {{0}};
    REVPCMTransitionPlan plan = {0};
    assert(REVPCMPrepareTransition(state, &format, aFrames, bFrames, n, 71, block, curve,
                                   true, table, overlap, &plan) == REVPCMOK);
    assert(plan.totalFrames == (uint64_t)(aFrames + bFrames - n));
    float a[aFrames], b[bFrames], out[block];
    for (int i = 0; i < aFrames; ++i) a[i] = (float)((i % 19) + 1) / 32;
    for (int i = 0; i < bFrames; ++i) b[i] = -(float)((i % 23) + 1) / 32;
    AudioBufferList aList = {1, {{1, sizeof a, a}}};
    AudioBufferList bList = {1, {{1, sizeof b, b}}};
    AudioBufferList dest = {1, {{1, sizeof out, out}}};
    REVPCMSpan outgoing = {format, 71, aFrames, 0, aFrames, sizeof aList, &aList, true};
    REVPCMSpan incoming = {format, 71, bFrames, 0, bFrames, sizeof bList, &bList, true};
    const uint32_t partitions[] = {1, 7, 113, 256, 257, 33};
    uint64_t cursor = 0, readA = 0, readB = 0;
    int step = 0;
    while (cursor < plan.totalFrames) {
        uint64_t start = cursor;
        uint32_t frames = partitions[(step++) % 6];
        for (unsigned i = 0; i < block; ++i) out[i] = 123;
        arm();
        REVPCMTransitionReceipt receipt = REVPCMRenderTransition(&plan, 71, state,
            &cursor, &outgoing, &incoming, &dest, sizeof dest, frames);
        assert(disarm() == 0);
        assert(receipt.status == REVPCMOK && receipt.renderedFrames > 0 &&
               receipt.renderedFrames <= frames && cursor == start + receipt.renderedFrames);
        readA += receipt.outgoingFramesConsumed;
        readB += receipt.incomingFramesConsumed;
        double peak = 0, energy = 0;
        for (unsigned f = 0; f < receipt.renderedFrames; ++f) {
            const int index = (int)start + (int)f;
            const int bi = index - aFrames + n;
            if (bi < 0) assert(out[f] == a[index]);
            else if (index >= aFrames) assert(out[f] == b[bi]);
            else {
                double t = (double)bi / (n - 1);
                double gain = t;
                if (curve == REVPCMEqualPower) {
                    double w = t * acos(-1.0) / 2;
                    gain = sin(w) / (sin(w) + cos(w));
                } else if (curve == REVPCMSmoothEqualGain) {
                    gain = t * t * (3 - 2 * t);
                }
                double expected = a[index] * (1 - gain) + b[bi] * gain;
                assert(fabs(expected - out[f]) <= 1e-6);
            }
            if (fabs(out[f]) > peak) peak = fabs(out[f]);
            energy += (double)out[f] * out[f];
        }
        for (unsigned f = receipt.renderedFrames; f < block; ++f) assert(out[f] == 123);
        const REVEQVisualizationLevels meter = REVEQReadVisualizationLevels(state);
        assert(meter.isAvailable && fabs(meter.peak - peak) < 1e-6);
        assert(fabs(meter.rms - sqrt(energy / receipt.renderedFrames)) < 1e-6);
    }
    assert(readA == aFrames && readB == bFrames && cursor == plan.totalFrames);
    const uint64_t before = cursor;
    const uint64_t sequence = REVEQReadVisualizationLevels(state).sequence;
    const REVPCMTransitionReceipt stale = REVPCMRenderTransition(&plan, 72, state, &cursor,
        &outgoing, &incoming, &dest, sizeof dest, block);
    assert(stale.status == REVPCMStaleGeneration && before == cursor &&
           REVEQReadVisualizationLevels(state).sequence == sequence);
    REVEQRelease(state);
}

static void catalogueBound(void) {
    const int count = PRISM_MAX_ROWS;
    int *rows = calloc(count * PRISM_ROW_WIDTH, sizeof(*rows));
    assert(rows);
    for (int i = 0; i < count; ++i) {
        int *row = rows + i * PRISM_ROW_WIDTH;
        row[PRISM_TRACK] = i + 1;
        row[PRISM_ARTIST] = i % 439 + 1;
        row[PRISM_ALBUM] = i / 12 + 1;
        row[PRISM_GENRE] = i % 61 + 1;
        row[PRISM_FLAGS] = i % 2048 == 0 ? PRISM_FAVOURITE | PRISM_EXCLUDE : 0;
        row[PRISM_DAYS_SINCE_PLAY] = -1;
    }
    int result[PRISM_MAX_RESULTS * PRISM_RESULT_WIDTH + 1];
    result[PRISM_MAX_RESULTS * PRISM_RESULT_WIDTH] = 31337;
    arm();
    int hits = prism_recommend_v1(rows, count, 0, result, PRISM_MAX_RESULTS);
    assert(disarm() == 0);
    assert(hits == PRISM_MAX_RESULTS && result[hits * PRISM_RESULT_WIDTH] == 31337);
    for (int i = 0; i < hits; ++i) {
        int index = result[4*i], why = result[4*i+1], anchor = result[4*i+2];
        assert(index >= 0 && index < count && index % 2048 != 0);
        assert(anchor >= 0 && anchor < count && anchor % 2048 == 0);
        assert(why >= PRISM_SAME_ARTIST && why <= PRISM_SAME_GENRE);
        for (int k = 0; k < i; ++k) assert(result[4*k] != index);
    }
    assert(prism_recommend_v1(rows, count + 1, 0, result, PRISM_MAX_RESULTS) == -1);
    assert(prism_recommend_v1(rows, count, PRISM_OFFLINE, result, PRISM_MAX_RESULTS) == 0);
    free(rows);
}

// Equal relevance must rotate past the early catalogue and avoid
// presenting the same album twelve times when alternatives are available.
static void catalogueDiversity(void) {
    enum { tracks = 5000, width = PRISM_ROW_WIDTH, limit = 12 };
    int *rows = calloc((tracks + 1) * width, sizeof(int));
    assert(rows);
    for (int i = 0; i <= tracks; ++i) {
        int *r = rows + i * width;
        r[PRISM_TRACK] = i + 1;
        r[PRISM_GENRE] = 1;
        r[PRISM_FLAGS] = i ? 0 : PRISM_SEED | PRISM_EXCLUDE;
        r[PRISM_DAYS_SINCE_PLAY] = -1;
    }
    int output[limit * PRISM_RESULT_WIDTH];
    bool heard[tracks + 1] = {false};
    int count = 0, late = 0;
    for (int day = 1; day <= 365; ++day) {
        const int options = (day << PRISM_DAY_SHIFT) | PRISM_PLAYLIST;
        assert(prism_recommend_v1(rows, tracks + 1, options, output, limit) == limit);
        for (int i = 0; i < limit; ++i) {
            int offset = i * PRISM_RESULT_WIDTH;
            int index = output[offset];
            assert(index > 0 && index <= tracks && output[offset + 1] == PRISM_SAME_GENRE &&
                   output[offset + 2] == 0);
            if (!heard[index]) { ++count; heard[index] = true; }
            if (index > tracks / 2) ++late;
        }
    }
    assert(count > 2500 && late > 1800 && late < 2600);
    for (int i = 0; i <= tracks; ++i) {
        rows[i * width + PRISM_ARTIST] = 1;
        rows[i * width + PRISM_ALBUM] = i == 0 ? 100 : (i < 4000 ? 1 : 2 + i % 11);
    }
    assert(prism_recommend_v1(rows, tracks + 1, PRISM_PLAYLIST, output, limit) == limit);
    bool albums[13] = {false};
    for (int i = 0; i < limit; ++i) {
        int album = rows[output[i * PRISM_RESULT_WIDTH] * width + PRISM_ALBUM];
        assert(album >= 1 && album <= 12 && !albums[album]);
        albums[album] = true;
    }
    printf("PASS 365-day rotation, %d distinct songs, %d late-catalogue positions and 12 albums\n", count, late);
    free(rows);
}

static void finitePair(void) {
    const AudioStreamBasicDescription format = {
        48000, kAudioFormatLinearPCM, kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked |
        kAudioFormatFlagsNativeEndian, 8, 1, 8, 2, 32, 0
    };
    double gains[REVEQBandCount] = {0};
    REVEQConfiguration configuration = {0};
    REVEQMakeConfiguration(48000, gains, 0, false, false, &configuration);
    assert(!REVPCMFiniteCreate(&format, 0, 3, 70, &configuration));
    assert(!REVPCMFiniteCreate(&format, 5, 3, 0, &configuration));
    assert(!REVPCMFiniteCreate(&format, UINT32_MAX, 3, 70, &configuration));
    REVPCMFinitePair *pair = REVPCMFiniteCreate(&format, 5, 3, 70, &configuration);
    assert(pair);
    const float samples[16] = {0, 0, 0.25f, -0.25f, 0, 0, 0.5f, -0.5f, 0, 0,
                               0, 0, -0.75f, 0.75f, 0, 0};
    float out[18] = {7};
    float invalid[2] = {NAN, 0};
    assert(!REVPCMFiniteAppend(pair, false, 0, invalid, 8));
    assert(!REVPCMFiniteAppend(pair, false, 0, samples, 7));
    assert(!REVPCMFiniteAppend(pair, false, 1, samples, 8));
    assert(REVPCMFiniteAppend(pair, false, 0, samples, 16));
    assert(!REVPCMFiniteAppend(pair, false, 0, samples, 16));
    assert(REVPCMFiniteAppend(pair, false, 2, samples + 4, 24));
    assert(!REVPCMFiniteSeal(pair));
    assert(REVPCMFiniteAppend(pair, true, 0, samples + 10, 24));
    assert(REVPCMFiniteSeal(pair));
    assert(!REVPCMFiniteSeal(pair) && !REVPCMFiniteAppend(pair, true, 0, samples, 8));
    assert(!REVPCMFiniteReleaseOutgoing(pair, 70));
    arm();
    assert(REVPCMFiniteRender(pair, 69, out, 18, 1).status == REVPCMStaleGeneration && out[0] == 7);
    assert(REVPCMFiniteRender(pair, 70, out, 1, 1).status == REVPCMInvalidBuffer && out[0] == 7);
    assert(REVPCMFiniteRender(pair, 70, out, 18, UINT32_MAX).status == REVPCMInvalidArgument);
    assert(REVPCMFiniteRender(pair, 70, out, 18, 1).status == REVPCMNoFrames && out[0] == 0);
    assert(!REVPCMFiniteSetPaused(pair, 71, false));
    assert(REVPCMFiniteSetPaused(pair, 70, false));
    REVPCMTransitionReceipt receipt = REVPCMFiniteRender(pair, 70, out, 18, 4);
    assert(receipt.status == REVPCMOK && receipt.nextOutputFrame == 4 && receipt.incomingNextFrame == 0);
    for (int i = 0; i < 8; ++i) assert(out[i] == samples[i]);
    assert(REVPCMFiniteSetPaused(pair, 70, true));
    receipt = REVPCMFiniteRender(pair, 70, out, 18, 4);
    assert(receipt.status == REVPCMNoFrames && receipt.nextOutputFrame == 4);
    for (int i = 0; i < 8; ++i) assert(out[i] == 0);
    assert(REVPCMFiniteSetPaused(pair, 70, false));
    receipt = REVPCMFiniteRender(pair, 70, out, 18, 3);
    assert(receipt.status == REVPCMOK && receipt.outgoingFramesConsumed == 1 &&
           receipt.incomingFramesConsumed == 2 && receipt.nextOutputFrame == 7);
    for (int i = 0; i < 6; ++i) assert(out[i] == samples[i + 8]);
    assert(disarm() == 0);
    assert(!REVPCMFiniteReleaseOutgoing(pair, 71) && REVPCMFiniteReleaseOutgoing(pair, 70));
    assert(!REVPCMFiniteReleaseOutgoing(pair, 70));
    arm();
    receipt = REVPCMFiniteRender(pair, 70, out, 18, 9);
    assert(receipt.status == REVPCMOK && receipt.renderedFrames == 1 &&
           receipt.incomingNextFrame == 3 && receipt.nextOutputFrame == 8);
    for (int i = 0; i < 18; ++i) assert(out[i] == 0);
    assert(REVPCMFiniteRender(pair, 70, out, 18, 2).status == REVPCMEnd);
    assert(disarm() == 0);
    REVPCMFiniteDispose(pair);
    puts("PASS finite PCM clock, exact split, preserved silence, pause, independent A release and EOF");
}

void checkMeasuredBoundaries(REVEQState *eq);

int main(void) {
    calibration();
    REVEQState *state = REVEQCreate();
    assert(state);
    arm();
    checkMeasuredBoundaries(state);
    assert(disarm() == 0);
    REVEQRelease(state);
    puts("PASS measured boundary, 28,800 stereo frames and conservative fallback decisions");
    protectedGainSums();
    render(0, REVPCMLinear);
    render(overlap, REVPCMLinear);
    render(overlap, REVPCMEqualPower);
    render(overlap, REVPCMSmoothEqualGain);
    finitePair();
    catalogueDiversity();
    catalogueBound();
    puts("PASS 29,817 generated PCM frames, exact boundaries, three curves, measured levels and 250,000-row recommendations");
#ifdef REV_CHECK_ALLOCATION
    puts("PASS five calibration events, zero wrapped allocator calls inside render or ranking");
#endif
    return 0;
}
