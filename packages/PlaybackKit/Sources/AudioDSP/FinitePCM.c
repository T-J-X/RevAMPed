#include "AudioDSP.h"
#include <math.h>
#include <stdlib.h>
#include <string.h>

// A bounded owner for the existing transition kernel. It consumes already
// decoded samples, never a file, decoder, player item or device clock.
typedef struct {
    AudioBufferList list;
    REVPCMSpan span;
    uint32_t written;
} FiniteVoice;

struct REVPCMFinitePair {
    REVEQState *eq;
    REVPCMTransitionPlan plan;
    FiniteVoice voice[2];
    uint64_t clock;
    bool sealed;
    bool paused;
};

// Combined original + copy is at most 32 MiB per voice. Actual available
// space in the decoder's shared 64 MiB budget is enforced by the Swift owner.
enum { voiceLimit = 16 * 1024 * 1024 };

void REVPCMFiniteDispose(REVPCMFinitePair *pair) {
    if (!pair) return;
    for (int v = 0; v < 2; ++v) free(pair->voice[v].list.mBuffers[0].mData);
    if (pair->eq) REVEQRelease(pair->eq);
    free(pair);
}

REVPCMFinitePair *REVPCMFiniteCreate(const AudioStreamBasicDescription *format,
    uint32_t outgoingFrames, uint32_t incomingFrames, uint64_t generation,
    const REVEQConfiguration *configuration) {
    if (!format || !configuration || !generation || !outgoingFrames || !incomingFrames ||
        !isfinite(format->mSampleRate) || format->mSampleRate < 8000 ||
        format->mSampleRate > 768000 || floor(format->mSampleRate) != format->mSampleRate ||
        format->mSampleRate != configuration->sampleRate ||
        format->mFormatID != kAudioFormatLinearPCM ||
        format->mFormatFlags != (kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagsNativeEndian) ||
        format->mBitsPerChannel != 32 || format->mFramesPerPacket != 1 ||
        !format->mChannelsPerFrame || format->mChannelsPerFrame > 2 ||
        format->mBytesPerFrame != sizeof(float) * format->mChannelsPerFrame ||
        format->mBytesPerPacket != format->mBytesPerFrame ||
        outgoingFrames > voiceLimit / format->mBytesPerFrame ||
        incomingFrames > voiceLimit / format->mBytesPerFrame ||
        outgoingFrames > 12 * format->mSampleRate || incomingFrames > 12 * format->mSampleRate) return NULL;

    REVPCMFinitePair *pair = calloc(1, sizeof(*pair));
    if (!pair) return NULL;
    pair->eq = REVEQCreate();
    if (!pair->eq || !REVEQPrepare(pair->eq, format) || !REVEQPublish(pair->eq, configuration) ||
        REVPCMPrepareTransition(pair->eq, format, outgoingFrames, incomingFrames, 0, generation,
            REVPCMMaximumRenderFrames, REVPCMLinear, false, NULL, 0, &pair->plan) != REVPCMOK) {
        REVPCMFiniteDispose(pair);
        return NULL;
    }
    for (int v = 0; v < 2; ++v) {
        FiniteVoice *voice = &pair->voice[v];
        uint32_t frames = v ? incomingFrames : outgoingFrames;
        uint32_t bytes = frames * format->mBytesPerFrame;
        voice->list.mNumberBuffers = 1;
        voice->list.mBuffers[0] = (AudioBuffer) {
            .mNumberChannels = format->mChannelsPerFrame, .mDataByteSize = bytes, .mData = malloc(bytes)
        };
        if (!voice->list.mBuffers[0].mData) {
            REVPCMFiniteDispose(pair);
            return NULL;
        }
        voice->span = (REVPCMSpan) {
            .format = *format, .generation = generation, .sourceFrames = frames, .windowStartFrame = 0,
            .windowFrames = frames, .bufferListBytes = sizeof(AudioBufferList),
            .buffers = &voice->list, .trimAlreadyApplied = true
        };
    }
    return pair;
}

bool REVPCMFiniteAppend(REVPCMFinitePair *pair, bool incoming, uint32_t startFrame,
    const void *samples, uint32_t bytes) {
    if (!pair || pair->sealed || !samples || !bytes) return false;
    FiniteVoice *voice = &pair->voice[incoming ? 1 : 0];
    const uint32_t stride = pair->plan.format.mBytesPerFrame;
    if (startFrame != voice->written || bytes % stride ||
        bytes / stride > voice->span.windowFrames - voice->written) return false;
    // Data slices need not be aligned. Do not retain the scoped pointer.
    const unsigned char *source = samples;
    for (uint32_t offset = 0; offset < bytes; offset += sizeof(float)) {
        float sample;
        memcpy(&sample, source + offset, sizeof(float));
        if (!isfinite(sample)) return false;
    }
    unsigned char *destination = voice->list.mBuffers[0].mData;
    memcpy(destination + startFrame * stride, samples, bytes);
    voice->written += bytes / stride;
    return true;
}

bool REVPCMFiniteSeal(REVPCMFinitePair *pair) {
    if (!pair || pair->sealed) return false;
    for (int v = 0; v < 2; ++v) {
        if (pair->voice[v].written != pair->voice[v].span.windowFrames) return false;
    }
    pair->paused = true;
    pair->sealed = true;
    return true;
}

bool REVPCMFiniteSetPaused(REVPCMFinitePair *pair, uint64_t generation, bool paused) {
    if (!pair || !pair->sealed || generation != pair->plan.generation ||
        pair->clock >= pair->plan.totalFrames) return false;
    pair->paused = paused;
    return true;
}

REVPCMTransitionReceipt REVPCMFiniteRender(REVPCMFinitePair *pair, uint64_t generation,
    float *output, uint32_t outputSampleCapacity, uint32_t requestedFrames) {
    REVPCMTransitionReceipt result = {.status = REVPCMInvalidArgument};
    if (!pair || !pair->sealed || requestedFrames > REVPCMMaximumRenderFrames) return result;
    if (generation != pair->plan.generation) {
        result.status = REVPCMStaleGeneration;
        return result;
    }
    const uint32_t channels = pair->plan.format.mChannelsPerFrame;
    const uint32_t samples = requestedFrames * channels;
    if (samples && (!output || (uintptr_t)output % _Alignof(float) || samples > outputSampleCapacity)) {
        result.status = REVPCMInvalidBuffer;
        return result;
    }
    AudioBufferList destination = {.mNumberBuffers = 1};
    destination.mBuffers[0] = (AudioBuffer) {
        .mNumberChannels = channels, .mDataByteSize = samples * (uint32_t)sizeof(float), .mData = output
    };
    const REVPCMSpan *a = pair->clock < pair->plan.outgoingFrames ? &pair->voice[0].span : NULL;
    // A zero request captures stable positions without touching EQ or its meter.
    result = REVPCMRenderTransition(&pair->plan, generation, pair->eq, &pair->clock, a,
        &pair->voice[1].span, &destination, sizeof(destination), pair->paused ? 0 : requestedFrames);
    if ((result.status == REVPCMOK || result.status == REVPCMNoFrames || result.status == REVPCMEnd) &&
        result.renderedFrames < requestedFrames) {
        const uint32_t offset = result.renderedFrames * channels;
        memset(output + offset, 0, (samples - offset) * sizeof(float));
    }
    return result;
}

bool REVPCMFiniteReleaseOutgoing(REVPCMFinitePair *pair, uint64_t generation) {
    if (!pair || !pair->sealed || generation != pair->plan.generation ||
        pair->clock < pair->plan.outgoingFrames || !pair->voice[0].list.mBuffers[0].mData) return false;
    free(pair->voice[0].list.mBuffers[0].mData);
    pair->voice[0] = (FiniteVoice){0};
    return true;
}
