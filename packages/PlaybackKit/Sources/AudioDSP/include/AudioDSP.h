#ifndef REVAMPED_AUDIO_DSP_H
#define REVAMPED_AUDIO_DSP_H

#include <stdbool.h>
#include <stdint.h>
#if defined(__APPLE__)
#include <AudioToolbox/AudioToolbox.h>
#include <MediaToolbox/MediaToolbox.h>
#else
// Standalone in-memory PCM for the portable numeric engine. These identifiers
// have meaning only within this build. They are not an OS interchange format.
// A platform adapter must populate these fields from its own verified decoder.
typedef int32_t OSStatus;
static const uint32_t kAudioFormatLinearPCM = 1;
static const uint32_t kAudioFormatFlagIsFloat = 1u << 0;
static const uint32_t kAudioFormatFlagIsBigEndian = 1u << 1;
static const uint32_t kAudioFormatFlagIsPacked = 1u << 2;
static const uint32_t kAudioFormatFlagIsNonInterleaved = 1u << 3;
static const uint32_t kAudioFormatFlagIsSignedInteger = 1u << 4;
#if defined(__BYTE_ORDER__) && __BYTE_ORDER__ == __ORDER_BIG_ENDIAN__
static const uint32_t kAudioFormatFlagsNativeEndian = 1u << 1;
#else
static const uint32_t kAudioFormatFlagsNativeEndian = 0;
#endif
typedef struct {
    double mSampleRate;
    uint32_t mFormatID, mFormatFlags, mBytesPerPacket, mFramesPerPacket;
    uint32_t mBytesPerFrame, mChannelsPerFrame, mBitsPerChannel, mReserved;
} AudioStreamBasicDescription;
typedef struct {
    uint32_t mNumberChannels, mDataByteSize;
    void *mData;
} AudioBuffer;
typedef struct {
    uint32_t mNumberBuffers;
    AudioBuffer mBuffers[1];
} AudioBufferList;
#endif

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

/// Shared control and filter eligibility, including numerical separation from Nyquist.
bool REVEQBandIsActive(double sampleRate, uint32_t band);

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

#if defined(__APPLE__)
/// Returns a retained tap. It retains state independently until finalization.
OSStatus REVEQCreateTap(REVEQState *state, MTAudioProcessingTapRef *tapOut)
    API_AVAILABLE(macos(27.0), ios(27.0));
#endif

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

/// Control-thread analysis of authorized, verified and already-trimmed PCM.
/// A meter consumes contiguous native Float32 interleaved chunks in playback
/// order. The window starts at the song head or ends exactly at the song tail.
/// Sample peaks are not true-peak or loudness measurements. No file access,
/// heap allocation, silence removal, sample storage or render callback work.
enum { REVPCMAnalysisVersion = 1, REVPCMAnalysisBins = 120 };
typedef enum { REVPCMOutgoingTail = 1, REVPCMIncomingHead = 2 } REVPCMEdge;
typedef struct {
    uint32_t version, sampleRate, channels, frames, consumed, binFrames;
    REVPCMEdge edge;
    double energy[REVPCMAnalysisBins], peaks[REVPCMAnalysisBins];
    double immediatePeak;
} REVPCMEdgeMeter;

typedef struct {
    uint32_t version, sampleRate, channels, frames, quietFrames, silentFrames;
    REVPCMEdge edge;
    double rms, peak, edgeRMS, immediatePeak;
} REVPCMEdgeSummary;

typedef enum {
    REVPCMSmartUnavailable = 0, REVPCMSmartProtectedSpeech, REVPCMSmartUnverifiedTrim,
    REVPCMSmartWaiting, REVPCMSmartMismatchedFormat, REVPCMSmartShortWindow,
    REVPCMSmartOverload, REVPCMSmartPreserveSilence, REVPCMSmartLevelDifference,
    REVPCMSmartImmediateAttack, REVPCMSmartActiveBoundary, REVPCMSmartMeasured
} REVPCMSmartReason;

typedef struct { uint64_t frames; REVPCMSmartReason reason; } REVPCMSmartChoice;

REVPCMTransitionStatus REVPCMStartEdge(REVPCMEdgeMeter *meter,
    const AudioStreamBasicDescription *format, uint32_t frames, REVPCMEdge edge);
REVPCMTransitionStatus REVPCMAppendEdge(REVPCMEdgeMeter *meter, uint32_t startFrame,
    const void *interleaved, uint32_t byteCount);
/// Returns version zero for an incomplete measurement.
REVPCMEdgeSummary REVPCMFinishEdge(const REVPCMEdgeMeter *meter);
/// A missing, unrelated, unsafe or late analysis never requests a fade. The
/// caller validates source/queue identity, route and album continuity first.
/// The analysisValid bit in the request is ignored. Measurements decide.
REVPCMSmartChoice REVPCMChooseMeasuredOverlap(const AudioStreamBasicDescription *format,
    const REVPCMOverlapRequest *request, const REVPCMEdgeSummary *outgoing,
    const REVPCMEdgeSummary *incoming, bool verifiedPostTrim, bool knownSpoken);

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

/// Serialized manual rendering of two complete, independently verified voices.
/// All operations belong to one owner. No background producer or audio unit
/// may access these pointers. The control side reserves PCM before Create,
/// disposes storage after its last render returns and then releases the pins.
typedef struct REVPCMFinitePair REVPCMFinitePair;
REVPCMFinitePair *REVPCMFiniteCreate(const AudioStreamBasicDescription *format,
    uint32_t outgoingFrames, uint32_t incomingFrames, uint64_t generation,
    const REVEQConfiguration *configuration);
bool REVPCMFiniteAppend(REVPCMFinitePair *pair, bool incoming, uint32_t startFrame,
    const void *samples, uint32_t bytes);
bool REVPCMFiniteSeal(REVPCMFinitePair *pair);
bool REVPCMFiniteSetPaused(REVPCMFinitePair *pair, uint64_t generation, bool paused);
/// Accepts at most REVPCMMaximumRenderFrames interleaved frames. The caller
/// supplies independent aligned storage. Pause and EOF fill unused frames
/// with silence. Neither advances the one authoritative plan clock.
REVPCMTransitionReceipt REVPCMFiniteRender(REVPCMFinitePair *pair, uint64_t generation,
    float *output, uint32_t outputSampleCapacity, uint32_t requestedFrames);
/// Control only. Reclaim A independently after the last successful read.
bool REVPCMFiniteReleaseOutgoing(REVPCMFinitePair *pair, uint64_t generation);
void REVPCMFiniteDispose(REVPCMFinitePair *pair);

#endif
