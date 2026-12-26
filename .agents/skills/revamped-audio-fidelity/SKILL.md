---
name: revamped-audio-fidelity
description: Design and verify RevAMPed codec support, native or open-source playback backends, gapless audio, streaming and offline media, route handling, and truthful quality badges. Use when audio capability or fidelity is being implemented or claimed.
---

# RevAMPed audio fidelity

Read `docs/CODEC_DEPENDENCY_AUDIT.md`, `docs/SETTINGS_AND_PLAYBACK_SPEC.md`, the audio sections of `docs/ARCHITECTURE.md`, and the relevant acceptance rows. Do not turn a candidate dependency list into an assertion that every decoder is required or working.

## Prove the media path

Inventory authorized representative media by codec **and** container, bit depth/rate, channel layout, metadata, local versus HTTP transport, seekability, and encoder delay/padding. Probe actual native APIs on the target OS/device before adding a library. A filename or an SDK's existence does not establish decoder support.

The user's goal is broad mainstream and long-tail compatibility, not only today's library inventory. Use that inventory to prioritize, never to cap coverage. Build a codec/container matrix covering direct Plex streaming, verified offline playback, seek, metadata and gapless where applicable. Swift-facing wrappers around proven native or C/C++ implementations are appropriate; native Swift does not require rewriting compression algorithms.

Evaluate native playback first. Add a narrowly scoped open-source decoder/demuxer when it fills a demonstrated gap; do not hand-write codecs. A file-only engine may work for downloads but is not a streaming adapter. Account for byte-range support, partial reads, chained streams, EOF, malformed input, cancellation, and format switches.

Use an explicit decision: direct playback, supported remux, disclosed server transcode, or useful unsupported-state handling. Do not silently transcode and keep displaying direct-lossless status.

## Source acquisition and licensing

For each selected dependency record upstream URL, immutable ref, archive/file hash, exact enabled build features, transitive dependencies, licence texts/notices and supported architecture slices. Download into an isolated dependency staging directory and inspect build scripts before execution. Prefer minimal decoder builds; preserve notices. Personal use does not change a library's licence.

A top-level MIT wrapper can contain LGPL/GPL or otherwise different-licensed dependencies. Review the actual linked artifact and configuration. No blanket claim that all FFmpeg builds share one licence; no unreviewed GPL/nonfree flags or encoders merely to obtain playback.

## Quality facts stay separate

Represent four stages independently: source media; actual delivered stream; decode/DSP/resampling; observed output route and format. Each fact carries confidence or unknown status.

- “Lossless source” does not establish lossless transport or bit-perfect output.
- A Bluetooth/AirPlay route name does not establish negotiated codec fidelity.
- Source sample rate is not the hardware's output sample rate.
- Normalization, EQ, crossfade and sample-rate conversion are processing, even when subjectively desirable.
- Device-altering output policies on Mac are explicit user choices, not automatic side effects of selecting a high-resolution track.

## Playback invariants

One coordinator owns transport and queue per process. Phone, CarPlay, Mac windows, mini-player and remote commands must not spin up independent engines. Stale callbacks are rejected using playback generation/identity.

True gapless and smart/manual fades are both essential v1 features. Smart mode preserves intended contiguous album boundaries; overlap transitions require prepared sources, bounded analysis, sample scheduling and clipping/headroom tests. Crossfaded/DSP audio cannot carry a bit-perfect claim. Test transitions across real streams and verified downloads, not only two local PCM fixtures.

Full 10-band EQ is also essential: preamp, factory/custom presets, per-output profiles, live response curve, bypass, clipping/headroom controls and smoothed real-time parameter changes. Test sample-rate changes, profile switching, overlapping tracks, normalization interaction and stream/download parity without losing render-thread safety. Follow the settings spec for exact UI/DSP contracts.

Original is the highest download quality and preserves the authorized source representation. Lower profiles require verified server negotiation. Keep Wi-Fi opportunistic caching bounded and evictable, separate from explicit protected downloads; a cached lower-quality representation cannot satisfy an Original request. Default changes never silently replace existing files.

Never perform allocation, locks, logging, disk/network I/O, or actor hops in a real-time audio callback. Keep decoder/transport preparation outside the render path. Offscreen or locked-screen decorative animation must not compete with audio delivery.

## Verification

Capture known continuous audio across track boundaries to verify gapless; callbacks alone are insufficient. Verify seek position, pause/resume, rapid skip, interruptions, route changes/removal, background lock, corrupt media, slow network, and downloaded-file cold start. Record hardware, OS, route, file hash, pipeline configuration, measured result, and uncertainty.

Distinguish source download, successful build, codec probe, physical playback, and measured fidelity. Only the last two support corresponding playback/output claims.
