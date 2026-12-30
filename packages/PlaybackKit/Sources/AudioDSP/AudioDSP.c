#include "AudioDSP.h"
#include <float.h>
#include <math.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

// ISO C11 does not require the POSIX math constants.
#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif
#ifndef M_PI_2
#define M_PI_2 1.57079632679489661923
#endif
#ifndef M_SQRT2
#define M_SQRT2 1.41421356237309504880
#endif

_Static_assert(ATOMIC_LLONG_LOCK_FREE == 2, "Render atomics must be lock-free");
_Static_assert(ATOMIC_INT_LOCK_FREE == 2, "Render atomics must be lock-free");

static const double centers[REVEQBandCount] = {31, 63, 125, 250, 500, 1000, 2000, 4000, 8000, 16000};
enum { SlotFree, SlotWriting, SlotReady, SlotReading, SlotCount = 3 };

typedef struct {
    _Atomic unsigned int ownership;
    _Atomic unsigned long long sequence;
    REVEQConfiguration configuration;
} ConfigurationSlot;

typedef struct {
    REVEQConfiguration configuration;
    double z1[REVEQMaximumChannels][REVEQBandCount];
    double z2[REVEQMaximumChannels][REVEQBandCount];
} FilterBank;

struct REVEQState {
    _Atomic unsigned int references;
    _Atomic unsigned long long sampleRateBits;
    _Atomic unsigned long long formatGeneration;
    _Atomic unsigned int channelCount;
    _Atomic unsigned int supported;
    _Atomic unsigned int processing;
    _Atomic unsigned long long overloads;
    _Atomic int sourceError;
    _Atomic unsigned int visualizationEnabled;
    _Atomic unsigned long long visualizationEpoch;
    // One prepare/render writer. Atomic payload makes retries valid under the C memory model.
    _Atomic unsigned long long meterSequence;
    _Atomic unsigned long long meterEpoch;
    _Atomic unsigned long long meterRMSBits;
    _Atomic unsigned long long meterPeakBits;
    _Atomic unsigned long long meterSampleRateBits;
    _Atomic unsigned int meterChannels;
    _Atomic unsigned int meterAvailable;
    ConfigurationSlot slots[SlotCount];
    unsigned long long publishSequence; // Control thread only.
    unsigned long long consumedSequence; // Render thread only.
    AudioStreamBasicDescription format; // Prepare/render thread only below.
    FilterBank banks[2];
    REVEQConfiguration pending;
    bool hasPending;
    unsigned active;
    uint32_t rampFrame;
    uint32_t rampLength;
    bool ramping;
};

static unsigned long long doubleBits(double value) {
    unsigned long long bits;
    memcpy(&bits, &value, sizeof bits);
    return bits;
}

static double bitsDouble(unsigned long long bits) {
    double value;
    memcpy(&value, &bits, sizeof value);
    return value;
}

static void publishVisualization(REVEQState *state, unsigned long long epoch,
                                  double rms, double peakValue, bool available) {
    atomic_fetch_add_explicit(&state->meterSequence, 1, memory_order_acq_rel);
    // Pair through any observed payload store with the reader's acquire fence:
    // a reader seeing new payload must also observe the preceding odd sequence.
    atomic_thread_fence(memory_order_release);
    atomic_store_explicit(&state->meterEpoch, epoch, memory_order_relaxed);
    atomic_store_explicit(&state->meterRMSBits, doubleBits(rms), memory_order_relaxed);
    atomic_store_explicit(&state->meterPeakBits, doubleBits(peakValue), memory_order_relaxed);
    atomic_store_explicit(&state->meterSampleRateBits,
                          doubleBits(available ? state->format.mSampleRate : 0), memory_order_relaxed);
    atomic_store_explicit(&state->meterChannels, available ? state->format.mChannelsPerFrame : 0, memory_order_relaxed);
    atomic_store_explicit(&state->meterAvailable, available, memory_order_relaxed);
    atomic_fetch_add_explicit(&state->meterSequence, 1, memory_order_release);
}

static void clearVisualization(REVEQState *state) {
    publishVisualization(state, atomic_load_explicit(&state->visualizationEpoch, memory_order_acquire), 0, 0, false);
}

typedef struct {
    double peak;
    double scaledSquares;
    bool valid;
} BlockEnergy;

static void measureSample(BlockEnergy *energy, double sample) {
    if (!isfinite(sample)) { energy->valid = false; return; }
    const double magnitude = fabs(sample);
    // Scaled sum-of-squares remains finite even for finite Float64 amplitudes near DBL_MAX.
    if (magnitude > energy->peak) {
        const double ratio = energy->peak / magnitude;
        energy->scaledSquares = energy->scaledSquares * ratio * ratio + 1;
        energy->peak = magnitude;
    } else if (magnitude > 0) {
        const double ratio = magnitude / energy->peak;
        energy->scaledSquares += ratio * ratio;
    }
}

bool REVEQBandIsActive(double sampleRate, uint32_t band) {
    if (band >= REVEQBandCount || !isfinite(sampleRate) || sampleRate < 8000 || sampleRate > 768000)
        return false;
    // The pole distance test at Nyquist contains a squared angular gap.
    // Keep 64 * sqrt(DBL_EPSILON) of relative separation so even the
    // rounded coefficients have a resolvable gap. Stored gains are unchanged.
    return sampleRate - 2 * centers[band] > sampleRate * 0x1p-20;
}

static REVEQBiquad peak(double sampleRate, unsigned band, double gain) {
    const REVEQBiquad identity = {1, 0, 0, 0, 0};
    if (gain == 0 || !REVEQBandIsActive(sampleRate, band)) return identity;

    const double frequency = centers[band];
    const bool upper = frequency > sampleRate * 0.25;
    const double angle = 2 * M_PI * (upper ? sampleRate * 0.5 - frequency : frequency) / sampleRate;
    const double amplitude = pow(10, gain / 40);
    const double alpha = sin(angle) / (2 * M_SQRT2);
    const double a0 = 1 + alpha / amplitude;
    REVEQBiquad result;
    result.b0 = (1 + alpha * amplitude) / a0;
    result.b1 = (upper ? 2 : -2) * cos(angle) / a0;
    result.a1 = result.b1;
    result.a2 = (1 - alpha / amplitude) / a0;
    result.b2 = result.a2 - (result.b0 - 1);
    // Check the rounded real quadratic, not just the ideal poles.
    if (!(fabs(result.a2) < 1 && (1 - fabs(result.a1)) + result.a2 > 0))
        return identity;
    return result;
}

static double filterResponseDB(const REVEQConfiguration *configuration, double frequency) {
    const double rate = configuration->sampleRate;
    const bool upper = frequency > rate * 0.25;
    const double angle = 2 * M_PI * (upper ? rate * 0.5 - frequency : frequency) / rate;
    const double half = sin(angle * 0.5);
    const double delta = -2 * half * half;
    const double sine = sin(angle);
    double response = 0;
    for (unsigned band = 0; band < REVEQBandCount; ++band) {
        const REVEQBiquad c = configuration->bands[band];
        if (c.b0 == 1 && c.b1 == c.a1 && c.b2 == c.a2) continue;
        // Rotate numerator and denominator by one sample. Evaluate their
        // real parts from the nearer endpoint using cos(x) - 1 directly.
        const double nr = fma(delta, c.b0 + c.b2, (c.b0 + (upper ? -c.b1 : c.b1)) + c.b2);
        const double dr = fma(delta, 1 + c.a2, (1 + (upper ? -c.a1 : c.a1)) + c.a2);
        const double ni = (c.b0 - c.b2) * sine;
        const double di = (1 - c.a2) * sine;
        response += 10 * log10((nr * nr + ni * ni) / (dr * dr + di * di));
    }
    return response;
}

// A narrow high band can fall between every point of a logarithmic scan.
// Measure the complete cascade at its centers and refine the strongest
// sampled peak. All of this runs during configuration, never per audio frame.
static double estimatedPeakDB(const REVEQConfiguration *configuration) {
    const double nyquist = configuration->sampleRate * 0.5;
    const double factor = nyquist / 10;
    const double step = pow(factor, 1.0 / 2048);
    double peakDB = 0, best = 0;
    for (unsigned point = 0; point <= 2048; ++point) {
        const double frequency = point == 2048 ? nyquist : 10 * pow(factor, point / 2048.0);
        const double db = filterResponseDB(configuration, frequency);
        if (db > peakDB) { peakDB = db; best = frequency; }
    }
    for (unsigned i = 0; i < REVEQBandCount; ++i) {
        if (!REVEQBandIsActive(configuration->sampleRate, i)) continue;
        const double db = filterResponseDB(configuration, centers[i]);
        if (db > peakDB) { peakDB = db; best = centers[i]; }
    }
    if (best == 0) return 0;
    double low = best / step, high = fmin(nyquist, best * step);
    for (unsigned i = 0; i < 16; ++i) {
        const double third = (high - low) / 3;
        const double left = filterResponseDB(configuration, low + third);
        const double right = filterResponseDB(configuration, high - third);
        peakDB = fmax(peakDB, fmax(left, right));
        if (left < right) low += third;
        else high -= third;
    }
    return peakDB;
}

void REVEQMakeConfiguration(double sampleRate, const double gains[REVEQBandCount],
                            double preampDB, bool autoHeadroom, bool enabled,
                            REVEQConfiguration *configuration) {
    if (!configuration) return;
    memset(configuration, 0, sizeof *configuration);
    configuration->sampleRate = isfinite(sampleRate) && sampleRate >= 8000 && sampleRate <= 768000
        ? sampleRate : 48000;
    configuration->enabled = enabled;
    preampDB = isfinite(preampDB) ? fmax(-24, fmin(0, preampDB)) : 0;
    bool hasBoost = false;
    for (unsigned band = 0; band < REVEQBandCount; ++band) {
        const double gain = gains && isfinite(gains[band]) ? fmax(-12, fmin(12, gains[band])) : 0;
        configuration->bands[band] = peak(configuration->sampleRate, band, gain);
        if (configuration->bands[band].b0 > 1) hasBoost = true;
    }
    // A response-derived estimate plus 1 dB margin; this is not a true-peak limiter.
    const double needed = enabled && autoHeadroom && hasBoost ? estimatedPeakDB(configuration) + preampDB : 0;
    configuration->headroomDB = needed > 0.000001 ? -(needed + 1) : 0;
    configuration->linearGain = pow(10, (preampDB + configuration->headroomDB) / 20);
}

double REVEQResponseDB(const REVEQConfiguration *configuration, double frequency) {
    if (!configuration) return NAN;
    if (!configuration->enabled) return 0;
    if (!isfinite(frequency) || frequency <= 0 || frequency >= configuration->sampleRate / 2) return NAN;
    return filterResponseDB(configuration, frequency) + 20 * log10(configuration->linearGain);
}

REVEQState *REVEQCreate(void) {
    REVEQState *state = calloc(1, sizeof *state);
    if (!state) return NULL;
    atomic_init(&state->references, 1);
    atomic_init(&state->sampleRateBits, 0);
    atomic_init(&state->formatGeneration, 0);
    atomic_init(&state->channelCount, 0);
    atomic_init(&state->supported, 0);
    atomic_init(&state->processing, 0);
    atomic_init(&state->overloads, 0);
    atomic_init(&state->sourceError, 0);
    atomic_init(&state->visualizationEnabled, 0);
    atomic_init(&state->visualizationEpoch, 0);
    atomic_init(&state->meterSequence, 0);
    atomic_init(&state->meterEpoch, 0);
    atomic_init(&state->meterRMSBits, 0);
    atomic_init(&state->meterPeakBits, 0);
    atomic_init(&state->meterSampleRateBits, 0);
    atomic_init(&state->meterChannels, 0);
    atomic_init(&state->meterAvailable, 0);
    for (unsigned i = 0; i < SlotCount; ++i) {
        atomic_init(&state->slots[i].ownership, SlotFree);
        atomic_init(&state->slots[i].sequence, 0);
    }
    return state;
}

void REVEQRelease(REVEQState *state) {
    if (state && atomic_fetch_sub_explicit(&state->references, 1, memory_order_acq_rel) == 1) free(state);
}

bool REVEQPublish(REVEQState *state, const REVEQConfiguration *configuration) {
    if (!state || !configuration) return false;
    // A publisher may replace an unconsumed ready slot, but never a reading slot.
    for (unsigned i = 0; i < SlotCount; ++i) {
        ConfigurationSlot *slot = &state->slots[i];
        unsigned expected = atomic_load_explicit(&slot->ownership, memory_order_acquire);
        if (expected != SlotFree && expected != SlotReady) continue;
        if (!atomic_compare_exchange_strong_explicit(&slot->ownership, &expected, SlotWriting,
                memory_order_acquire, memory_order_relaxed)) continue;
        slot->configuration = *configuration;
        atomic_store_explicit(&slot->sequence, ++state->publishSequence, memory_order_relaxed);
        atomic_store_explicit(&slot->ownership, SlotReady, memory_order_release);
        return true;
    }
    return false;
}

static void receiveConfiguration(REVEQState *state) {
    // Bounded work; no spin or wait if the control thread is publishing.
    for (unsigned i = 0; i < SlotCount; ++i) {
        ConfigurationSlot *slot = &state->slots[i];
        unsigned expected = SlotReady;
        if (!atomic_compare_exchange_strong_explicit(&slot->ownership, &expected, SlotReading,
                memory_order_acquire, memory_order_relaxed)) continue;
        const unsigned long long sequence = atomic_load_explicit(&slot->sequence, memory_order_relaxed);
        if (sequence > state->consumedSequence) {
            state->consumedSequence = sequence;
            if (slot->configuration.sampleRate == state->format.mSampleRate) {
                state->pending = slot->configuration;
                state->hasPending = true;
            }
        }
        atomic_store_explicit(&slot->ownership, SlotFree, memory_order_release);
    }
}

double REVEQSampleRate(const REVEQState *state) {
    return bitsDouble(atomic_load_explicit(&state->sampleRateBits, memory_order_acquire));
}
uint64_t REVEQFormatGeneration(const REVEQState *state) { return atomic_load_explicit(&state->formatGeneration, memory_order_acquire); }
uint32_t REVEQChannelCount(const REVEQState *state) { return atomic_load_explicit(&state->channelCount, memory_order_relaxed); }
bool REVEQFormatSupported(const REVEQState *state) { return atomic_load_explicit(&state->supported, memory_order_relaxed); }
bool REVEQIsProcessing(const REVEQState *state) { return atomic_load_explicit(&state->processing, memory_order_relaxed); }
uint64_t REVEQOverloadCount(const REVEQState *state) { return atomic_load_explicit(&state->overloads, memory_order_relaxed); }
OSStatus REVEQLastSourceError(const REVEQState *state) { return atomic_load_explicit(&state->sourceError, memory_order_relaxed); }

void REVEQSetVisualizationEnabled(REVEQState *state, bool enabled) {
    const unsigned int previous = atomic_exchange_explicit(&state->visualizationEnabled, enabled, memory_order_acq_rel);
    if (previous != enabled) atomic_fetch_add_explicit(&state->visualizationEpoch, 1, memory_order_acq_rel);
}

REVEQVisualizationLevels REVEQReadVisualizationLevels(const REVEQState *state) {
    const REVEQVisualizationLevels unavailable = {0};
    if (!atomic_load_explicit(&state->visualizationEnabled, memory_order_acquire)) return unavailable;
    const unsigned long long wantedEpoch = atomic_load_explicit(&state->visualizationEpoch, memory_order_acquire);
    for (unsigned attempt = 0; attempt < 3; ++attempt) {
        const unsigned long long before = atomic_load_explicit(&state->meterSequence, memory_order_acquire);
        if (before & 1) continue;
        const unsigned long long epoch = atomic_load_explicit(&state->meterEpoch, memory_order_relaxed);
        REVEQVisualizationLevels levels = {
            .rms = bitsDouble(atomic_load_explicit(&state->meterRMSBits, memory_order_relaxed)),
            .peak = bitsDouble(atomic_load_explicit(&state->meterPeakBits, memory_order_relaxed)),
            .sampleRate = bitsDouble(atomic_load_explicit(&state->meterSampleRateBits, memory_order_relaxed)),
            .channelCount = atomic_load_explicit(&state->meterChannels, memory_order_relaxed),
            .isAvailable = atomic_load_explicit(&state->meterAvailable, memory_order_relaxed),
            .sequence = before,
            .epoch = epoch
        };
        atomic_thread_fence(memory_order_acquire);
        if (before == atomic_load_explicit(&state->meterSequence, memory_order_relaxed)
            && epoch == wantedEpoch
            && wantedEpoch == atomic_load_explicit(&state->visualizationEpoch, memory_order_acquire)
            && atomic_load_explicit(&state->visualizationEnabled, memory_order_acquire)) {
            return levels.isAvailable ? levels : unavailable;
        }
    }
    return unavailable;
}

bool REVEQPrepare(REVEQState *state, const AudioStreamBasicDescription *format) {
    if (!state || !format) return false;
    clearVisualization(state);
    state->format = *format;
    state->active = 0;
    state->ramping = false;
    state->hasPending = false;
    memset(state->banks, 0, sizeof state->banks);
    const bool isFloat = (format->mFormatFlags & kAudioFormatFlagIsFloat) != 0;
    const bool nativeEndian = (format->mFormatFlags & kAudioFormatFlagIsBigEndian) == kAudioFormatFlagsNativeEndian;
    const bool packed = (format->mFormatFlags & kAudioFormatFlagIsPacked) != 0;
    const bool planar = (format->mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0;
    const uint32_t channelsInBuffer = planar ? 1 : format->mChannelsPerFrame;
    const bool supported = format->mFormatID == kAudioFormatLinearPCM && isFloat && nativeEndian && packed
        && (format->mBitsPerChannel == 32 || format->mBitsPerChannel == 64)
        && format->mChannelsPerFrame > 0 && format->mChannelsPerFrame <= REVEQMaximumChannels
        && format->mFramesPerPacket == 1
        && format->mBytesPerFrame == channelsInBuffer * (format->mBitsPerChannel / 8)
        && format->mBytesPerPacket == format->mBytesPerFrame
        && isfinite(format->mSampleRate) && format->mSampleRate >= 8000 && format->mSampleRate <= 768000;
    state->rampLength = supported ? (uint32_t)fmax(1, format->mSampleRate * 0.020) : 1;
    atomic_store_explicit(&state->supported, supported, memory_order_relaxed);
    atomic_store_explicit(&state->processing, 0, memory_order_relaxed);
    atomic_store_explicit(&state->channelCount, format->mChannelsPerFrame, memory_order_relaxed);
    atomic_store_explicit(&state->sampleRateBits, doubleBits(format->mSampleRate), memory_order_release);
    atomic_fetch_add_explicit(&state->formatGeneration, 1, memory_order_release);
    receiveConfiguration(state);
    return supported;
}

static double runBank(FilterBank *bank, unsigned channel, double input) {
    if (!bank->configuration.enabled) return input;
    double value = input * bank->configuration.linearGain;
    for (unsigned band = 0; band < REVEQBandCount; ++band) {
        const REVEQBiquad c = bank->configuration.bands[band];
        const double output = c.b0 * value + bank->z1[channel][band];
        bank->z1[channel][band] = c.b1 * value - c.a1 * output + bank->z2[channel][band];
        bank->z2[channel][band] = c.b2 * value - c.a2 * output;
        if (fabs(bank->z1[channel][band]) < 1e-30) bank->z1[channel][band] = 0;
        if (fabs(bank->z2[channel][band]) < 1e-30) bank->z2[channel][band] = 0;
        value = output;
    }
    return value;
}

// Compare only the DSP response. Padding and reported headroom can differ
// without changing the signal, and saved controls do not affect dry bypass.
static bool sameEQResponse(const REVEQConfiguration *a, const REVEQConfiguration *b) {
    if (a->enabled != b->enabled) return false;
    if (!a->enabled) return true;
    if (a->linearGain != b->linearGain) return false;
    for (unsigned i = 0; i < REVEQBandCount; ++i) {
        const REVEQBiquad x = a->bands[i], y = b->bands[i];
        if (x.b0 != y.b0 || x.b1 != y.b1 || x.b2 != y.b2 || x.a1 != y.a1 || x.a2 != y.a2)
            return false;
    }
    return true;
}

static void beginPendingRamp(REVEQState *state) {
    if (!state->hasPending || state->ramping) return;
    state->hasPending = false;
    if (sameEQResponse(&state->banks[state->active].configuration, &state->pending)) return;
    FilterBank *incoming = &state->banks[1 - state->active];
    memset(incoming, 0, sizeof *incoming);
    incoming->configuration = state->pending;
    state->ramping = true;
    state->rampFrame = 0;
}

bool REVEQProcess(REVEQState *state, AudioBufferList *buffers, uint32_t frames, bool discontinuity) {
    if (!state) return false;
    if (!REVEQFormatSupported(state)) { clearVisualization(state); return false; }
    if (frames == 0) { clearVisualization(state); return true; }
    const bool planar = (state->format.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0;
    const uint32_t channels = state->format.mChannelsPerFrame;
    if (!buffers || (uintptr_t)buffers % _Alignof(AudioBufferList) || buffers->mNumberBuffers != (planar ? channels : 1)) { clearVisualization(state); return false; }
    for (unsigned buffer = 0; buffer < buffers->mNumberBuffers; ++buffer) {
        const AudioBuffer *b = &buffers->mBuffers[buffer];
        if (!b->mData || (uintptr_t)b->mData % (state->format.mBitsPerChannel / 8u) || b->mNumberChannels != (planar ? 1 : channels)
            || (uint64_t)b->mDataByteSize < (uint64_t)frames * state->format.mBytesPerFrame) {
            clearVisualization(state); return false;
        }
    }
    receiveConfiguration(state);
    if (discontinuity) {
        for (unsigned bank = 0; bank < 2; ++bank) {
            memset(state->banks[bank].z1, 0, sizeof state->banks[bank].z1);
            memset(state->banks[bank].z2, 0, sizeof state->banks[bank].z2);
        }
    }
    beginPendingRamp(state);
    unsigned long long overloads = 0;
    const bool meterEnabled = atomic_load_explicit(&state->visualizationEnabled, memory_order_acquire);
    const unsigned long long meterEpoch = atomic_load_explicit(&state->visualizationEpoch, memory_order_acquire);
    BlockEnergy energy = {.peak = 0, .scaledSquares = 0, .valid = true};
    for (uint32_t frame = 0; frame < frames; ++frame) {
        const double blend = state->ramping ? (double)(state->rampFrame + 1) / state->rampLength : 0;
        for (unsigned channel = 0; channel < channels; ++channel) {
            const unsigned buffer = planar ? channel : 0;
            const uint32_t index = planar ? frame : frame * channels + channel;
            void *data = buffers->mBuffers[buffer].mData;
            const double input = state->format.mBitsPerChannel == 32 ? ((float *)data)[index] : ((double *)data)[index];
            // Do not sanitize or alter samples at all when fully bypassed.
            if (!state->ramping && !state->banks[state->active].configuration.enabled) {
                if (meterEnabled) measureSample(&energy, input);
                continue;
            }
            double output = runBank(&state->banks[state->active], channel, input);
            if (state->ramping) output += blend * (runBank(&state->banks[1 - state->active], channel, input) - output);
            if (!isfinite(output) || (state->format.mBitsPerChannel == 32 && fabs(output) > FLT_MAX)) {
                output = 0;
                for (unsigned bank = 0; bank < 2; ++bank) {
                    memset(state->banks[bank].z1[channel], 0, sizeof state->banks[bank].z1[channel]);
                    memset(state->banks[bank].z2[channel], 0, sizeof state->banks[bank].z2[channel]);
                }
                ++overloads;
            } else if (fabs(output) > 1) {
                ++overloads; // Disclose overload; do not hide an undocumented limiter.
            }
            if (state->format.mBitsPerChannel == 32) ((float *)data)[index] = (float)output;
            else ((double *)data)[index] = output;
            if (meterEnabled) measureSample(&energy, state->format.mBitsPerChannel == 32 ? (double)(float)output : output);
        }
        if (state->ramping && ++state->rampFrame >= state->rampLength) {
            state->active = 1 - state->active;
            state->ramping = false;
            // Begin on the next frame when it is in this buffer. At the
            // boundary, a newer command can still supersede the pending one.
            if (frame + 1 < frames) beginPendingRamp(state);
        }
    }
    atomic_fetch_add_explicit(&state->overloads, overloads, memory_order_relaxed);
    atomic_store_explicit(&state->processing, state->banks[state->active].configuration.enabled || state->ramping,
                          memory_order_relaxed);
    if (meterEnabled) {
        const double rms = energy.peak * sqrt(energy.scaledSquares / ((double)frames * channels));
        publishVisualization(state, meterEpoch, energy.valid ? rms : 0, energy.valid ? energy.peak : 0, energy.valid);
    }
    return true;
}

#if defined(__APPLE__)
static void tapInit(MTAudioProcessingTapRef tap, void *clientInfo, void **storage) {
    (void)tap;
    REVEQState *state = clientInfo;
    atomic_fetch_add_explicit(&state->references, 1, memory_order_relaxed);
    *storage = state;
}
static void tapFinalize(MTAudioProcessingTapRef tap) { REVEQRelease(MTAudioProcessingTapGetStorage(tap)); }
static void tapPrepare(MTAudioProcessingTapRef tap, CMItemCount maxFrames, const AudioStreamBasicDescription *format) {
    (void)maxFrames;
    REVEQPrepare(MTAudioProcessingTapGetStorage(tap), format);
}
static void tapUnprepare(MTAudioProcessingTapRef tap) {
    REVEQState *state = MTAudioProcessingTapGetStorage(tap);
    clearVisualization(state);
    atomic_store_explicit(&state->supported, 0, memory_order_relaxed);
    atomic_store_explicit(&state->processing, 0, memory_order_relaxed);
    atomic_store_explicit(&state->sampleRateBits, 0, memory_order_release);
}
static void tapProcess(MTAudioProcessingTapRef tap, CMItemCount requested, MTAudioProcessingTapFlags flags,
                       AudioBufferList *buffers, CMItemCount *framesOut, MTAudioProcessingTapFlags *flagsOut) {
    (void)flags;
    REVEQState *state = MTAudioProcessingTapGetStorage(tap);
    *framesOut = 0;
    *flagsOut = 0;
    const OSStatus result = MTAudioProcessingTapGetSourceAudio(tap, requested, buffers, flagsOut, NULL, framesOut);
    atomic_store_explicit(&state->sourceError, result, memory_order_relaxed);
    if (result != noErr) { *framesOut = 0; clearVisualization(state); return; }
    if (*framesOut > 0 && *framesOut <= UINT32_MAX) {
        if (!REVEQProcess(state, buffers, (uint32_t)*framesOut, (*flagsOut & kMTAudioProcessingTapFlag_StartOfStream) != 0)) {
            atomic_store_explicit(&state->processing, 0, memory_order_relaxed);
        }
    } else {
        clearVisualization(state);
    }
}

OSStatus REVEQCreateTap(REVEQState *state, MTAudioProcessingTapRef *tapOut) {
    MTAudioProcessingTapCallbacks callbacks = {0};
    callbacks.version = kMTAudioProcessingTapCallbacksVersion_0;
    callbacks.clientInfo = state;
    callbacks.init = tapInit;
    callbacks.finalize = tapFinalize;
    callbacks.prepare = tapPrepare;
    callbacks.unprepare = tapUnprepare;
    callbacks.process = tapProcess;
    // The SDK explicitly accepts a nullable preferred format. Do not force a
    // sample-rate conversion or channel downmix just to attach a bypassed EQ.
    // Prepare validates the actual representation before any sample access.
    return MTAudioProcessingTapCreateWithPreferredFormat(kCFAllocatorDefault, &callbacks,
        kMTAudioProcessingTapCreationFlag_PostEffects, NULL, tapOut);
}

#endif

// Pure transition preparation/rendering. Original EQ/tap definitions above are unchanged.
#include <stddef.h>

typedef struct { uintptr_t start, end; } REVPCMMemoryRange;
typedef struct {
    const AudioBufferList *list;
    uint32_t count;
    REVPCMMemoryRange data[REVEQMaximumChannels];
} REVPCMBufferView;
typedef struct { bool active; uint64_t first, last; } REVPCMActiveRange;
typedef struct { uint64_t a, b; double ga, gb; } REVPCMFrameWeights;

static bool revpcmAdd(uint64_t a, uint64_t b, uint64_t *result) {
    if (b > UINT64_MAX - a) return false;
    *result = a + b;
    return true;
}
static bool revpcmMultiply(uint64_t a, uint64_t b, uint64_t *result) {
    if (a && b > UINT64_MAX / a) return false;
    *result = a * b;
    return true;
}
static bool revpcmRange(const void *pointer, uint64_t bytes, REVPCMMemoryRange *range) {
    if (!pointer || bytes == 0 || bytes > UINTPTR_MAX) return false;
    const uintptr_t start = (uintptr_t)pointer;
    if (bytes > UINTPTR_MAX - start) return false;
    *range = (REVPCMMemoryRange){start, start + (uintptr_t)bytes};
    return true;
}
static bool revpcmOverlaps(REVPCMMemoryRange a, REVPCMMemoryRange b) {
    return a.start < b.end && b.start < a.end;
}
static uint64_t revpcmMin(uint64_t a, uint64_t b) { return a < b ? a : b; }

static bool revpcmFormatSupported(const AudioStreamBasicDescription *f) {
    if (!f) return false;
    const bool planar = (f->mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0;
    const uint32_t channels = planar ? 1 : f->mChannelsPerFrame;
    return f->mFormatID == kAudioFormatLinearPCM
        && (f->mFormatFlags & kAudioFormatFlagIsFloat) != 0
        && (f->mFormatFlags & kAudioFormatFlagIsBigEndian) == kAudioFormatFlagsNativeEndian
        && (f->mFormatFlags & kAudioFormatFlagIsPacked) != 0
        && (f->mBitsPerChannel == 32 || f->mBitsPerChannel == 64)
        && f->mChannelsPerFrame > 0 && f->mChannelsPerFrame <= REVEQMaximumChannels
        && f->mFramesPerPacket == 1
        && f->mBytesPerFrame == channels * (f->mBitsPerChannel / 8)
        && f->mBytesPerPacket == f->mBytesPerFrame
        && isfinite(f->mSampleRate) && f->mSampleRate >= 8000 && f->mSampleRate <= 768000;
}
static bool revpcmSameFormat(const AudioStreamBasicDescription *a, const AudioStreamBasicDescription *b) {
    return a->mSampleRate == b->mSampleRate && a->mFormatID == b->mFormatID
        && a->mFormatFlags == b->mFormatFlags && a->mBytesPerPacket == b->mBytesPerPacket
        && a->mFramesPerPacket == b->mFramesPerPacket && a->mBytesPerFrame == b->mBytesPerFrame
        && a->mChannelsPerFrame == b->mChannelsPerFrame && a->mBitsPerChannel == b->mBitsPerChannel
        && a->mReserved == b->mReserved;
}
static bool revpcmCurveSupported(REVPCMTransitionCurve curve) {
    return curve == REVPCMLinear || curve == REVPCMEqualPower || curve == REVPCMSmoothEqualGain;
}

REVPCMTransitionStatus REVPCMChooseOverlap(const AudioStreamBasicDescription *format,
    const REVPCMOverlapRequest *request, uint64_t *overlapFrames) {
    if (!request || !overlapFrames) return REVPCMInvalidArgument;
    if (!revpcmFormatSupported(format)) return REVPCMInvalidFormat;
    if (!request->outgoingFrames || !request->incomingFrames
        || request->preparedOutgoingFrames > request->outgoingFrames
        || request->preparedIncomingFrames > request->incomingFrames
        || request->mode < REVPCMGapless || request->mode > REVPCMSmart
        || request->intensity < REVPCMGentle || request->intensity > REVPCMPronounced) {
        return REVPCMInvalidArgument;
    }
    uint64_t overlap = 0;
    if (request->mode != REVPCMGapless) {
        const bool durationValid = isfinite(request->seconds) && request->seconds >= 1 && request->seconds <= 12;
        if (!durationValid && request->mode == REVPCMManual) return REVPCMInvalidArgument;
        if (durationValid && request->incomingReady
            && (request->mode == REVPCMManual || request->analysisValid)) {
            overlap = (uint64_t)floor(format->mSampleRate * request->seconds);
            overlap = revpcmMin(overlap, request->outgoingFrames / 2);
            overlap = revpcmMin(overlap, request->incomingFrames / 2);
            overlap = revpcmMin(overlap, request->preparedOutgoingFrames);
            overlap = revpcmMin(overlap, request->preparedIncomingFrames);
            if (request->mode == REVPCMSmart) {
                if (request->intensity == REVPCMGentle) overlap /= 3;
                else if (request->intensity == REVPCMBalanced) overlap = (overlap * 2) / 3;
            }
        }
    }
    if (overlap < 2) overlap = 0;
    // The output cannot overwrite control inputs, even when preparation succeeds.
    REVPCMMemoryRange destination, source;
    if (!revpcmRange(overlapFrames, sizeof *overlapFrames, &destination)
        || !revpcmRange(request, sizeof *request, &source)
        || revpcmOverlaps(destination, source)
        || !revpcmRange(format, sizeof *format, &source)
        || revpcmOverlaps(destination, source)) return REVPCMUnsupportedAlias;
    *overlapFrames = overlap;
    return REVPCMOK;
}

// Window analysis is deliberately separate from the real-time mix. Buckets
// are 100 ms from the boundary, including the short distal bucket exactly.
static bool revpcmEdgeShape(uint32_t rate, uint32_t channels, uint32_t frames, REVPCMEdge edge) {
    return rate >= 8000 && rate <= 768000 && channels > 0 && channels <= REVEQMaximumChannels
        && frames > 0 && frames <= 12u * rate && (uint64_t)frames * channels * sizeof(float) <= 32u*1024u*1024u
        && (edge == REVPCMOutgoingTail || edge == REVPCMIncomingHead);
}
static bool revpcmEdgeFormat(const AudioStreamBasicDescription *format) {
    return revpcmFormatSupported(format) && format->mBitsPerChannel == 32
        && !(format->mFormatFlags & (kAudioFormatFlagIsNonInterleaved | kAudioFormatFlagIsSignedInteger))
        && format->mSampleRate == floor(format->mSampleRate);
}
static bool revpcmValidMeter(const REVPCMEdgeMeter *meter) {
    return meter && meter->version == REVPCMAnalysisVersion
        && revpcmEdgeShape(meter->sampleRate, meter->channels, meter->frames, meter->edge)
        && meter->binFrames == (meter->sampleRate + 9) / 10 && meter->consumed <= meter->frames;
}

REVPCMTransitionStatus REVPCMStartEdge(REVPCMEdgeMeter *meter,
    const AudioStreamBasicDescription *format, uint32_t frames, REVPCMEdge edge) {
    if (!meter || !format) return REVPCMInvalidArgument;
    if (!revpcmEdgeFormat(format)) return REVPCMInvalidFormat;
    const uint32_t rate = (uint32_t)format->mSampleRate;
    if (!revpcmEdgeShape(rate, format->mChannelsPerFrame, frames, edge)) return REVPCMInvalidArgument;
    REVPCMMemoryRange a, b;
    if (!revpcmRange(format, sizeof *format, &a) || !revpcmRange(meter, sizeof *meter, &b)
        || revpcmOverlaps(a,b)) return REVPCMUnsupportedAlias;
    *meter = (REVPCMEdgeMeter){.version=REVPCMAnalysisVersion, .sampleRate=rate,
        .channels=format->mChannelsPerFrame, .frames=frames, .binFrames=(rate + 9) / 10, .edge=edge};
    return REVPCMOK;
}

REVPCMTransitionStatus REVPCMAppendEdge(REVPCMEdgeMeter *meter, uint32_t startFrame,
    const void *interleaved, uint32_t byteCount) {
    if (!revpcmValidMeter(meter) || startFrame != meter->consumed) return REVPCMInvalidArgument;
    const uint32_t stride = meter->channels * (uint32_t)sizeof(float);
    if (!interleaved || !byteCount || byteCount % stride || byteCount / stride > meter->frames - startFrame)
        return REVPCMInvalidBuffer;
    REVPCMMemoryRange a, b;
    if (!revpcmRange(interleaved, byteCount, &a) || !revpcmRange(meter, sizeof *meter, &b)
        || revpcmOverlaps(a,b)) return REVPCMUnsupportedAlias;
    // A failed chunk cannot partially advance a future measurement.
    REVPCMEdgeMeter next = *meter;
    const uint8_t *source = interleaved;
    const uint32_t count = byteCount / stride;
    const uint32_t immediateFrames = (next.sampleRate + 39) / 40;
    for (uint32_t frame = 0; frame < count; ++frame) {
        const uint32_t position = startFrame + frame;
        const uint32_t fromEdge = next.edge == REVPCMIncomingHead ? position : next.frames - position - 1;
        const uint32_t bin = fromEdge / next.binFrames;
        for (uint32_t channel = 0; channel < next.channels; ++channel) {
            float sample;
            memcpy(&sample, source, sizeof sample);
            source += sizeof sample;
            if (!isfinite(sample)) return REVPCMInvalidSamples;
            const double magnitude = fabs((double)sample);
            next.energy[bin] += magnitude * magnitude;
            if (magnitude > next.peaks[bin]) next.peaks[bin] = magnitude;
            if (fromEdge < immediateFrames && magnitude > next.immediatePeak) next.immediatePeak = magnitude;
        }
    }
    next.consumed += count;
    *meter = next;
    return REVPCMOK;
}

REVPCMEdgeSummary REVPCMFinishEdge(const REVPCMEdgeMeter *meter) {
    REVPCMEdgeSummary result = {0};
    if (!revpcmValidMeter(meter) || meter->consumed != meter->frames) return result;
    const uint32_t count = (meter->frames + meter->binFrames - 1) / meter->binFrames;
    double total = 0, peak = 0;
    for (uint32_t i = 0; i < count; ++i) {
        if (!(isfinite(meter->energy[i]) && meter->energy[i] >= 0
            && isfinite(meter->peaks[i]) && meter->peaks[i] >= 0)) return result;
        total += meter->energy[i];
        if (meter->peaks[i] > peak) peak = meter->peaks[i];
    }
    if (!isfinite(total) || !isfinite(meter->immediatePeak)
        || meter->immediatePeak < 0 || meter->immediatePeak > peak) return result;
    result = (REVPCMEdgeSummary){.version=REVPCMAnalysisVersion, .sampleRate=meter->sampleRate,
        .channels=meter->channels, .frames=meter->frames, .edge=meter->edge,
        .rms=sqrt(total / ((double)meter->frames * meter->channels)), .peak=peak,
        .immediatePeak=meter->immediatePeak};
    for (uint32_t i = 0; i < count; ++i) {
        const uint32_t start = i * meter->binFrames;
        const uint32_t length = (uint32_t)revpcmMin(meter->frames - start, meter->binFrames);
        const double rms = sqrt(meter->energy[i] / ((double)length * meter->channels));
        if (!i) result.edgeRMS = rms;
        if (start == result.quietFrames && rms <= result.rms * 0.65 && meter->peaks[i] <= peak * 0.85)
            result.quietFrames += length;
        if (start == result.silentFrames && meter->peaks[i] <= 0.00001)
            result.silentFrames += length;
    }
    return result;
}

static bool revpcmValidSummary(const REVPCMEdgeSummary *summary, REVPCMEdge edge) {
    return summary && summary->version == REVPCMAnalysisVersion && summary->edge == edge
        && revpcmEdgeShape(summary->sampleRate, summary->channels, summary->frames, summary->edge)
        && summary->quietFrames <= summary->frames && summary->silentFrames <= summary->frames
        && isfinite(summary->peak) && summary->peak >= 0 && isfinite(summary->rms)
        && summary->rms >= 0 && summary->rms <= summary->peak * (1.0 + 1e-9)
        && isfinite(summary->edgeRMS) && summary->edgeRMS >= 0 && summary->edgeRMS <= summary->peak * (1.0 + 1e-9)
        && isfinite(summary->immediatePeak) && summary->immediatePeak >= 0 && summary->immediatePeak <= summary->peak;
}

REVPCMSmartChoice REVPCMChooseMeasuredOverlap(const AudioStreamBasicDescription *format,
    const REVPCMOverlapRequest *request, const REVPCMEdgeSummary *outgoing,
    const REVPCMEdgeSummary *incoming, bool verifiedPostTrim, bool knownSpoken) {
    if (!request || request->mode != REVPCMSmart || !isfinite(request->seconds)
        || request->seconds < 1 || request->seconds > 12) return (REVPCMSmartChoice){0, REVPCMSmartUnavailable};
    if (knownSpoken) return (REVPCMSmartChoice){0, REVPCMSmartProtectedSpeech};
    if (!verifiedPostTrim) return (REVPCMSmartChoice){0, REVPCMSmartUnverifiedTrim};
    if (!request->incomingReady) return (REVPCMSmartChoice){0, REVPCMSmartWaiting};
    if (!revpcmValidSummary(outgoing, REVPCMOutgoingTail) || !revpcmValidSummary(incoming, REVPCMIncomingHead))
        return (REVPCMSmartChoice){0, REVPCMSmartUnavailable};
    if (!revpcmEdgeFormat(format) || format->mSampleRate != outgoing->sampleRate
        || format->mSampleRate != incoming->sampleRate || format->mChannelsPerFrame != outgoing->channels
        || format->mChannelsPerFrame != incoming->channels)
        return (REVPCMSmartChoice){0, REVPCMSmartMismatchedFormat};
    if (outgoing->frames > request->outgoingFrames || incoming->frames > request->incomingFrames)
        return (REVPCMSmartChoice){0, REVPCMSmartUnavailable};

    REVPCMOverlapRequest measured = *request;
    measured.analysisValid = true;
    uint64_t limit = 0;
    if (REVPCMChooseOverlap(format, &measured, &limit) != REVPCMOK)
        return (REVPCMSmartChoice){0, REVPCMSmartUnavailable};
    const uint32_t rate = incoming->sampleRate;
    if (incoming->frames < rate / 2 || outgoing->frames < rate / 2 || limit < rate / 4)
        return (REVPCMSmartChoice){0, REVPCMSmartShortWindow};
    if (outgoing->peak > 1 || incoming->peak > 1)
        return (REVPCMSmartChoice){0, REVPCMSmartOverload};
    if (outgoing->rms < 0.0001 || incoming->rms < 0.0001
        || outgoing->silentFrames >= rate / 5 || incoming->silentFrames >= rate / 5)
        return (REVPCMSmartChoice){0, REVPCMSmartPreserveSilence};
    if (outgoing->rms > 8 * incoming->rms || incoming->rms > 8 * outgoing->rms)
        return (REVPCMSmartChoice){0, REVPCMSmartLevelDifference};
    // Even a very short attack can disappear under a long transition.
    if (incoming->immediatePeak >= 0.50 * incoming->peak || incoming->edgeRMS >= 0.85 * incoming->rms)
        return (REVPCMSmartChoice){0, REVPCMSmartImmediateAttack};
    const uint64_t frames = revpcmMin(limit, revpcmMin(outgoing->quietFrames, incoming->quietFrames));
    if (frames < rate / 4) return (REVPCMSmartChoice){0, REVPCMSmartActiveBoundary};
    return (REVPCMSmartChoice){frames, REVPCMSmartMeasured};
}

REVPCMTransitionStatus REVPCMPrepareTransition(REVEQState *eqState,
    const AudioStreamBasicDescription *format, uint64_t outgoingFrames,
    uint64_t incomingFrames, uint64_t overlapFrames, uint64_t generation,
    uint32_t maximumRenderFrames, REVPCMTransitionCurve curve, bool protectUnityHeadroom,
    REVPCMTransitionGain *gainStorage, uint64_t gainCapacity, REVPCMTransitionPlan *plan) {
    if (!eqState || !plan || !generation || !outgoingFrames || !incomingFrames
        || !maximumRenderFrames || maximumRenderFrames > REVPCMMaximumRenderFrames
        || !revpcmCurveSupported(curve)) return REVPCMInvalidArgument;
    if (!revpcmFormatSupported(format) || !REVEQFormatSupported(eqState)
        || !revpcmSameFormat(format, &eqState->format)) return REVPCMInvalidFormat;
    const uint64_t formatGeneration = REVEQFormatGeneration(eqState);
    if (!formatGeneration) return REVPCMStaleGeneration;
    const uint64_t effective = overlapFrames < 2 ? 0 : overlapFrames;
    if (overlapFrames > (uint64_t)floor(format->mSampleRate * 12)
        || effective > outgoingFrames / 2 || effective > incomingFrames / 2) return REVPCMInvalidArgument;
    const uint64_t start = outgoingFrames - effective;
    uint64_t total, tableBytes;
    if (!revpcmAdd(start, incomingFrames, &total)
        || !revpcmMultiply(effective, sizeof *gainStorage, &tableBytes)
        || (effective && (!gainStorage || gainCapacity < effective
            || (uintptr_t)gainStorage % _Alignof(REVPCMTransitionGain)))) return REVPCMInvalidArgument;
    REVPCMMemoryRange destination, stateRange, formatRange, tableRange = {0};
    if (!revpcmRange(plan, sizeof *plan, &destination)
        || !revpcmRange(eqState, sizeof *eqState, &stateRange)
        || !revpcmRange(format, sizeof *format, &formatRange)) return REVPCMInvalidArgument;
    if (revpcmOverlaps(destination, stateRange) || revpcmOverlaps(destination, formatRange)) return REVPCMUnsupportedAlias;
    if (effective) {
        if (!revpcmRange(gainStorage, tableBytes, &tableRange)) return REVPCMInvalidArgument;
        if (revpcmOverlaps(tableRange, destination) || revpcmOverlaps(tableRange, stateRange)
            || revpcmOverlaps(tableRange, formatRange)) return REVPCMUnsupportedAlias;
    }
    const REVPCMTransitionPlan prepared = {
        .format = *format, .eqState = eqState, .generation = generation,
        .eqFormatGeneration = formatGeneration, .outgoingFrames = outgoingFrames,
        .incomingFrames = incomingFrames, .requestedOverlapFrames = overlapFrames,
        .overlapFrames = effective, .incomingStartFrame = start, .totalFrames = total,
        .gains = effective ? gainStorage : NULL, .gainCount = effective,
        .maximumRenderFrames = maximumRenderFrames, .curve = curve,
        .protectsUnityHeadroom = protectUnityHeadroom
    };
    // Control-side work only. Render uses these stable caller-owned tables.
    for (uint64_t j = 0; j < effective; ++j) {
        double a, b;
        if (j == 0) { a = 1; b = 0; }
        else if (j + 1 == effective) { a = 0; b = 1; }
        else {
            const double x = (double)j / (double)(effective - 1);
            if (curve == REVPCMEqualPower) { a = cos(M_PI_2 * x); b = sin(M_PI_2 * x); }
            else {
                const double incoming = curve == REVPCMSmoothEqualGain ? x * x * (3 - 2 * x) : x;
                a = 1 - incoming; b = incoming;
            }
            if (protectUnityHeadroom) {
                // Independent divisions can round upwards together. Preserve
                // the quieter side near a boundary, then form its complement
                // so coherent full-scale signals stay within the unity sum.
                const double sum = a + b;
                if (a < b) { a /= sum; b = 1.0 - a; }
                else { b /= sum; a = 1.0 - b; }
            }
        }
        gainStorage[j] = (REVPCMTransitionGain){a, b};
    }
    *plan = prepared;
    return REVPCMOK;
}

static REVPCMTransitionStatus revpcmValidatePlan(const REVPCMTransitionPlan *p, REVEQState *eq,
    uint64_t expectedGeneration) {
    if (!p || !eq) return REVPCMInvalidArgument;
    if (!expectedGeneration || p->generation != expectedGeneration || p->eqState != eq
        || !p->eqFormatGeneration || p->eqFormatGeneration != REVEQFormatGeneration(eq)) return REVPCMStaleGeneration;
    if (!revpcmFormatSupported(&p->format) || !REVEQFormatSupported(eq)
        || !revpcmSameFormat(&p->format, &eq->format)) return REVPCMInvalidFormat;
    uint64_t total, tableBytes;
    if (!p->outgoingFrames || !p->incomingFrames || !p->maximumRenderFrames
        || p->maximumRenderFrames > REVPCMMaximumRenderFrames || !revpcmCurveSupported(p->curve)
        || p->requestedOverlapFrames > (uint64_t)floor(p->format.mSampleRate * 12)
        || p->overlapFrames != (p->requestedOverlapFrames < 2 ? 0 : p->requestedOverlapFrames)
        || p->overlapFrames > p->outgoingFrames / 2 || p->overlapFrames > p->incomingFrames / 2
        || p->incomingStartFrame != p->outgoingFrames - p->overlapFrames
        || !revpcmAdd(p->incomingStartFrame, p->incomingFrames, &total) || p->totalFrames != total
        || p->gainCount != p->overlapFrames
        || !revpcmMultiply(p->gainCount, sizeof *p->gains, &tableBytes)) return REVPCMInvalidPlan;
    if (p->overlapFrames) {
        REVPCMMemoryRange table;
        if ((uintptr_t)p->gains % _Alignof(REVPCMTransitionGain)
            || !revpcmRange(p->gains, tableBytes, &table)) return REVPCMInvalidPlan;
    } else if (p->gains != NULL) return REVPCMInvalidPlan;
    return REVPCMOK;
}

static REVPCMTransitionStatus revpcmBufferList(const AudioBufferList *list, uint32_t metadataBytes,
    const AudioStreamBasicDescription *format, uint32_t frames, REVPCMBufferView *view) {
    const bool planar = (format->mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0;
    const uint32_t count = planar ? format->mChannelsPerFrame : 1;
    const uint64_t required = offsetof(AudioBufferList, mBuffers) + (uint64_t)count * sizeof(AudioBuffer);
    REVPCMMemoryRange metadata;
    if (!revpcmRange(list, metadataBytes, &metadata) || metadataBytes < required
        || (uintptr_t)list % _Alignof(AudioBufferList)) return REVPCMInvalidBuffer;
    if (list->mNumberBuffers != count) return REVPCMInvalidBuffer;
    uint64_t dataBytes;
    if (!frames || !revpcmMultiply(frames, format->mBytesPerFrame, &dataBytes)) return REVPCMInvalidBuffer;
    for (uint32_t i = 0; i < count; ++i) {
        const AudioBuffer *buffer = &list->mBuffers[i];
        if (buffer->mNumberChannels != (planar ? 1 : format->mChannelsPerFrame)
            || buffer->mDataByteSize < dataBytes
            || (uintptr_t)buffer->mData % (format->mBitsPerChannel / 8)
            || !revpcmRange(buffer->mData, buffer->mDataByteSize, &view->data[i])) return REVPCMInvalidBuffer;
    }
    view->list = list; view->count = count;
    return REVPCMOK;
}

static REVPCMTransitionStatus revpcmWeights(const REVPCMTransitionPlan *p, uint64_t position,
    REVPCMFrameWeights *weights) {
    if (position < p->incomingStartFrame) {
        *weights = (REVPCMFrameWeights){.a = position, .ga = 1};
    } else if (p->overlapFrames && position < p->outgoingFrames) {
        const uint64_t j = position - p->incomingStartFrame;
        const REVPCMTransitionGain gain = p->gains[j];
        if (!isfinite(gain.outgoing) || !isfinite(gain.incoming)
            || gain.outgoing < 0 || gain.outgoing > 1 || gain.incoming < 0 || gain.incoming > 1
            || gain.outgoing + gain.incoming <= 0
            || (p->protectsUnityHeadroom && gain.outgoing + gain.incoming > 1 + 8 * DBL_EPSILON)
            || (j == 0 && (gain.outgoing != 1 || gain.incoming != 0))
            || (j + 1 == p->overlapFrames && (gain.outgoing != 0 || gain.incoming != 1))) return REVPCMInvalidSamples;
        *weights = (REVPCMFrameWeights){position, j, gain.outgoing, gain.incoming};
    } else {
        *weights = (REVPCMFrameWeights){.b = position - p->incomingStartFrame, .gb = 1};
    }
    return REVPCMOK;
}

static void revpcmExtend(REVPCMActiveRange *range, uint64_t frame) {
    if (!range->active) { range->active = true; range->first = frame; }
    range->last = frame;
}
static REVPCMTransitionStatus revpcmSpan(const REVPCMSpan *span, const REVPCMTransitionPlan *plan,
    uint64_t sourceFrames, REVPCMActiveRange needed, REVPCMBufferView *view) {
    if (!needed.active) return REVPCMOK;
    if (!span) return REVPCMNeedInput;
    if (span->generation != plan->generation) return REVPCMStaleGeneration;
    if (!revpcmSameFormat(&span->format, &plan->format)) return REVPCMInvalidFormat;
    uint64_t end;
    if (!span->trimAlreadyApplied || span->sourceFrames != sourceFrames
        || !revpcmAdd(span->windowStartFrame, span->windowFrames, &end)
        || end > sourceFrames) return REVPCMInvalidBuffer;
    if (!span->buffers || !span->windowFrames || needed.first < span->windowStartFrame
        || needed.last >= end) return REVPCMNeedInput;
    return revpcmBufferList(span->buffers, span->bufferListBytes, &plan->format, span->windowFrames, view);
}

static bool revpcmOutputAliases(const REVPCMBufferView *output, uint64_t writtenBytes,
    const void *pointer, uint64_t bytes) {
    if (!pointer || !bytes) return false;
    REVPCMMemoryRange other;
    if (!revpcmRange(pointer, bytes, &other)) return true;
    for (uint32_t i = 0; i < output->count; ++i) {
        const REVPCMMemoryRange written = {output->data[i].start, output->data[i].start + (uintptr_t)writtenBytes};
        if (revpcmOverlaps(written, other)) return true;
    }
    return false;
}
static bool revpcmRangeAliases(REVPCMMemoryRange region, const void *pointer, uint64_t bytes) {
    if (!pointer || !bytes) return false;
    REVPCMMemoryRange other;
    return !revpcmRange(pointer, bytes, &other) || revpcmOverlaps(region, other);
}
static const unsigned char *revpcmSample(const REVPCMBufferView *view, const AudioStreamBasicDescription *format,
    uint64_t localFrame, uint32_t channel) {
    const bool planar = (format->mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0;
    const uint32_t buffer = planar ? channel : 0;
    const uint64_t offset = localFrame * format->mBytesPerFrame + (planar ? 0 : channel * (format->mBitsPerChannel / 8));
    return (const unsigned char *)view->list->mBuffers[buffer].mData + offset;
}
static double revpcmRead(const unsigned char *sample, uint32_t bits) {
    if (bits == 32) { float value; memcpy(&value, sample, sizeof value); return value; }
    double value; memcpy(&value, sample, sizeof value); return value;
}
static void revpcmWrite(unsigned char *sample, uint32_t bits, double value) {
    if (bits == 32) { const float converted = (float)value; memcpy(sample, &converted, sizeof converted); }
    else memcpy(sample, &value, sizeof value);
}
static uint64_t revpcmIncomingPosition(const REVPCMTransitionPlan *p, uint64_t position) {
    return position > p->incomingStartFrame ? revpcmMin(position - p->incomingStartFrame, p->incomingFrames) : 0;
}

REVPCMTransitionReceipt REVPCMRenderTransition(const REVPCMTransitionPlan *plan,
    uint64_t expectedGeneration, REVEQState *eqState, uint64_t *nextOutputFrame,
    const REVPCMSpan *outgoing, const REVPCMSpan *incoming,
    AudioBufferList *output, uint32_t outputBufferListBytes, uint32_t requestedFrames) {
    REVPCMTransitionReceipt receipt = {.status = REVPCMInvalidArgument};
    REVPCMMemoryRange clock, eq;
    if ((uintptr_t)nextOutputFrame % _Alignof(uint64_t)
        || !revpcmRange(nextOutputFrame, sizeof *nextOutputFrame, &clock)
        || !revpcmRange(eqState, sizeof *eqState, &eq)) return receipt;
    // EQ is mutable even when metadata and source sample memory appear read-only here.
    if (revpcmRangeAliases(eq, plan, plan ? sizeof *plan : 0)
        || revpcmRangeAliases(eq, nextOutputFrame, sizeof *nextOutputFrame)
        || revpcmRangeAliases(eq, outgoing, outgoing ? sizeof *outgoing : 0)
        || revpcmRangeAliases(eq, incoming, incoming ? sizeof *incoming : 0)
        || revpcmRangeAliases(eq, output, outputBufferListBytes)) {
        receipt.status = REVPCMUnsupportedAlias; return receipt;
    }
    receipt.status = revpcmValidatePlan(plan, eqState, expectedGeneration);
    if (receipt.status != REVPCMOK) return receipt;
    uint64_t tableBytes;
    if (!revpcmMultiply(plan->gainCount, sizeof *plan->gains, &tableBytes)) {
        receipt.status = REVPCMInvalidPlan; return receipt;
    }
    if (revpcmRangeAliases(clock, plan, sizeof *plan)
        || revpcmRangeAliases(clock, eqState, sizeof *eqState)
        || revpcmRangeAliases(clock, plan->gains, tableBytes)
        || revpcmRangeAliases(eq, plan->gains, tableBytes)
        || revpcmRangeAliases(clock, outgoing, outgoing ? sizeof *outgoing : 0)
        || revpcmRangeAliases(clock, incoming, incoming ? sizeof *incoming : 0)) {
        receipt.status = REVPCMUnsupportedAlias; return receipt;
    }
    receipt.overlapFrames = plan->overlapFrames;
    const uint64_t start = *nextOutputFrame;
    receipt.startOutputFrame = receipt.nextOutputFrame = start;
    receipt.outgoingNextFrame = revpcmMin(start, plan->outgoingFrames);
    receipt.incomingNextFrame = revpcmIncomingPosition(plan, start);
    if (start > plan->totalFrames || requestedFrames > plan->maximumRenderFrames) {
        receipt.status = REVPCMInvalidArgument; return receipt;
    }
    if (start == plan->totalFrames) { receipt.status = REVPCMEnd; return receipt; }
    if (!requestedFrames) { receipt.status = REVPCMNoFrames; return receipt; }
    const uint32_t frames = (uint32_t)revpcmMin(requestedFrames, plan->totalFrames - start);
    uint64_t writtenBytes;
    if (!revpcmMultiply(frames, plan->format.mBytesPerFrame, &writtenBytes)) {
        receipt.status = REVPCMInvalidBuffer; return receipt;
    }
    REVPCMBufferView destination = {0}, a = {0}, b = {0};
    receipt.status = revpcmBufferList(output, outputBufferListBytes, &plan->format, frames, &destination);
    if (receipt.status != REVPCMOK) return receipt;
    if (revpcmRangeAliases(clock, output, outputBufferListBytes)) {
        receipt.status = REVPCMUnsupportedAlias; return receipt;
    }
    for (uint32_t i = 0; i < destination.count; ++i) {
        if (revpcmOverlaps(eq, destination.data[i])) { receipt.status = REVPCMUnsupportedAlias; return receipt; }
        const REVPCMMemoryRange written = {destination.data[i].start, destination.data[i].start + (uintptr_t)writtenBytes};
        if (revpcmOverlaps(clock, written)) { receipt.status = REVPCMUnsupportedAlias; return receipt; }
        for (uint32_t j = i + 1; j < destination.count; ++j) {
            const REVPCMMemoryRange peer = {destination.data[j].start, destination.data[j].start + (uintptr_t)writtenBytes};
            if (revpcmOverlaps(written, peer)) { receipt.status = REVPCMUnsupportedAlias; return receipt; }
        }
    }
    if (revpcmOutputAliases(&destination, writtenBytes, output, outputBufferListBytes)
        || revpcmOutputAliases(&destination, writtenBytes, plan, sizeof *plan)
        || revpcmOutputAliases(&destination, writtenBytes, nextOutputFrame, sizeof *nextOutputFrame)
        || revpcmOutputAliases(&destination, writtenBytes, eqState, sizeof *eqState)
        || revpcmOutputAliases(&destination, writtenBytes, plan->gains, tableBytes)
        || revpcmOutputAliases(&destination, writtenBytes, outgoing, outgoing ? sizeof *outgoing : 0)
        || revpcmOutputAliases(&destination, writtenBytes, incoming, incoming ? sizeof *incoming : 0)) {
        receipt.status = REVPCMUnsupportedAlias; return receipt;
    }
    REVPCMActiveRange neededA = {0}, neededB = {0};
    for (uint32_t frame = 0; frame < frames; ++frame) {
        REVPCMFrameWeights weights;
        receipt.status = revpcmWeights(plan, start + frame, &weights);
        if (receipt.status != REVPCMOK) return receipt;
        if (weights.ga != 0) revpcmExtend(&neededA, weights.a);
        if (weights.gb != 0) revpcmExtend(&neededB, weights.b);
    }
    if ((neededA.active && outgoing
            && revpcmRangeAliases(eq, outgoing->buffers, outgoing->bufferListBytes))
        || (neededB.active && incoming
            && revpcmRangeAliases(eq, incoming->buffers, incoming->bufferListBytes))) {
        receipt.status = REVPCMUnsupportedAlias; return receipt;
    }
    receipt.status = revpcmSpan(outgoing, plan, plan->outgoingFrames, neededA, &a);
    if (receipt.status != REVPCMOK) return receipt;
    receipt.status = revpcmSpan(incoming, plan, plan->incomingFrames, neededB, &b);
    if (receipt.status != REVPCMOK) return receipt;
    const REVPCMSpan *spans[2] = {outgoing, incoming};
    const REVPCMBufferView *views[2] = {&a, &b};
    const bool active[2] = {neededA.active, neededB.active};
    for (unsigned voice = 0; voice < 2; ++voice) {
        if (!active[voice]) continue; // No inactive span or ABL dereference.
        if (revpcmOutputAliases(&destination, writtenBytes, spans[voice]->buffers, spans[voice]->bufferListBytes)
            || revpcmRangeAliases(clock, spans[voice]->buffers, spans[voice]->bufferListBytes)) {
            receipt.status = REVPCMUnsupportedAlias; return receipt;
        }
        for (uint32_t buffer = 0; buffer < views[voice]->count; ++buffer) {
            if (revpcmOutputAliases(&destination, writtenBytes,
                    (const void *)views[voice]->data[buffer].start,
                    views[voice]->data[buffer].end - views[voice]->data[buffer].start)
                || revpcmOverlaps(clock, views[voice]->data[buffer])
                || revpcmOverlaps(eq, views[voice]->data[buffer])) {
                receipt.status = REVPCMUnsupportedAlias; return receipt;
            }
        }
    }
    // Validate the entire accessed block before any output or EQ/meter mutation.
    for (uint32_t frame = 0; frame < frames; ++frame) {
        REVPCMFrameWeights weights;
        (void)revpcmWeights(plan, start + frame, &weights); // Immutable table was validated above.
        for (uint32_t channel = 0; channel < plan->format.mChannelsPerFrame; ++channel) {
            const double av = weights.ga != 0 ? revpcmRead(revpcmSample(&a, &plan->format,
                weights.a - outgoing->windowStartFrame, channel), plan->format.mBitsPerChannel) : 0;
            const double bv = weights.gb != 0 ? revpcmRead(revpcmSample(&b, &plan->format,
                weights.b - incoming->windowStartFrame, channel), plan->format.mBitsPerChannel) : 0;
            const double mixed = weights.ga == 1 && weights.gb == 0 ? av
                : weights.gb == 1 && weights.ga == 0 ? bv : av * weights.ga + bv * weights.gb;
            if (!isfinite(av) || !isfinite(bv) || !isfinite(mixed)
                || (plan->format.mBitsPerChannel == 32 && fabs(mixed) > FLT_MAX)) {
                receipt.status = REVPCMInvalidSamples; return receipt;
            }
        }
    }
    for (uint32_t frame = 0; frame < frames; ++frame) {
        REVPCMFrameWeights weights;
        (void)revpcmWeights(plan, start + frame, &weights);
        for (uint32_t channel = 0; channel < plan->format.mChannelsPerFrame; ++channel) {
            const unsigned char *av = weights.ga != 0 ? revpcmSample(&a, &plan->format,
                weights.a - outgoing->windowStartFrame, channel) : NULL;
            const unsigned char *bv = weights.gb != 0 ? revpcmSample(&b, &plan->format,
                weights.b - incoming->windowStartFrame, channel) : NULL;
            unsigned char *target = (unsigned char *)revpcmSample(&destination, &plan->format, frame, channel);
            if (weights.ga == 1 && weights.gb == 0) memcpy(target, av, plan->format.mBitsPerChannel / 8);
            else if (weights.gb == 1 && weights.ga == 0) memcpy(target, bv, plan->format.mBitsPerChannel / 8);
            else revpcmWrite(target, plan->format.mBitsPerChannel,
                (av ? revpcmRead(av, plan->format.mBitsPerChannel) * weights.ga : 0)
                + (bv ? revpcmRead(bv, plan->format.mBitsPerChannel) * weights.gb : 0));
        }
    }
    // All REVEQProcess preconditions hold under its original serialized ownership contract.
    // Keep the original persistent filter/ramp/meter authority, exactly once per combined block.
    (void)REVEQProcess(eqState, output, frames, false);
    const uint64_t end = start + frames; // Bounded above by the checked plan total.
    *nextOutputFrame = end;
    receipt.status = REVPCMOK;
    receipt.renderedFrames = frames;
    receipt.nextOutputFrame = end;
    receipt.outgoingFramesConsumed = (uint32_t)(revpcmMin(end, plan->outgoingFrames) - receipt.outgoingNextFrame);
    receipt.incomingFramesConsumed = (uint32_t)(revpcmIncomingPosition(plan, end) - receipt.incomingNextFrame);
    receipt.outgoingNextFrame = revpcmMin(end, plan->outgoingFrames);
    receipt.incomingNextFrame = revpcmIncomingPosition(plan, end);
    return receipt;
}
