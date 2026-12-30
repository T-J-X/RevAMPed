/* Independent in-memory render check. No estimator or FFT as the oracle.
 * A single peaking section has the requested gain and zero phase at its center.
 * This is a steady-state sample check, not a true-peak or hardware assertion. */
#include "AudioDSP.h"
#include <inttypes.h>
#include <math.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum { CHUNK = 251, STRIDE = CHUNK + 2, SLOTS = 2 * STRIDE };
typedef union { float f[SLOTS]; double d[SLOTS]; } Block;
typedef struct { unsigned rate, center, band; } Target;
typedef struct {
    const char *name;
    bool automatic, enabled;
    double preamp, attenuation, net;
} Mode;
static const Target targets[] = {
    {8001, 4000, 7}, {16001, 8000, 8}, {32001, 16000, 9},
    {8000, 2000, 6}, {16000, 4000, 7}, {32000, 8000, 8},
    {44100, 16000, 9}, {48000, 16000, 9}, {96000, 16000, 9}, {192000, 16000, 9}
};
static const Mode modes[] = {
    {"auto",   true,  true,   0, -13, -1},
    {"trim",   true,  true,  -6,  -7, -1},
    {"manual", false, true,  -6,   0,  6},
    {"bypass", true,  false, -6,   0,  0}
};

static unsigned slot(bool planar, unsigned frame, unsigned channel) {
    return planar ? channel * STRIDE + frame + 1 : 2 * (frame + 1) + channel;
}

/* Watch one frame on both sides of every slice, including the split inside
 * a block. The ABL allocation has room for two real AudioBuffer entries. */
static bool process(REVEQState *eq, AudioBufferList *list, Block *b,
                    bool planar, unsigned bits, unsigned first, unsigned count, bool start) {
    const unsigned channels = planar ? 1 : 2, width = channels * (bits / 8);
    const unsigned planes = planar ? 2 : 1;
    unsigned char before[2][16], after[2][16];
    unsigned char *data[2];
    if (!count || first + count > CHUNK) return false;
    list->mNumberBuffers = planes;
    for (unsigned p = 0; p < planes; ++p) {
        const unsigned index = slot(planar, first, p);
        data[p] = (unsigned char *)b + index * (bits / 8);
        list->mBuffers[p] = (AudioBuffer){channels, count * width, data[p]};
        memcpy(before[p], data[p] - width, width);
        memcpy(after[p], data[p] + count * width, width);
    }
    if (!REVEQProcess(eq, list, count, start)) return false;
    for (unsigned p = 0; p < planes; ++p)
        if (memcmp(before[p], data[p] - width, width) ||
            memcmp(after[p], data[p] + count * width, width)) return false;
    return true;
}

typedef struct {
    uint64_t covered, measured, blocks, splits;
    double worstAuto, largestGainError, largestResidual;
} Totals;

static bool exercise(Target t, Mode m, unsigned bits, bool planar, Totals *totals) {
    const unsigned width = (bits / 8) * (planar ? 1 : 2);
    const AudioStreamBasicDescription format = {
        .mSampleRate = t.rate, .mFormatID = kAudioFormatLinearPCM,
        .mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked |
                        kAudioFormatFlagsNativeEndian | (planar ? kAudioFormatFlagIsNonInterleaved : 0),
        .mBytesPerPacket = width, .mFramesPerPacket = 1, .mBytesPerFrame = width,
        .mChannelsPerFrame = 2, .mBitsPerChannel = bits
    };
    double gains[REVEQBandCount] = {0};
    gains[t.band] = 12;
    REVEQConfiguration cfg;
    REVEQMakeConfiguration(t.rate, gains, m.preamp, m.automatic, m.enabled, &cfg);
    REVEQState *a = REVEQCreate(), *b = REVEQCreate();
    AudioBufferList *list = calloc(1, offsetof(AudioBufferList, mBuffers) + 2 * sizeof(AudioBuffer));
    bool clean = list && a && b && REVEQPrepare(a, &format) && REVEQPrepare(b, &format) &&
                 REVEQPublish(a, &cfg) && REVEQPublish(b, &cfg);
    /* Half a hertz from Nyquist, decay is about 0.557/s. Discard over
     * 13 time constants as well as the 20 ms ramp. All windows use an
     * integer cycle count. Each channel has its own amplitude and phase. */
    const bool edge = 2 * t.center + 1 == t.rate;
    const unsigned warm = edge ? 24 * t.rate : t.rate / 10;
    const unsigned measure = edge ? t.rate : t.rate / 10;
    const unsigned end = warm + measure;
    const double gain = pow(10.0, m.net / 20.0);
    double in[2] = {0}, out[2] = {0}, residual = 0;
    unsigned cursor = 0, measured = 0, splits = 0, blocks = 0;
    while (clean && cursor < end) {
        const unsigned n = end - cursor < CHUNK ? end - cursor : CHUNK;
        const unsigned cut = n > 1 ? 1 + (47 * blocks) % (n - 1) : n;
        Block src, full, split;
        memset(&src, 0xa5, sizeof src);
        for (unsigned i = 0; i < n; ++i) {
            const uint64_t phase = (uint64_t)(cursor + i) * t.center % t.rate;
            const double angle = 0.31 + 6.28318530717958647693 * (double)phase / t.rate;
            const double x[2] = {0.75 * sin(angle), 0.375 * cos(angle)};
            for (unsigned c = 0; c < 2; ++c) {
                const unsigned k = slot(planar, i, c);
                if (bits == 32) src.f[k] = (float)x[c]; else src.d[k] = x[c];
            }
        }
        memcpy(&full, &src, sizeof full);
        memcpy(&split, &src, sizeof split);
        clean = process(a, list, &full, planar, bits, 0, n, cursor == 0) &&
                process(b, list, &split, planar, bits, 0, cut, cursor == 0);
        if (clean && cut < n) {
            clean = process(b, list, &split, planar, bits, cut, n - cut, false);
            ++splits;
        }
        if (!clean || memcmp(&full, &split, sizeof full) ||
            (!m.enabled && memcmp(&full, &src, sizeof full))) {
            clean = false;
            break;
        }
        for (unsigned i = 0; i < n; ++i) {
            for (unsigned c = 0; c < 2; ++c) {
                const unsigned k = slot(planar, i, c);
                const double x = bits == 32 ? src.f[k] : src.d[k];
                const double y = bits == 32 ? full.f[k] : full.d[k];
                if (!isfinite(y)) clean = false;
                if (cursor + i < warm) continue;
                in[c] += x * x;
                out[c] += y * y;
                residual = fmax(residual, fabs(y - gain * x));
                ++measured;
            }
        }
        cursor += n;
        ++blocks;
    }
    const uint64_t overloads = a ? REVEQOverloadCount(a) : 0;
    bool pass = clean && cursor == end && measured == 2 * measure && splits > 0 &&
                REVEQIsProcessing(a) == m.enabled && REVEQIsProcessing(b) == m.enabled &&
                REVEQOverloadCount(b) == overloads && ((overloads > 0) == (m.net > 0)) &&
                (!m.enabled || (isfinite(cfg.headroomDB) && fabs(cfg.headroomDB - m.attenuation) <= 0.0005)) &&
                residual <= 0.00008;
    double db[2];
    for (unsigned c = 0; c < 2; ++c) {
        db[c] = in[c] > 0 && out[c] > 0 ? 10 * log10(out[c] / in[c]) : NAN;
        if (!isfinite(db[c]) || fabs(db[c] - m.net) > 0.0005) pass = false;
        if (m.enabled && m.automatic) totals->worstAuto = fmax(totals->worstAuto, db[c]);
        totals->largestGainError = fmax(totals->largestGainError, fabs(db[c] - m.net));
    }
    totals->largestResidual = fmax(totals->largestResidual, residual);
    totals->covered += 2 * cursor;
    totals->measured += measured;
    totals->blocks += blocks;
    totals->splits += splits;
    if (!pass)
        printf("FAIL %u/%u F%u %s %s frames=%u/%u steady=%u/%u headroom=%.8f dB "
               "L=%.8f R=%.8f target=%+.1f residual=%.8g overloads=%" PRIu64 " clean=%d\n",
               t.rate, t.center, bits, planar ? "planar" : "interleaved", m.name, cursor, end,
               measured, 2 * measure, cfg.headroomDB, db[0], db[1], m.net, residual, overloads, clean);
    free(list);
    REVEQRelease(a);
    REVEQRelease(b);
    return pass;
}

int main(void) {
    Totals totals = {.worstAuto = -INFINITY};
    unsigned cases = 0, failures = 0;
    for (size_t i = 0; i < sizeof targets / sizeof targets[0]; ++i)
        for (size_t j = 0; j < sizeof modes / sizeof modes[0]; ++j)
            for (unsigned bits = 32; bits <= 64; bits += 32)
                for (unsigned planar = 0; planar <= 1; ++planar) {
                    ++cases;
                    failures += !exercise(targets[i], modes[j], bits, planar != 0, &totals);
                }
    if (cases != 160 || totals.covered != 47593440 || totals.measured != 3187616 ||
        totals.blocks != 94880 || totals.splits != 94880) {
        fputs("Incomplete EQ render coverage\n", stderr);
        return 1;
    }
    printf("%s EQ cases=%u failed=%u channel_samples_per_pass=%" PRIu64 " steady_samples_per_pass=%" PRIu64
           " blocks=%" PRIu64 " subdivided=%" PRIu64 " max_auto_dB=%.9f max_gain_error_dB=%.9g"
           " max_sample_error=%.9g\n", failures ? "FAIL" : "PASS", cases, failures, totals.covered,
           totals.measured, totals.blocks, totals.splits, totals.worstAuto, totals.largestGainError,
           totals.largestResidual);
    return failures != 0;
}
