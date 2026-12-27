// Invented constant-level steps, impulses, and silence. No music or file I/O.
#include "AudioDSP.h"
#include <assert.h>
#include <math.h>
#include <string.h>

enum { rate = 8000, frames = 16000, quiet = 3200, channels = 2 };
static float tail[frames * channels], head[frames * channels];
static REVPCMTransitionGain table[quiet];
static const AudioStreamBasicDescription format = {
    rate, kAudioFormatLinearPCM, kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagsNativeEndian,
    8, 1, 8, channels, 32, 0
};
static REVPCMEdgeSummary measure(const float *data, REVPCMEdge edge, unsigned block) {
    REVPCMEdgeMeter meter;
    assert(REVPCMStartEdge(&meter, &format, frames, edge) == REVPCMOK);
    for (unsigned i = 0; i < frames; i += block) {
        unsigned n = frames - i < block ? frames - i : block;
        assert(REVPCMAppendEdge(&meter, i, data + channels*i, channels*n*sizeof(float)) == REVPCMOK);
    }
    return REVPCMFinishEdge(&meter);
}

void checkMeasuredBoundaries(REVEQState *eq) {
    assert(eq && REVEQPrepare(eq, &format));
    for (unsigned i = 0; i < frames; ++i) {
        for (unsigned c = 0; c < channels; ++c) {
            const float sign = c == 1 ? -1.f : 1.f;
            tail[channels*i+c] = sign * (i >= frames-quiet ? 0.025f : 0.4f);
            head[channels*i+c] = sign * (i < quiet ? 0.05f : 0.4f);
        }
    }
    const REVPCMEdgeSummary a = measure(tail, REVPCMOutgoingTail, 127);
    const REVPCMEdgeSummary b = measure(head, REVPCMIncomingHead, 199);
    const REVPCMEdgeSummary whole = measure(tail, REVPCMOutgoingTail, frames);
    assert(a.version == REVPCMAnalysisVersion && a.quietFrames == quiet && b.quietFrames == quiet);
    assert(fabs(a.rms - sqrt(0.8*0.16 + 0.2*0.025*0.025)) < 1e-7);
    assert(a.rms == whole.rms && a.edgeRMS == whole.edgeRMS && a.immediatePeak == whole.immediatePeak);
    assert(a.quietFrames == whole.quietFrames && a.silentFrames == 0 && fabs(a.edgeRMS-0.025) < 1e-7);
    REVPCMOverlapRequest r = {frames, frames, frames, frames, 6, REVPCMSmart, REVPCMBalanced, false, true};
    const REVPCMSmartChoice pick = REVPCMChooseMeasuredOverlap(&format, &r, &a, &b, true, false);
    assert(pick.reason == REVPCMSmartMeasured && pick.frames == quiet);
    // Drive the real protected equal-power renderer with the measured choice.
    REVPCMTransitionPlan plan;
    assert(REVPCMPrepareTransition(eq, &format, frames, frames, pick.frames, 83, 257, REVPCMEqualPower,
                                  true, table, quiet, &plan) == REVPCMOK);
    float samples[257*channels];
    AudioBufferList al = {1, {{channels, sizeof tail, tail}}}, bl = {1, {{channels, sizeof head, head}}};
    AudioBufferList destination = {1, {{channels, sizeof samples, samples}}};
    REVPCMSpan left = {format, 83, frames, 0, frames, sizeof al, &al, true};
    REVPCMSpan right = {format, 83, frames, 0, frames, sizeof bl, &bl, true};
    uint64_t clock = 0, consumedA = 0, consumedB = 0;
    assert(plan.totalFrames == 2*frames-quiet);
    while (clock < plan.totalFrames) {
        const uint64_t at = clock;
        REVPCMTransitionReceipt receipt = REVPCMRenderTransition(&plan, 83, eq, &clock, &left, &right,
                                                                 &destination, sizeof destination, 257);
        assert(receipt.status == REVPCMOK && receipt.renderedFrames && clock == at + receipt.renderedFrames);
        consumedA += receipt.outgoingFramesConsumed;
        consumedB += receipt.incomingFramesConsumed;
        for (unsigned i=0; i<receipt.renderedFrames; ++i) {
            const unsigned t = (unsigned)at+i;
            for (unsigned c=0; c<channels; ++c) {
                float value = samples[channels*i+c];
                if (t < frames-quiet) assert(value == tail[channels*t+c]);
                else if (t >= frames) assert(value == head[channels*(t-frames+quiet)+c]);
                else {
                    const double angle = (t-frames+quiet) * acos(-1.0) / (2*(quiet-1));
                    const double expected = (0.025*cos(angle)+0.05*sin(angle))/(cos(angle)+sin(angle));
                    assert(fabs((c ? -value : value) - expected) < 1e-6);
                }
            }
        }
    }
    assert(consumedA == frames && consumedB == frames);
    assert(REVPCMChooseMeasuredOverlap(&format,&r,&a,&b,true,true).reason == REVPCMSmartProtectedSpeech);
    assert(REVPCMChooseMeasuredOverlap(&format,&r,&a,&b,false,false).reason == REVPCMSmartUnverifiedTrim);
    r.incomingReady = false;
    assert(REVPCMChooseMeasuredOverlap(&format,&r,&a,&b,true,false).reason == REVPCMSmartWaiting);
    r.incomingReady = true;
    r.preparedIncomingFrames = 2;
    assert(REVPCMChooseMeasuredOverlap(&format,&r,&a,&b,true,false).reason == REVPCMSmartShortWindow);
    r.preparedIncomingFrames = 4200;
    assert(REVPCMChooseMeasuredOverlap(&format,&r,&a,&b,true,false).frames == 2800);
    r.preparedIncomingFrames = frames;
    r.analysisValid = true; // Cannot override missing or wrong measurements.
    assert(!REVPCMChooseMeasuredOverlap(&format,&r,&a,NULL,true,false).frames);
    assert(!REVPCMChooseMeasuredOverlap(&format,&r,&b,&a,true,false).frames);
    REVPCMEdgeSummary stale = b;
    stale.version++;
    assert(!REVPCMChooseMeasuredOverlap(&format,&r,&a,&stale,true,false).frames);
    stale = b; stale.rms = NAN;
    assert(!REVPCMChooseMeasuredOverlap(&format,&r,&a,&stale,true,false).frames);
    AudioStreamBasicDescription other = format;
    other.mSampleRate = 48000;
    assert(REVPCMChooseMeasuredOverlap(&other,&r,&a,&b,true,false).reason == REVPCMSmartMismatchedFormat);
    head[1] = 0.90f;
    REVPCMEdgeSummary changed = measure(head, REVPCMIncomingHead, 1);
    assert(REVPCMChooseMeasuredOverlap(&format,&r,&a,&changed,true,false).reason == REVPCMSmartImmediateAttack);
    head[1] = 1.1f;
    changed = measure(head, REVPCMIncomingHead, 1024);
    assert(REVPCMChooseMeasuredOverlap(&format,&r,&a,&changed,true,false).reason == REVPCMSmartOverload);
    memset(head, 0, 1600*channels*sizeof(float));
    changed = measure(head, REVPCMIncomingHead, 19);
    assert(REVPCMChooseMeasuredOverlap(&format,&r,&a,&changed,true,false).reason == REVPCMSmartPreserveSilence);
    for (unsigned i=0; i<frames*channels; ++i) head[i] = 0.002f;
    changed = measure(head, REVPCMIncomingHead, 23);
    assert(REVPCMChooseMeasuredOverlap(&format,&r,&a,&changed,true,false).reason == REVPCMSmartLevelDifference);
    for (unsigned i=0; i<frames*channels; ++i) head[i] = 0.4f;
    changed = measure(head, REVPCMOutgoingTail, 63);
    assert(REVPCMChooseMeasuredOverlap(&format,&r,&changed,&b,true,false).reason == REVPCMSmartActiveBoundary);

    // No mutation on invalid chunks, including a late nonfinite value.
    REVPCMEdgeMeter meter;
    assert(REVPCMStartEdge(&meter,&format,frames,REVPCMIncomingHead) == REVPCMOK);
    assert(REVPCMAppendEdge(&meter,1,head,8) == REVPCMInvalidArgument);
    assert(REVPCMAppendEdge(&meter,0,head,7) == REVPCMInvalidBuffer);
    assert(REVPCMAppendEdge(&meter,0,&meter,8) == REVPCMUnsupportedAlias);
    assert(REVPCMAppendEdge(&meter,0,NULL,8) == REVPCMInvalidBuffer);
    assert(REVPCMAppendEdge(&meter,0,head,8) == REVPCMOK);
    assert(REVPCMFinishEdge(&meter).version == 0);
    head[frames*channels-1] = NAN;
    assert(REVPCMAppendEdge(&meter,1,head+2,sizeof head-8) == REVPCMInvalidSamples);
    assert(meter.consumed == 1 && meter.energy[1] == 0 && meter.peaks[1] == 0);
    assert(REVPCMAppendEdge(&meter,1,head,sizeof head) == REVPCMInvalidBuffer);
    assert(REVPCMStartEdge(&meter,&format,rate*12+1,REVPCMIncomingHead) == REVPCMInvalidArgument);
    other.mSampleRate = 768000;
    assert(REVPCMStartEdge(&meter,&other,768000*12,REVPCMIncomingHead) == REVPCMInvalidArgument);
    other.mFormatFlags |= kAudioFormatFlagIsNonInterleaved;
    assert(REVPCMStartEdge(&meter,&other,frames,REVPCMIncomingHead) == REVPCMInvalidFormat);
}
