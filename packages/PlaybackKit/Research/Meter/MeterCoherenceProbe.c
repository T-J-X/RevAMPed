#include "AudioDSP.h"
#include <math.h>
#include <pthread.h>
#include <sched.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>

// Exercise the production implementation without allocating an audio device.
// One producer owns prepare/process; two readers race it. One reader also owns
// the control-thread enable/disable calls, matching their serialized UI contract.
enum { PublicationCount = 250000, ReaderCount = 2, FramesPerBlock = 16 };
typedef struct {
    REVEQState *state;
    _Atomic unsigned ready;
    _Atomic bool start;
    _Atomic bool done;
    unsigned producerFailures;
} Probe;
typedef struct {
    Probe *probe;
    bool toggles;
    unsigned long long reads, available, unavailable, failures;
} Reader;

static void awaitStart(Probe *probe) {
    atomic_fetch_add_explicit(&probe->ready, 1, memory_order_release);
    while (!atomic_load_explicit(&probe->start, memory_order_acquire)) sched_yield();
}

static void *produce(void *context) {
    Probe *probe = context;
    awaitStart(probe);
    for (unsigned index = 0; index < PublicationCount; ++index) {
        // Every field encodes the same block identity. Mixed publications must
        // not be accepted, including when prepare publishes unavailable first.
        const unsigned identity = index % 1024;
        const unsigned channels = identity % REVEQMaximumChannels + 1;
        const float amplitude = (float)(identity + 1) / 2048;
        AudioStreamBasicDescription format = {
            .mSampleRate = 32000 + identity * 32,
            .mFormatID = kAudioFormatLinearPCM,
            .mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagsNativeEndian,
            .mBytesPerPacket = channels * sizeof(float), .mFramesPerPacket = 1,
            .mBytesPerFrame = channels * sizeof(float), .mChannelsPerFrame = channels,
            .mBitsPerChannel = 32
        };
        float samples[FramesPerBlock * REVEQMaximumChannels];
        for (unsigned sample = 0; sample < FramesPerBlock * channels; ++sample) samples[sample] = amplitude;
        AudioBufferList buffers = { .mNumberBuffers = 1, .mBuffers = {{
            .mNumberChannels = channels,
            .mDataByteSize = FramesPerBlock * channels * sizeof(float), .mData = samples
        }}};
        if (!REVEQPrepare(probe->state, &format)
            || !REVEQProcess(probe->state, &buffers, FramesPerBlock, false)) ++probe->producerFailures;
    }
    atomic_store_explicit(&probe->done, true, memory_order_release);
    return NULL;
}

static bool coherent(REVEQVisualizationLevels levels) {
    if (!levels.isAvailable) {
        return levels.rms == 0 && levels.peak == 0 && levels.sampleRate == 0 && levels.channelCount == 0;
    }
    if (!isfinite(levels.peak) || levels.peak <= 0 || levels.peak > 0.5 || levels.rms != levels.peak) return false;
    const double scaled = levels.peak * 2048;
    if (scaled != floor(scaled)) return false;
    const unsigned identity = (unsigned)scaled - 1;
    return levels.channelCount == identity % REVEQMaximumChannels + 1
        && levels.sampleRate == 32000 + identity * 32;
}

static void *consume(void *context) {
    Reader *reader = context;
    Probe *probe = reader->probe;
    awaitStart(probe);
    do {
        if (reader->toggles && reader->reads % 127 == 0) {
            REVEQSetVisualizationEnabled(probe->state, false);
            const REVEQVisualizationLevels disabled = REVEQReadVisualizationLevels(probe->state);
            if (disabled.isAvailable || !coherent(disabled)) ++reader->failures;
            REVEQSetVisualizationEnabled(probe->state, true);
        }
        const REVEQVisualizationLevels levels = REVEQReadVisualizationLevels(probe->state);
        ++reader->reads;
        if (levels.isAvailable) ++reader->available; else ++reader->unavailable;
        if (!coherent(levels)) ++reader->failures;
    } while (!atomic_load_explicit(&probe->done, memory_order_acquire));
    return NULL;
}

static int run(bool toggles) {
    Probe probe = { .state = REVEQCreate() };
    if (!probe.state) return 2;
    REVEQSetVisualizationEnabled(probe.state, true);
    Reader readers[ReaderCount] = {{.probe = &probe}, {.probe = &probe, .toggles = toggles}};
    pthread_t producer, consumers[ReaderCount];
    if (pthread_create(&producer, NULL, produce, &probe) != 0) exit(2);
    for (unsigned index = 0; index < ReaderCount; ++index) {
        if (pthread_create(&consumers[index], NULL, consume, &readers[index]) != 0) exit(2);
    }
    while (atomic_load_explicit(&probe.ready, memory_order_acquire) != ReaderCount + 1) sched_yield();
    atomic_store_explicit(&probe.start, true, memory_order_release);
    pthread_join(producer, NULL);
    unsigned long long available = 0, unavailable = 0, failures = probe.producerFailures;
    for (unsigned index = 0; index < ReaderCount; ++index) {
        pthread_join(consumers[index], NULL);
        available += readers[index].available; unavailable += readers[index].unavailable;
        failures += readers[index].failures;
        if (readers[index].available == 0) ++failures;
    }
    REVEQRelease(probe.state);
    printf("{\"toggles\":%s,\"publications\":%u,\"readers\":%u,\"availableSnapshots\":%llu,\"unavailableSnapshots\":%llu,\"failures\":%llu}\n",
        toggles ? "true" : "false", PublicationCount, ReaderCount, available, unavailable, failures);
    return failures == 0 ? 0 : 1;
}

int main(void) {
    int result = run(false);
    result |= run(true);
    return result;
}
