# C03.2 — measured native transition scheduling spike

This directory is an isolated research packet. It does **not** change the production player, qualify live Plex transitions, or complete the first-release gapless/fade requirement.

## Scope and ownership

- Owner: shared audio/DSP research packet, only this directory.
- Inputs: the settings/playback contract, audio fidelity skill, existing `PlaybackController`/`EqualizerTap`/`AudioDSP`, and declarations in the installed macOS 27.0 SDK.
- Invariants: one process playback authority; no UI-timer fades; protected album continuity; retain every intended source sample; distinguish processing from output fidelity; no physical/simulator mutations or external media.
- Validation: actual native offline renderer output is captured as stereo Float32 CAF and compared sample by sample with deterministic, generated references. The captures contain synthetic noise/test levels, not licensed music.
- Integration: research code is outside package targets. No dependencies, app targets, controller files, DSP files or simulator settings were changed.

## Run the engine experiment

```sh
zsh packages/PlaybackKit/Research/Transitions/run_probe.sh
```

Requires the inspected Apple silicon macOS/Xcode 27 toolchain. The runner compiles in Swift 6 mode for macOS 27.0 and writes its executable, CAF captures and `results.json` under this directory's ignored `.build/`. The saved `ENGINE_RESULTS.json` contains four recorded runs, not fixtures of expected outcomes. Re-running does not overwrite the saved report automatically.

The engine runs exclusively in `.offline` manual rendering mode and never connects to an output device. The inspected API uses the new throwing `connectNode(_:to:format:)` and `playAudio()` declarations.

## Engine results

On macOS **27.2 (26B5091g)** with the **27.0 SDK**, these tested same-format, fully prepared PCM paths produced **zero differing samples** and matching reference/output SHA-256 digests:

| Captured behavior | Corpus / condition |
|---|---|
| Two adjacent buffers on one player node | 44.1/48/96 kHz × 64/257/1024 render-frame blocks; 96,013 source frames split at sample 47,993; 512 silent tail frames checked |
| Many explicitly timed buffers | Irregular chunk sizes 37/1009/257/4096; one player timeline |
| Two adjacent player nodes | Shared engine; incoming begins at sample 47,993 |
| Equal-power overlap | Two nodes, incoming begins at 41,999, overlap 6,001 frames, total 82,006 frames |
| Whole-engine pause/resume | Pause after frame 12,001, preserve remaining prepared buffers and render clock |
| Explicit buffering recovery | Retain complete outgoing source, declare 777 frames of silence, reset/reanchor graph, then preserve complete incoming source |

For coherent 0.95-amplitude sources, equal-power overlap peaks at **1.343502879** without protection. Applying a fixed `1 / sqrt(2)` gain to both entire voices yields a **0.949999988** peak. This demonstrates the chosen fixture's sum/headroom relationship. It is not a true-peak limiter qualification, not an endorsement of changing gain abruptly at overlap entry, and not a test of EQ/normalization interaction. Production needs a separately qualified smooth headroom policy.

Two **unsafe negative controls are deliberately retained** in the report: scheduling a newly available source at the *current* manual render sample time after starvation, with and without explicit player preparation. Across four runs, all **64 prepared/recovery comparisons passed exactly**. Of the eight unsafe-control attempts, **two matched and six failed**. In failed captures the incoming opening is replaced by silence, affecting 257–1028 leading frames. The precise internal cause is **unproven**; scheduling/readiness latency and internal render lookahead are hypotheses. Do not hard-code a compensating delay from one run or promote a lucky pass. The runner excludes these named `unsafe-` experiments from its success exit status while preserving their actual `passed` value, error counts, first/last differing frame, and capture hashes.

The tested reset/reanchor recovery preserves all samples, but is an explicit discontinuity after buffering. It is not gapless. This result rules out naive late timestamp insertion as the production recovery strategy.

## Existing AVPlayer and native alternatives

The current production controller handles item end, tears down the previous item/tap/loader, resolves the next source and installs another item. That sequence has no measured render-clock continuity. `MTAudioProcessingTap` receives its associated item's source audio and has no independent decoder for the next queued item.

The installed `AVPlayer.h` describes `AVQueuePlayer` as playing items **“as gaplessly as possible … depending on the timely availability of media data.”** A bounded prequeue is a credible small adjacency experiment, but this conditional wording is not sample-exact evidence and the queue API has no overlap mixer. Joining captured item-tap buffers would conceal wall-clock silence between items and is not a valid continuity proof.

`AVMutableComposition` is the lower-change prepared-pair candidate: map verified source ranges onto two composition audio tracks, overlap their timelines, apply per-track timed volume ramps, and attach the existing single `mixID` EQ tap to the combined result. Global EQ must remain after the mix. Composition insertion uses exact `CMTime` frame timescales; it still requires measurement of decoded sample ranges and actual ramp behavior. A separate composition probe in this directory investigates this path.

### Prepared-composition capture

```sh
zsh packages/PlaybackKit/Research/Transitions/run_composition_probe.sh
```

The composition probe compiles the existing `AudioDSP.c` without changing it, generates two stereo Float32 CAF files, prepares their assets asynchronously, constructs a composition and captures `AVAssetReaderAudioMixOutput`. It also starts a **muted** AVPlayer containing the composition and one postmix EQ tap. This second probe exercises native player processing without audible output; it does not record the physical device. Local source/reference/capture CAFs and JSON are saved under `.build/composition-evidence/`; the immutable report copied from the recorded run is `COMPOSITION_RESULTS.json`.

| Check | Observed result |
|---|---|
| Adjacent source ranges, split at frame 53,123 | **PASS:** 121,037 captured frames, maximum error 0, identical PCM hash, no timestamp discontinuities |
| Two-track linear overlap, 12,347 frames | **PARTIAL:** 108,690 frames and continuous timestamps; strict ideal `n/N` ramp comparison **FAILED** at maximum absolute error `1.875311e-5` against `2e-6` tolerance |
| Separately labelled diagnostic ramp hypothesis | `clamp((n−1)/(N−1))` fits this output within `1.192093e-7`; **not a documented or portable interpolation rule**, and does not replace the retained strict failure |
| Muted AVPlayer composition + single postmix EQ | **PASS:** observed 48 kHz, stereo, EQ processing true, source error 0, overload samples 0 |

The adjacent and overlap captures reproduced on a second execution. The native linear law is not the proposed equal-power product fade or Smart analysis. The reader experiment intentionally isolates deprecated synchronous `add`/`startReading`/`copyNextSampleBuffer` APIs; these are research conveniences, not recommended new production code. Adjacent asset insertion and preparation use async APIs.

These results support the **prepared local PCM composition** as the next narrow implementation seam. They do not establish the live AVPlayer boundary waveform: the exact capture came from AVAssetReader, and the muted player observation establishes only composition/tap hookup. A complete claim still needs output capture across the live player boundary.

For authenticated streams, the composition path must prove `.isComposable`, exact duration/trim information, cancellation, readiness, retained resource-loader lifetimes and bounded read-ahead. Insert existing loaded assets/tracks rather than merely reconstructing token-bearing URLs. No public declaration inspected here guarantees that mutating an already-playing composition yields uninterrupted dynamic queue changes. Rebuilding is a generation change with a mapped position; continuity during that rebuild is a separate gate.

Two independent AVPlayers are not a shortcut: their host-time scheduling API does not guarantee media has loaded before the timebase starts, and their item taps do not constitute a common final output capture.

## Proposed integration contracts

Prefer a **bounded prepared composition** under the existing AVPlayer authority if the composition capture proves its local PCM path. Retain an ordered occurrence-to-composition mapping with source start/end, composition start/end and the single display-ownership switch during overlap. Pause and seek apply to the one item. A seek or queue edit cancels preparation by generation and maps the presented occurrence's real position before rebuilding. Do not describe rebuilds as seamless until captured.

If dynamic streaming/codec coverage makes composition unsuitable, the engine alternative should expose these inputs to the same authority:

```swift
// Contract sketches, not production declarations.
struct PreparedPCMChunk { /* occurrence ID, generation, format, frame count, source position, lease */ }
struct ScheduledBoundary { /* common render frame, overlap frames, verified trim, processing facts */ }
protocol PCMPreparation { /* bounded asynchronous decode/prefetch, cancel, seek, EOF/trim evidence */ }
```

The engine would apply codec-required gain and selected normalization per source, a shared sample-based transition envelope/headroom policy, then **one** instance of the existing C equalizer after summation. The current `REVEQProcess` primitive can operate on a validated final `AudioBufferList`; the MediaToolbox-specific tap wrapper cannot be reused as an AVAudioEngine processing node. A custom render-safe audio unit/source integration would be a new, measured adapter. Replacing it with an unrelated `AVAudioUnitEQ` instance would create a second DSP configuration authority and a different response implementation.

Source preparation must be bounded and complete before committing a boundary. Smart mode protects contiguous album intent and chooses zero overlap when analysis or incoming readiness is insufficient. A local-file native decoder is only an initial backend: it does not fulfill authenticated streaming, encoder priming/padding, long-tail formats or server transcode semantics.

## Gates still open

**NOT RUN:** live Plex stream composition/engine decoding, compressed priming/padding, mixed-rate/channel conversion, real-time physical output captures, physical iOS 27.2, lock/background/route recovery, remote seek, interrupted overlap and rapid queue edits, CPU/energy/endurance, and post-mix EQ interaction. The source PCM scheduling results cannot be promoted to these claims.

**Not implemented by this packet:** a production transition coordinator, automatic musical analysis, normalized gain provenance, queue-to-timeline mapping, bounded decoder preparation, or transition settings UI.

## SDK declarations inspected

Installed beneath `/Applications/Xcode-beta 2.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk/System/Library/Frameworks/`:

- `AVFAudio.framework/Headers/AVAudioPlayerNode.h`: scheduling timestamps, adjacent buffer semantics, preparation, stop/reset timeline, pause, and throwing `playAudio` import.
- `AVFAudio.framework/Headers/AVAudioEngine.h`: throwing `connectNode`, offline rendering, manual sample clock, and reset.
- `AVFoundation.framework/Headers/AVPlayer.h`: conditional queue gaplessness and host-time scheduling readiness caveat.
- `AVFoundation.framework/Headers/AVComposition.h`, `AVCompositionTrack.h`, `AVAudioMix.h`: composition source timing, track mixing, range insertion and volume ramps.
- `MediaToolbox.framework/Headers/MTAudioProcessingTap.h`: source-audio callback, insufficient-data/silence behavior, caller latency responsibility and preferred-format tap creation.
