# macOS native audio review — 2026-09-27

Owner: macOS audio reviewer, read-only consumer of the iOS-owned `PlaybackKit`. No shared package, `research/audio/` probe, or app source was changed. Native runtime probes below did not start physical audio output. The Mac-only generated PCM probe and its output are retained under `artifacts/macos/`.

Environment: arm64 macOS **27.2 / 26B5091g**; Xcode **27.0 / 27A5252f**; Swift **6.4**, Swift 6 language mode; macOS **27.0 SDK**. `python3 scripts/bootstrap_skills.py --check` passed for all 29 locked skills. Local Swift and audio-fidelity skill guidance was read.

## Observed results

| Check | Result | Scope |
|---|---|---|
| Native consecutive PCM scheduling | PASS | 8,192 generated mono Float32 frames, 48 kHz, split at frame 4,001; offline-rendered output matched every input sample, maximum absolute error **0** |
| Ten native EQ centres | PASS | Each of 31/63/125/250/500/1k/2k/4k/8k/16k Hz separately boosted 6 dB, one-octave parametric band, 48 kHz mono; final half-second RMS gain error below **0.0000004 dB** |
| Native preamp | PASS | Requested −12 dB; measured **−11.999999999334596 dB** |
| Native frequency-response property | PASS | `AudioUnitGetPropertyInfo` property 52: status 0, 16,384 bytes; property 2203 (biquad coefficients): status 0, 400 bytes |
| Sample-ramp capability | NOT ESTABLISHED | All **51** parameters on `AVAudioUnitEQ(numberOfBands: 10)` reported `CanRamp == false`; setting a ramp duration cannot be presented as proven smoothing |
| Compressed-file gapless, priming/padding, mixed formats | NOT RUN | Consecutive generated PCM is a narrow scheduling proof |
| Physical audio, DAC, route changes, app integration | NOT RUN | Manual offline engine rendering does not exercise a device |
| Authenticated Plex streaming/common streamed DSP | NOT RUN | New SDK mechanisms below are candidates, not support claims |

The EQ result proves native filters and preamp process samples. It does not complete presets, persistence, per-output profiles, live smoothing, clipping/headroom, response-curve accuracy, or streaming parity. The buffer boundary result does not close A04 or S01 for compressed files or streams.

## Verified SDK mechanisms and limitations

Header paths below are relative to `/Applications/Xcode-beta 2.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX27.0.sdk/System/Library/Frameworks/`.

- **HLS to decoded PCM is new in SDK 27:** `AVFoundation.framework/Versions/A/Headers/AVPlayerItemSampleBufferOutput.h:64–84` documents pulling PCM from the current item; line 84 restricts current support to **HLS**. Bound lookahead and synchronize with the item's timebase. Lines 52–60 warn that actual PCM representation may differ from the requested format and explicitly mention AVAudioEngine conversion. Handle seek sequence restarts (28–34), skip zero-sample markers (78–79), and verify inherited `suppressesPlayerRendering` to prevent duplicate output (`AVPlayerItemOutput.h:95–104`). This cannot silently replace original progressive Plex delivery with a server transcode.
- **Streaming audio taps are another SDK 27 candidate:** `AVAudioMix.h:62–66` introduces `AVAudioMixInputParametersTrackMixID = 0` and explicitly mentions an audio tap for streaming playback. Lines 100–103 and 152–155 direct clients to `MTAudioProcessingTapCreateWithPreferredFormat`; `MediaToolbox.framework/Versions/A/Headers/MTAudioProcessingTap.h:330–361` declares it. Inspect the actual prepared format. **Documentation discrepancy:** `AVPlayerItem.h:482` still requires matching asset track IDs; qualify mixed-track ID 0 rather than assuming either text establishes runtime behavior.
- **Progressive native parsing:** `AudioToolbox.framework/Versions/A/Headers/AudioFileStream.h:349–360` requires sequential bytes and a final zero-byte/null flush. `NotOptimized` (123–125) covers missing/late required packet tables; arbitrary tail-metadata M4A is not established. Seek offsets can be estimates (375–380) and require adding DataOffset (386–388). `AVFAudio.framework/Versions/A/Headers/AVAudioConverter.h:89–120` distinguishes temporary starvation, EOF and input exhaustion. Keep parsing/conversion/network work outside realtime callbacks.
- **File APIs do not establish streaming:** `AVAudioFile.h:15–54` describes file PCM reads and seeking, with no authenticated network-loading contract. SDK 27 beyond-EOF reads now fail with `kAudioFileEndOfFileError` (137–139). `AVAsset.h:485–506` separates `isReadable` from `isPlayable`; an AVURLAsset's URL support does not prove AVAssetReader extraction on that transport.
- **Scheduling and callbacks:** `AVAudioPlayerNode.h:84–100` permits adjacent scheduling and assumes buffer sample rates match the node. Nil scheduling follows the previous segment (118–122). `stop` unschedules and resets the timeline (110–111); completion can also occur on stop. Reject callbacks by generation and occurrence, and never stop directly inside completion (145–146). Pre-schedule transitions; an item-ended callback is not gapless proof.
- **Actual EQ response:** `AudioToolbox.framework/Versions/A/Headers/AudioUnitProperties.h:706–717` exposes `kAudioUnitProperty_FrequencyResponse`; 2782–2792 exposes native biquad coefficients. Prefer measured/query-backed curves to assuming a textbook filter exactly matches Apple's implementation. The query's existence alone does not validate a UI curve.
- **SDK 27 replacements verified by compilation:** use `try engine.connectNode(_:to:format:)`, `try player.playAudio()`, `withAudioUnit`, and `withAUAudioUnit`; older `connect`, `play`, `audioUnit`, and `auAudioUnit` entrypoints now emit deprecation warnings. The first exploratory command produced these warnings and was corrected before the reported manual-render run.

## Probe commands

First executed `xcrun swift -swift-version 6 -` with the generated-signal harness on standard input, then retained and reran the identical source:

```sh
xcrun swift -swift-version 6 artifacts/macos/native-audio-probe.swift > artifacts/macos/native-audio-probe.txt 2>&1
```

[Probe source](../../artifacts/macos/native-audio-probe.swift) and [raw output](../../artifacts/macos/native-audio-probe.txt) are local artifacts; the run exited 0 without warnings. It built a mono 48 kHz player → ten-band native EQ → mixer graph in `.offline` manual-rendering mode, pulled at most 512 frames per render call, and bounded failed-render retries at 100. It compared the entire two-buffer signal; per-band tests rendered one second of 0.1-amplitude sine, compared the last 24,000 frames, and asserted gain error below 0.05 dB. Preamp tolerance was 0.01 dB. No fixture music, credentials, or physical audio were used.

The short native parameter/property probe can be reproduced independently:

```sh
xcrun swift -swift-version 6 - <<'SWIFT'
import AVFAudio
import AudioToolbox
let eq = AVAudioUnitEQ(numberOfBands: 10)
eq.withAudioUnit { unit in
    for property in [kAudioUnitProperty_FrequencyResponse, kAUNBandEQProperty_BiquadCoefficients] {
        var size: UInt32 = 0
        var writable: DarwinBoolean = false
        let status = AudioUnitGetPropertyInfo(unit, property, kAudioUnitScope_Global, 0, &size, &writable)
        print("property=\(property) status=\(status) bytes=\(size)")
    }
}
eq.withAUAudioUnit { unit in
    let parameters = unit.parameterTree?.allParameters ?? []
    print("parameters=\(parameters.count) rampable=\(parameters.count(where: { $0.flags.contains(.flag_CanRamp) }))")
}
SWIFT
```

Observed output: `property=52 status=0 bytes=16384`, `property=2203 status=0 bytes=400`, `parameters=51 rampable=0`.

## Initial shared-source review

Read-only findings were submitted to the shared owner while implementation remained active; these are static code-path findings, not runtime test results. File line numbers can move during integration.

| Finding | Concrete trigger and correction | Status at review |
|---|---|---|
| `AuthorizedMediaLoader.fill` computes a finite end before testing all-to-end | A request with nonzero offset, `requestedLength == Int.max`, and `requestsAllDataToEndOfResource == true` overflows and is rejected. The SDK instructs clients to disregard requestedLength in that mode. Branch before arithmetic. | Submitted; fix/retest pending |
| `AuthorizedMediaLoader.fetch` validates ranges independently | A media object replaced between chunks can yield mixed versions. Retain/check an entity validator and total across requests, including concurrent ranges; reconcile missing validators explicitly. | Submitted; fix/retest pending |
| `PlaybackController.resume` defers hardcoded autoplay | Restored queue → `resume()` → `pause()` in one MainActor turn schedules a task that later resets playback intent to true. Preserve latest user intent and guard/cancel deferred transport tasks; do not let delayed item-end work undo Pause. | Submitted; fix/retest pending |

## Decisive next probe

The shared audio/research owner should generate a token-free, throttled local HTTP progressive corpus and HLS fixture. Prove **first PCM before transfer completion** and bounded encoded/PCM memory. Exercise AudioFileStream for progressive candidates and SDK 27 sample-buffer output for HLS separately. Validate stall versus EOF, cancellation, seek/restarted sequence, player-output suppression and timestamp continuity, then feed those adapters and local media through one DSP policy. Add malformed ranges, entity changes, 401/403 and cross-origin redirect credential containment before real Plex verification. Qualify smoothing with captured rapid changes; native parameter ramp flags currently provide no such guarantee.

This Mac review adds evidence and current SDK research; the iOS shared owners retain all package implementation and research/audio ownership. Full EQ, broad codecs, direct streaming, smart/manual fades, true gapless, offline and physical release gates remain open.
