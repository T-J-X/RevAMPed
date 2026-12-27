// Test-only adapter. The parent supplies bounded, generated decoded PCM on stdin.
// Render through RevAMPed's actual DSP, without a player or an output device.
#include "AudioDSP.h"
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define CHECK(condition) do { if (!(condition)) { fprintf(stderr, "check %d\n", __LINE__); exit(1); } } while (0)
enum { maxFrames = 65536, block = 509, maxChannels = 2 };
static const double pi = 3.14159265358979323846;

static AudioStreamBasicDescription format(unsigned rate, unsigned channels) {
    return (AudioStreamBasicDescription){
        rate, kAudioFormatLinearPCM,
        kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagsNativeEndian,
        channels * 8, 1, channels * 8, channels, 64, 0
    };
}

// Compare the response plotted for each band with the Fourier component of
// the actual impulse response. Wait out the ramp before injecting the impulse.
static void response(unsigned rate) {
    const double frequency[] = {31, 63, 125, 250, 500, 1000, 2000, 4000, 8000, 16000};
    const AudioStreamBasicDescription f = format(rate, 2);
    double worst = 0;
    for (unsigned band = 0; band < REVEQBandCount; ++band) {
        double gains[REVEQBandCount] = {0};
        gains[band] = band % 2 ? -6 : 6;
        const double preamp = -3;
        REVEQConfiguration config;
        REVEQMakeConfiguration(rate, gains, preamp, false, true, &config);
        REVEQState *eq = REVEQCreate();
        CHECK(eq && REVEQPrepare(eq, &f) && REVEQPublish(eq, &config));
        double data[2 * block], real = 0, imag = 0;
        AudioBufferList list = {1, {{2, sizeof data, data}}};
        unsigned settle = rate / 20;
        for (unsigned start = 0; start < rate; start += block) {
            unsigned count = rate - start < block ? rate - start : block;
            memset(data, 0, sizeof data);
            if (start <= settle && settle - start < count) data[(settle - start) * 2] = 0.25;
            CHECK(REVEQProcess(eq, &list, count, false));
            for (unsigned i = 0; i < count; ++i) {
                CHECK(isfinite(data[2*i]) && data[2*i+1] == 0);
                if (start + i < settle) { CHECK(data[2*i] == 0); continue; }
                double phase = 2 * pi * (start + i - settle) * frequency[band] / rate;
                real += data[2*i] * cos(phase);
                imag -= data[2*i] * sin(phase);
            }
        }
        const double measured = 20 * log10(hypot(real, imag) / 0.25);
        const double curve = REVEQResponseDB(&config, frequency[band]);
        CHECK(isfinite(measured) && isfinite(curve) && REVEQOverloadCount(eq) == 0);
        worst = fmax(worst, fmax(fabs(measured - curve), fabs(measured - (gains[band] + preamp))));
        CHECK(worst < 0.001);
        REVEQRelease(eq);
    }
    printf("{\"bands\":%d,\"maxErrorDB\":%.6g}\n", REVEQBandCount, worst);
}

static void render(const AudioStreamBasicDescription f, double *pcm, unsigned a, unsigned b,
                   unsigned overlap) {
    const unsigned channels = f.mChannelsPerFrame;
    const unsigned stride = f.mBytesPerFrame;
    REVEQState *eq = REVEQCreate();
    CHECK(eq && REVEQPrepare(eq, &f));
    REVEQSetVisualizationEnabled(eq, true);
    REVPCMTransitionPlan plan;
    REVPCMTransitionGain *table = overlap ? calloc(overlap, sizeof *table) : NULL;
    CHECK(!overlap || table);
    CHECK(REVPCMPrepareTransition(eq, &f, a, b, overlap, 71, block, REVPCMEqualPower, true,
                                  table, overlap, &plan) == REVPCMOK);
    CHECK(plan.totalFrames == a+b-overlap && plan.incomingStartFrame == a-overlap);
    AudioBufferList first = {1, {{channels, a * stride, pcm}}};
    AudioBufferList next = {1, {{channels, b * stride, pcm + a * channels}}};
    REVPCMSpan outgoing = {f, 71, a, 0, a, sizeof first, &first, true};
    REVPCMSpan incoming = {f, 71, b, 0, b, sizeof next, &next, true};
    double output[block * maxChannels];
    AudioBufferList target = {1, {{channels, block * stride, output}}};
    const unsigned partitions[] = {1, 71, 127, 257, block, 13};
    uint64_t cursor = 0, readA = 0, readB = 0;
    unsigned index = 0;
    bool retried = false;
    while (cursor < plan.totalFrames) {
        unsigned count = partitions[index++ % (sizeof partitions / sizeof *partitions)];
        const unsigned start = (unsigned)cursor;
        for (unsigned i = 0; i < block * channels; ++i) output[i] = 13;
        if (!overlap && !retried && start + count > a) {
            // Stop an incomplete block before committing any output or time.
            // A retry with complete data must still render each sample once.
            const uint64_t sequence = REVEQReadVisualizationLevels(eq).sequence;
            REVPCMSpan otherRate = incoming, untrimmed = incoming, stale = incoming;
            otherRate.format.mSampleRate = f.mSampleRate == 48000 ? 44100 : 48000;
            untrimmed.trimAlreadyApplied = false;
            stale.generation++;
            const REVPCMSpan *alternates[] = {NULL, &otherRate, &untrimmed, &stale};
            const REVPCMTransitionStatus expected[] = {REVPCMNeedInput, REVPCMInvalidFormat,
                                                      REVPCMInvalidBuffer, REVPCMStaleGeneration};
            for (unsigned j = 0; j < 4; ++j) {
                const REVPCMTransitionReceipt rejected = REVPCMRenderTransition(
                    &plan, 71, eq, &cursor, &outgoing, alternates[j], &target, sizeof target, count);
                CHECK(rejected.status == expected[j] && !rejected.renderedFrames &&
                      !rejected.outgoingFramesConsumed && !rejected.incomingFramesConsumed);
                CHECK(cursor == start && REVEQReadVisualizationLevels(eq).sequence == sequence);
                for (unsigned i = 0; i < block * channels; ++i) CHECK(output[i] == 13);
            }
            retried = true;
        }
        const REVPCMTransitionReceipt r = REVPCMRenderTransition(
            &plan, 71, eq, &cursor, &outgoing, &incoming, &target, sizeof target, count);
        CHECK(r.status == REVPCMOK && r.renderedFrames && r.renderedFrames <= count &&
              cursor == start + r.renderedFrames && r.nextOutputFrame == cursor);
        readA += r.outgoingFramesConsumed;
        readB += r.incomingFramesConsumed;
        for (unsigned i = 0; i < r.renderedFrames; ++i) {
            const unsigned t = start + i;
            for (unsigned c = 0; c < channels; ++c) {
                const double actual = output[i * channels + c];
                CHECK(isfinite(actual) && fabs(actual) <= 1);
                if (t < a - overlap) CHECK(actual == pcm[t * channels + c]);
                else if (t >= a) CHECK(actual == pcm[(t + overlap) * channels + c]);
                else {
                    double angle = (t + overlap - a) * pi / (2 * (overlap - 1));
                    const double left = pcm[t * channels + c], right = pcm[(t + overlap) * channels + c];
                    const double expected = (left * cos(angle) + right * sin(angle)) / (cos(angle) + sin(angle));
                    CHECK(fabs(actual - expected) < 1e-12);
                }
            }
        }
        for (unsigned i = r.renderedFrames * channels; i < block * channels; ++i) CHECK(output[i] == 13);
    }
    CHECK(retried || overlap);
    CHECK(readA == a && readB == b && cursor == plan.totalFrames);
    CHECK(REVPCMRenderTransition(&plan, 71, eq, &cursor, &outgoing, &incoming, &target,
                                 sizeof target, 1).status == REVPCMEnd);
    CHECK(!REVEQIsProcessing(eq) && !REVEQOverloadCount(eq));
    REVEQRelease(eq);
    free(table);
}

static unsigned number(const char *value, unsigned minimum, unsigned maximum) {
    char *end = NULL;
    unsigned long n = strtoul(value, &end, 10);
    CHECK(*value && end && !*end && n >= minimum && n <= maximum);
    return (unsigned)n;
}

int main(int argc, char **argv) {
    CHECK(argc == 2 || argc == 5);
    const unsigned rate = number(argv[1], 44100, 192000);
    if (argc == 2) { response(rate); return 0; }
    const unsigned channels = number(argv[2], 1, maxChannels);
    const unsigned a = number(argv[3], 1, maxFrames), b = number(argv[4], 1, maxFrames);
    const unsigned n = (a + b) * channels;
    double *pcm = calloc(n, sizeof *pcm);
    CHECK(pcm && sizeof(double) == 8);
    for (unsigned i = 0; i < n; ++i) {
        unsigned char bytes[4];
        CHECK(fread(bytes, 1, 4, stdin) == 4);
        const int64_t value = bytes[0] + 256LL * bytes[1] + 65536LL * bytes[2] +
                              16777216LL * (bytes[3] < 128 ? bytes[3] : (int)bytes[3] - 256);
        pcm[i] = value / 2147483648.0;
    }
    CHECK(getchar() == EOF && !ferror(stdin));
    const AudioStreamBasicDescription f = format(rate, channels);
    REVPCMOverlapRequest request = {a, b, a, b, 1, REVPCMSmart, REVPCMBalanced, false, true};
    uint64_t overlap = 0;
    CHECK(REVPCMChooseOverlap(&f, &request, &overlap) == REVPCMOK && !overlap);
    request.analysisValid = true;
    request.incomingReady = false;
    CHECK(REVPCMChooseOverlap(&f, &request, &overlap) == REVPCMOK && !overlap);
    render(f, pcm, a, b, 0);
    request.incomingReady = true;
    const unsigned limit = (a < b ? a : b) / 2;
    unsigned smart = limit * 2 / 3;
    if (smart < 2) smart = 0;
    CHECK(REVPCMChooseOverlap(&f, &request, &overlap) == REVPCMOK && overlap == smart);
    if (overlap) render(f, pcm, a, b, smart);
    request.mode = REVPCMManual;
    CHECK(REVPCMChooseOverlap(&f, &request, &overlap) == REVPCMOK && overlap == (limit < 2 ? 0 : limit));
    if (overlap) render(f, pcm, a, b, (unsigned)overlap);
    printf("{\"frames\":%u,\"smartOverlap\":%u,\"manualOverlap\":%u}\n",
           a + b, smart, (unsigned)overlap);
    free(pcm);
    return 0;
}
