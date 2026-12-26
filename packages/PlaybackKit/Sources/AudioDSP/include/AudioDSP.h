#ifndef REVAMPED_AUDIO_DSP_H
#define REVAMPED_AUDIO_DSP_H

#include <AudioToolbox/AudioToolbox.h>
#include <MediaToolbox/MediaToolbox.h>
#include <stdbool.h>
#include <stdint.h>

enum { REVEQBandCount = 10, REVEQMaximumChannels = 8 };

typedef struct {
    double b0, b1, b2, a1, a2;
} REVEQBiquad;

typedef struct {
    double sampleRate;
    REVEQBiquad bands[REVEQBandCount];
    double linearGain;
    double headroomDB;
    bool enabled;
} REVEQConfiguration;

typedef struct REVEQState REVEQState;

/// Latest completed PCM block across all channels, after EQ/mix and before hardware output.
/// Raw amplitudes may exceed 1. This is sample peak, not true peak or a spectrum.
typedef struct {
    double rms;
    double peak;
    double sampleRate;
    uint32_t channelCount;
    bool isAvailable;
    /// Stable even publication sequence for this coherent completed block; not sample position.
    uint64_t sequence;
    /// Actual meter enable epoch validated by the same coherent read.
    uint64_t epoch;
} REVEQVisualizationLevels;

/// Coefficients and response are calculated on the control thread, never in render.
void REVEQMakeConfiguration(double sampleRate, const double gains[REVEQBandCount],
                            double preampDB, bool autoHeadroom, bool enabled,
                            REVEQConfiguration *configuration);
double REVEQResponseDB(const REVEQConfiguration *configuration, double frequency);

/// One control-thread publisher and one render-thread consumer per state.
REVEQState *REVEQCreate(void);
void REVEQRelease(REVEQState *state);
bool REVEQPublish(REVEQState *state, const REVEQConfiguration *configuration);
double REVEQSampleRate(const REVEQState *state);
uint64_t REVEQFormatGeneration(const REVEQState *state);
uint32_t REVEQChannelCount(const REVEQState *state);
bool REVEQFormatSupported(const REVEQState *state);
bool REVEQIsProcessing(const REVEQState *state);
uint64_t REVEQOverloadCount(const REVEQState *state);
OSStatus REVEQLastSourceError(const REVEQState *state);
/// Off initially. Control-thread toggle invalidates the previous observation immediately.
/// Serialize toggles and normal UI reads on the same control thread.
void REVEQSetVisualizationEnabled(REVEQState *state, bool enabled);
/// A bounded coherent snapshot; unavailable if disabled, unprepared or concurrently changing.
REVEQVisualizationLevels REVEQReadVisualizationLevels(const REVEQState *state);

/// These functions also permit deterministic PCM tests without a device/player.
/// Prepare/process/unprepare require one serialized producer per state. Never call
/// these manually while a tap uses the state, or share that tap across players.
bool REVEQPrepare(REVEQState *state, const AudioStreamBasicDescription *format);
bool REVEQProcess(REVEQState *state, AudioBufferList *buffers, uint32_t frames,
                  bool discontinuity);

/// Returns a retained tap. It retains state independently until finalization.
OSStatus REVEQCreateTap(REVEQState *state, MTAudioProcessingTapRef *tapOut)
    API_AVAILABLE(macos(27.0), ios(27.0));

/// Pure two-span PCM foundation. No decoder, trim inference, route, queue or player authority.
/// Caller retains all immutable spans/tables and serializes prepare/render with the same EQ
/// state. Never render here while an existing native tap uses that state.
enum { REVPCMMaximumRenderFrames = 16384 };

typedef enum {
    REVPCMOK = 0, REVPCMEnd, REVPCMNoFrames, REVPCMNeedInput,
    REVPCMInvalidArgument, REVPCMInvalidFormat, REVPCMInvalidPlan,
    REVPCMInvalidBuffer, REVPCMInvalidSamples, REVPCMUnsupportedAlias,
    REVPCMStaleGeneration
} REVPCMTransitionStatus;

typedef enum { REVPCMLinear = 0, REVPCMEqualPower, REVPCMSmoothEqualGain } REVPCMTransitionCurve;
typedef enum { REVPCMGapless = 0, REVPCMManual, REVPCMSmart } REVPCMTransitionMode;
typedef enum { REVPCMGentle = 0, REVPCMBalanced, REVPCMPronounced } REVPCMTransitionIntensity;

/// Already verified control-side readiness, not an analysis or authorization assertion by C.
typedef struct {
    uint64_t outgoingFrames, incomingFrames;
    uint64_t preparedOutgoingFrames, preparedIncomingFrames;
    double seconds;
    REVPCMTransitionMode mode;
    REVPCMTransitionIntensity intensity;
    bool analysisValid, incomingReady;
} REVPCMOverlapRequest;

/// Gains include optional disclosed conservative overlap attenuation, for unity prior gains.
typedef struct { double outgoing, incoming; } REVPCMTransitionGain;

/// Immutable after preparation. Reuse requires a fresh nonzero caller generation; the caller
/// retires the expected generation on source/occurrence changes, including value-equal ABA.
/// eqState is nonowning; its exact identity and prepared format generation are fenced.
typedef struct {
    AudioStreamBasicDescription format;
    REVEQState *eqState;
    uint64_t generation, eqFormatGeneration;
    uint64_t outgoingFrames, incomingFrames;
    uint64_t requestedOverlapFrames, overlapFrames, incomingStartFrame, totalFrames;
    const REVPCMTransitionGain *gains;
    uint64_t gainCount;
    uint32_t maximumRenderFrames;
    REVPCMTransitionCurve curve;
    bool protectsUnityHeadroom;
} REVPCMTransitionPlan;

/// All frame positions refer to already-trimmed usable PCM. No resampling/remap/silence trim.
/// bufferListBytes is actual caller-owned flexible ABL metadata capacity, not sample storage.
/// Sample storage is described by each AudioBuffer.mDataByteSize. Both are caller guarantees;
/// raw pointers cannot attest lifetime or physical allocation. Only active spans are accessed.
typedef struct {
    AudioStreamBasicDescription format;
    uint64_t generation, sourceFrames, windowStartFrame;
    uint32_t windowFrames, bufferListBytes;
    const AudioBufferList *buffers;
    bool trimAlreadyApplied;
} REVPCMSpan;

/// Source consumption is timeline advancement, including zero-gain endpoint frames which
/// require no source read. Failure/need-input returns zero consumption and leaves all state.
typedef struct {
    REVPCMTransitionStatus status;
    uint32_t renderedFrames, outgoingFramesConsumed, incomingFramesConsumed;
    uint64_t startOutputFrame, nextOutputFrame, outgoingNextFrame, incomingNextFrame;
    uint64_t overlapFrames;
} REVPCMTransitionReceipt;

/// Control only. Manual1…12 seconds; first bound the Smart1…12 maximum to the actual
/// prepared/half-source window, then Gentle1/3/Balanced2/3/Pronounced1 of that eligible window.
/// Missing/late/invalid Smart analysis gives N0.
/// N1 is N0. A six-second eligible maximum yields2/4/6 seconds when preparation permits.
/// No output mutation on failure; no allocation.
REVPCMTransitionStatus REVPCMChooseOverlap(const AudioStreamBasicDescription *format,
    const REVPCMOverlapRequest *request, uint64_t *overlapFrames);

/// Control only; fills caller table and plan after all bounds/alias checks. Exact curve
/// endpoints, optional H=1/(gA+gB), N0/1 gapless. Requested N>=2 must fit12 seconds and each
/// source half. Preserves the existing EQ state; never prepares/resets it. No allocation.
REVPCMTransitionStatus REVPCMPrepareTransition(REVEQState *eqState,
    const AudioStreamBasicDescription *format, uint64_t outgoingFrames,
    uint64_t incomingFrames, uint64_t overlapFrames, uint64_t generation,
    uint32_t maximumRenderFrames, REVPCMTransitionCurve curve, bool protectUnityHeadroom,
    REVPCMTransitionGain *gainStorage, uint64_t gainCapacity, REVPCMTransitionPlan *plan);

/// One serialized real-time consumer. Atomic bounded block: reject invalid/stale/need-input
/// before clock/output/EQ/meter mutation. NULL inactive voices are allowed. No in-place or
/// overlapping output planes/source/table/metadata. Output data must be sample-aligned.
/// Mutable EQ storage must be disjoint from all plan/table/span/active ABL/sample storage
/// and output ABL metadata/data. Address checks cannot attest arbitrary pointer lifetimes.
/// Validate only accessed bounded samples; mix once, then REVEQProcess exactly once without
/// boundary reset. No allocation/locks/I/O/trigonometry/table generation/Swift or ObjC hop.
/// Pause means no call; a zero-frame call also leaves the clock/EQ/meter unchanged.
REVPCMTransitionReceipt REVPCMRenderTransition(const REVPCMTransitionPlan *plan,
    uint64_t expectedGeneration, REVEQState *eqState, uint64_t *nextOutputFrame,
    const REVPCMSpan *outgoing, const REVPCMSpan *incoming,
    AudioBufferList *output, uint32_t outputBufferListBytes, uint32_t requestedFrames);

#endif
