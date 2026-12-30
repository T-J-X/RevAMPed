---
name: revamped-spatial-audio
description: Evaluate Dolby Atmos, DD+ JOC, Apple spatial audio and head tracking, output profiles, Basic and Full EQ, multichannel DSP or device changes in RevAMPed. Use when connecting render policy to the Apple hosts or testing every-sample fidelity.
---

# Spatial audio, output profiles and EQ

Follow [audio fidelity](../revamped-audio-fidelity/SKILL.md) and the [architecture](../../../docs/ARCHITECTURE.md). Keep one playback controller and one managed asset. Never request a second stream, access head-motion sensors, activate hardware or change an output for a test without authorization.

## Keep the evidence separate

1. Inspect the selected audio track. Check [format descriptions](https://developer.apple.com/documentation/coremedia/cmaudioformatdescriptiongetformatlist(_:sizeout:)) with valid list sizes. Dolby documents `ec+3` for the DD+ JOC format list. Plain `ec-3`, a channel count, an artwork badge and untrusted metadata cannot establish Atmos. [HLS](https://developer.apple.com/streaming/hls-authoring-specification-for-apple-devices.html) has separate rendition signaling. Keep ambiguous or changing selections unknown.
2. Check local decoding capability independently with [the richest decodable format](https://developer.apple.com/documentation/coremedia/cmaudioformatdescriptiongetrichestdecodableformat(_:)). A base-layer decode can discard object information. Do not call stereo conversion Dolby Atmos or claim bitstream passthrough.
3. Keep the original compressed item available to the system renderer when preserving immersive content. Bypass custom PCM processing and taps on that path. Clear obsolete meter data, explain the bypass, retain the saved EQ profile and reapply it only on an eligible path.
4. Separate [allowed source layouts](https://developer.apple.com/documentation/avfoundation/avplayeritem/allowedaudiospatializationformats) from [observed rendering](https://developer.apple.com/documentation/avfaudio/avaudiosession/renderingmode-swift.property). Use system defaults unless the listener opts in. Avoid a second spatializer on binaural recordings. Leave [fixed or head-tracked playback](https://support.apple.com/guide/airpods/dev00eb7e0a3/web) to the listener and OS. A route preference does not prove tracking.
5. Attribute a live rendering observation only to the active, unmuted, eligible item and current route generation. Recheck on route or item changes and clear stale claims on pause, disconnect, interruption, fallback or ambiguity. Keep system CarPlay controls system-owned.

## Verify the PCM path

Compare Basic and Full against a single normalized ten-band curve. Preserve offsets within each zone and dormant bands at or above Nyquist. Test asymmetric clipping limits, fractional gains, output changes during a drag, rapid preset changes, unavailable routes, and profile isolation. An unidentified endpoint cannot inherit a named device assignment. Per-output profiles do not establish synchronized multiroom playback.

Run the root portable Swift tests for `EqualizerTests`, `EqualizerProfileTests` and `VisualizationMeterTests` using [the pinned toolchain](../../../docs/TOOLCHAIN_BASELINE.md). Compare each sample across different callback sizes, including ramp ends and authored zeros. Check byte-exact dry bypass, headroom, overload reports, per-channel order and reset after discontinuity. Keep allocation and persistence outside the render callback. Verify native UI with keyboard, VoiceOver, Dynamic Type and reduced transparency separately.

## Gate a native claim

In the cloud use synthetic data only. As a separate acceptance step on explicitly authorized Apple hardware, compare a licensed immersive test asset and a stereo control. Capture only sanitized format facts, preference, active mode, system route class, output observation, and transition outcome. Test speaker, supported headphones, AirPlay and [CarPlay](https://professionalsupport.dolby.com/s/article/Dolby-Atmos-for-Cars-CarPlay-Support-and-iOS-Applications-Developer-Guide) separately. Confirm capability loss and fallback, Bluetooth reconnection and skip during a pending asset load. No hardware evidence means no native renderer or head-tracking claim.
