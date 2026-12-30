# P04 independent boundary review

**C14b · 26 December 2026 · Freeze 59 · Linux x86-64 · PARTIAL**

The finite two-source clock preserved every tested sample, including silence at the join. It stopped on cancellation and respected the byte-drain and release ordering in the exercised cases. Freeze 59 lost one diagnostic when a canceled resolver returned late. **The revised code passed the separate B1 recheck below.** Native playback qualification remains open.

## Finding B1 · Late release failure

**FAILED on freeze 59.** Hold an incoming resolver beyond its preparation deadline, retire it, then let it return an unused managed reference with a throwing release callback. Wait for retirement. The byte drain finishes, the callback runs once, the acquisition records the failure, and the coordinator returns to empty with no recorded release failure. Ten independent repeats matched the first observation. The stale source never became playable.

In freeze 59, [PlaybackSourceResolutionPolicy.acquire](../../packages/PlaybackKit/Sources/PlaybackKit/PlaybackSourceResolutionPolicy.swift) closed the unused reference and then checked task cancellation. Cancellation won before [PlaybackSourceLifecycle](../../packages/PlaybackKit/Sources/PlaybackKit/PlaybackSourceAcquisition.swift) received the handle. The [coordinator](../../packages/PlaybackKit/Sources/PlaybackKit/PlaybackTransitionCoordinator.swift) looked for a failure on that lifetime. The test showed lost diagnostic visibility. It did not demonstrate a leaked reference or duplicate release.

## B1 recheck after freeze 59

**PASS for the revised Linux code.** The new `onReleaseFailure` callback records an error on the lifetime before the resolver reports cancellation. The original independent driver now observes the failure on both the acquisition and coordinator. A successful late release reports no failure. Both variants drain, release once and return the coordinator to empty. No stale source reaches playback.

Six additional cases exercised an expired ticket, a canceled task and both together, each with successful and throwing release. Every caller received `CancellationError`. Two further close requests left the callback count at one. Each lifetime admitted a replacement and released it normally. Ten repeat runs of both independent drivers matched the first results.

An isolated build compiled 21 Swift playback files and both C translation units again, reusing eight domain, PrismCore and crypto dependency objects. Both drivers matched the supplied object build. The revised prepared-boundary fixture passed all six synthetic lifetimes, including two delayed returns. The finite render and skip counts matched freeze 59 in both builds. The reviewer corrected two setup mistakes before these runs, copying Swift module directories recursively and restoring the isolated toolchain search path in the adapter script.

| Post-59 identity | SHA-256 |
| --- | --- |
| 29 selected source, header and fixture files | `3e6a964ff824895f8e7b14a248d91435eac8cd834b0f8a1f886458e4eb53b1d2` |
| PlaybackSourceResolutionPolicy.swift | `aecc9f0ca1c654e716e34b2d1f3eb64936c31fae728d5c103e2a5bcb75e27f84` |
| PlaybackSourceAcquisition.swift | `53ba57af869ae53e4edaa3c90e946ad0be17b07d062b75d42ca1baa30153a9e3` |
| PreparedBoundaryJourney.swift | `fb41f0422c8f2dc641e15c82873862cdf584e37162067b4b31fed318ce1f23b3` |
| Separate B1 receipt | `bb4ba6b8eaa0aa6bb3fb41a5ed8b276c65579f7dc8835274305919eb45d0ffff` |

The selected source digest covers a compact, key-sorted JSON object mapping repository-relative paths to SHA-256 content hashes. This recheck covers B1 and associated fixture regressions. The freeze 59 receipt below remains unchanged.

## What ran on freeze 59

| Evidence | Independent result |
| --- | --- |
| C build from freeze 59 | GCC 14.2 and Clang 21 agreed. Both passed the allocator checks, AddressSanitizer and UndefinedBehaviorSanitizer. The measured example mixed two 16,000-frame inputs with a 3,200-frame overlap into 28,800 stereo frames. |
| [Measurement probe](../../tests/NativeCore/MeasuredBoundary.c) and additional generated steps | 14 extra mono/stereo cases from 8 to 192 kHz, including 11.025 kHz. Whole and partitioned measurements matched. All seven decisions per case agreed for a quiet join, speech, unverified trim, late input, attack, overload and authored silence. |
| [Prepared boundary](../../tests/LinuxAdapters/PreparedBoundaryJourney.swift) | Four lifetimes covered verified, unverified, stale receipt and expired preparation. The verified one-second opening measured −6.0206 dBFS for both peak and RMS. A changed capture during inspection suppressed the old result. |
| [Finite render](../../tests/LinuxAdapters/FiniteRenderJourney.swift) | Two generated stereo PCM16 WAVs at 48 kHz, decoded with FFmpeg 7.1.5 through the managed local loader. All 16,404 samples matched. A 127-frame request consumed A's last frame and 126 frames of B. The split was 4,093, including 23 trailing and 17 leading silent frames. The complete run rendered 8,202 frames. The skip at 4,092 left the destination unchanged on a late call. Both runs resolved and released two acquisitions. |
| Independent Swift driver | 50 mono/stereo pairs at 8, 44.1, 48, 96 and 192 kHz, including distinct occurrences of one recording. All 413,310 frames matched. Requests included 1, 7, 127, 4,096 and 16,384 frames. Pausing froze the cursor. Undersized output and oversized requests made no writes. Cancellation at 0, 4,092, 4,093, 4,094 and 8,201 retired the pair before another read. |
| Lifetime faults | Gated borrowers tested normal drain, failed drain and failure after drain. An unconfirmed drain retained capacity and prohibited release. Three more close requests caused no repeated release. During adoption, B stayed live while A drained. A failed drain blocked more speculation. These tests use synthetic callbacks, without a real storage volume or account. |

## Reproduction and identity

The [lineage check](../../scripts/verify-decode-lineage.py) verified the pinned archive digest, four historical documents and nine distinct original files. The seven implementation rows include the independently reviewed replacement of the decoder test. One of the three readiness rows overlaps the seven. Three current files are byte-identical, five have disclosed revisions and the corrected test has five additional measurement lines. The original freeze manifest is absent.

```sh
python3 -B scripts/verify-decode-lineage.py --archive "$PRIVATE_SOURCE_ARCHIVE"
CC=gcc bash scripts/verify-native-core.sh
CC=clang bash scripts/verify-native-core.sh
python3 -B scripts/verify-apple-adapters.py --scratch-path "$PORTABLE_SWIFT_BUILD"
```

The last command runs the full adapter suite from an existing compatible Swift 6.4 build. This review selected only the two unmodified audio entries from that runner, twice. The fixture outputs matched each other and the prior cloud wave. Source comparisons covered PlaybackKit, PrismCore, native and Linux fixtures, three verification scripts and the dependency lock. All 87 scoped paths matched between the two freezes. All 13 linked objects were unchanged across the review.

| Identity | SHA-256 |
| --- | --- |
| Freeze 59, 448 files in the cloud runner's code scope | `d1860042be91d1719c54989cf1efebcdc67940424a485edf5f7d0ba6132d9d7c` |
| Freeze 58, 441 files, Swift 6.4.4 Debug libraries from wave `c73a5eca7622` | `7533fab892e8c045d47ca8cd5f7a109389e55bfbd68b22a3fd24d5a824a4adfa` |
| C14b aggregate receipt | `0c112bb0d933024cbdcc9db68d7fcaf84de5322bf64f6caf4c7406acad87e99b` |

Freeze 59 adds unrelated collection and store work. The Swift replay used freeze 58 libraries with freeze 59 fixture sources. The previous wave stayed PARTIAL because of separate [reference codec findings](CODECS.md). The first reviewer-only driver compilation failed on a shadowed function name and an optional integer comparison. Both were corrected in private scratch. The original October focused03 test compilation failed, focused04 stopped before compilation on a missing temporary directory and focused05 had no recorded closing result in the preserved queue.

## C33 · Live queue and ownership · 27 December 2026

The [manual session](../../packages/PlaybackKit/Sources/PlaybackKit/PCMManualSession.swift) checks the same two queue occurrences and live control generations on each command. It reserves the existing detached promotion once. At the split it adopts the incoming claim and starts the old source’s drain before publishing samples, the queue selection or the committed frame. The normal player remains on its existing output path.

- **C33b.** 69 synthetic cases passed three times. Pause covered frame 4,092, the exact split at 4,093 and frame 4,219 on B. Reselecting the same track, replacing a queue with an equal snapshot and changing the control epoch all invalidate the run.
- **C33c.** A cancelled close leaked one claim. An observer could admit a third source during adoption or discard the incoming reference after the clock advanced. The session now closes its exact claims before awaiting both independent joins. A failed drain keeps its capacity occupied.
- **C33d and C33e.** A rejected split once exposed a speculative frame. An older release error also survived a later successful run, and a duplicate attachment could discard the active one. After correction, 25 independent cases passed three times. The private C33e receipt has SHA-256 `8df426afb4749a0a5e643dd2bf06fde6c3de073b06203cb1430b9d361aa95d17`.

Use the same adapter command above to replay three [complete source journeys](../../packages/PlaybackKit/Tests/PlaybackKitTests/PCMNativePairTests.swift) and thirteen cancellation or observer cases. Expect two resolutions and two releases per case. A user skip at 4,092 must leave their selection intact with no completion on the old clock. A single pull that finishes both tracks must select B once. Inspect `manualPCM` and `manualSessionChecks` in the Linux receipt.

## Interrupting a claim transfer · C71

An observer paused the player as the outgoing source began retiring at frame 4,092. Earlier builds refused the pause but selected the second occurrence and published 126 frames from it. Changing the playback generation inside the same callback had the same effect.

- The [manual pull](../../packages/PlaybackKit/Sources/PlaybackKit/PCMManualSession.swift) now checks live controls again after ownership changes. A pause inside that transfer retires the pair. The caller keeps the original queue, clock position and output buffer. Normal pauses between pulls still resume on the same clock.
- A repeated retirement could change the old resolver context and block all later preparation despite both sources releasing. The [source owner](../../packages/PlaybackKit/Sources/PlaybackKit/PlaybackSourceAcquisition.swift) now joins the detached claim by its receipt. Resolver admission still requires a current context. An unconfirmed byte drain holds its slot and never releases the storage reference.
- The three new interruption cases preserved frame 4,092 without publishing a sample. Both duplicate-retirement cases advanced once at 4,093, consumed 126 frames of the second source, released each source once and permitted a fresh preparation. Independent synthetic tests repeated the pause, generation change and both repeated stops five times. They also distinguished a failed drain from a completed close.

The `finiteReceiptControls` stage mutates each field and removes individual rows. It also checks duplicate entries and reordered journeys. To replay it privately, run `python3 -B tests/verify-finite-receipt.py /path/to/wave/receipt.json` after a successful adapters stage. The focused run rejected 233 inconsistencies. Retain the earlier receipts under their original versions.

## Checking the opened original · C74

A correct library selection could still play the wrong file. The Store checked the original before handing off its path. Ordinary iOS and Mac queues then opened that path without the verified identity. Replacing one byte of a disposable WAV in that interval left the size unchanged. The old resolvers served the different bytes for device imports and saved Plex originals under both automatic and downloaded-only playback. Typed personal playlists already carried their proof.

Both Apple apps now pass the measured size and SHA-256 from the [Store lease](../../packages/LibraryStore/Sources/LibraryStore/LibraryStore.swift) into the [existing acquisition](../../packages/PlaybackKit/Sources/PlaybackKit/PlaybackSourceAcquisition.swift). The original loader verifies the descriptor it will read. A caller cannot replace the admitted identity with another digest. Keep the reference private and separate from profile access, retention rights and queue occurrence IDs.

- [iOS queue replay](../../tests/LinuxAdapters/QueueLifetime/Scenarios.swift) exercises two sources, two policies and intact or changed input. A sentinel pin measures one reference added and one released. All 314 queue checks passed after 16 pre-change failures.
- [Mac replay](../../apps/macos/Tests/PersonalIntegration/OriginalOpen.swift.fixture) includes typed device and saved originals as controls. The native asset endpoint is inert. Twelve cases exercise the real resolver and loader.
- [Incoming pair](../../packages/PlaybackKit/Tests/PlaybackKitTests/PCMNativePairTests.swift) changes one sign bit in the second original before opening. The first source keeps its 4,093 verified frames. The second has no window and cannot be promoted. Both drain and release once. The intact pair still produces 8,202 frames. The new receipt check rejects 248 inconsistent results including an invented split.

On Apple, repeat with a temporary fixture library and a controlled pause between grant and open. Confirm the failed occurrence delivers no audio, recovery preserves selection, and closing one window cannot retire another window’s current source. Also measure the time spent revalidating large files. This work does not enable the manual renderer for live output.

## Rapid scrubbing on a local original

A cancelled seek used to leave its waiting read counted until a blocked file queue caught up. With one real read held and three obsolete ranges queued, the next scrub failed with `tooManyRequests`. The [shared loader](../../packages/PlaybackKit/Sources/PlaybackKit/ManagedLocalMediaLoader.swift) now removes a waiting read under the admission lock. One serial worker owns the active read. It keeps that read counted until file access finishes, even after cancellation. Closing the descriptor stays behind the worker. The limit remains four live reads.

The [acquisition tests](../../packages/PlaybackKit/Tests/PlaybackKitTests/PlaybackSourceAcquisitionTests.swift) cover cancellation before entry, replacement while a genuine read is held and 16 more replacements with an active cancellation. Check the exact returned byte ranges, zero cancelled deliveries, rejection of a fifth live read and descriptor close after drain. These tests use a disposable, unencoded file.

On an authorized Mac, use a verified synthetic original and scrub rapidly across the same boundary while playing and paused. Check the final occurrence, requested frame, progress, audio and pin release. Repeat with a saved Plex original in a fixture library. Remove the selected output while the last request is pending, then restore it and reject obsolete callbacks. Repeat on phone and tablet, then verify CarPlay follows the phone queue. Record the actual device, OS, route, source hash, frame counts and failure state without account data.

## Remote controls and tail-first playback

The phone captures a command against the active session, output activation, queue revision, occurrence and playback intent. A later Play, Pause or Stop can supersede a pending transport command before either crosses onto the main actor. Repeated scrubs have their own revision so a subsequent Pause can preserve the selected time. A malformed seek must not invalidate a good seek. Stopping retires the old output identity and rate. A returning output may recover its stored EQ profile, but a pending assignment for the old session is stale.

The [adapter replay](../../tests/LinuxAdapters/TransportOrdering/Scenarios.swift) holds Play then Pause, Pause then Play, and Next then Stop. Deliver both callbacks in either order against the same visible state. Only the newest explicit choice may take effect. Also test a local action before callback delivery, route loss, a clock tick, a replacement queue, repeated seeks and returning to the same device. Require zero provider requests. Verify the real Lock Screen and Control Center separately.

The [authorized byte loader](../../packages/PlaybackKit/Sources/PlaybackKit/AuthorizedMediaLoader.swift) can receive a request for the last bytes before any header request. Interpret an all-to-end length as a sentinel. Anchor a finite request to its original offset, resume from the first unsent byte and stop at the declared or proven length. The [range fixtures](../../packages/PlaybackKit/Tests/PlaybackKitTests/AuthorizedMediaLoaderTests.swift) exercise offsets above 4 GiB without allocating a large file. Verify the exact requested spans, returned limits and validator continuity. A short 206 may require more requests. An empty reply, inconsistent total, backwards cursor or unprovable end must not count as success. Cancel between replies and check that no later bytes reach the player.

Keep this separate from the [late-index pipe evidence](CODECS.md#library-layouts-and-timing). The Apple loader needs a separately authorized range-capable original. No live Plex connection, AVFoundation request sequencing, offline eligibility or app-level decoder result follows from these checks.

## System rendering and cancellation

The [current player](../../packages/PlaybackKit/Sources/PlaybackKit/PlaybackController.swift) and incoming preparation inspect the asset already acquired for the occurrence. No new provider request or second decode engine is introduced by the policy. Distinguish three observations.

| Evidence | What it establishes |
| --- | --- |
| Core Audio stream and bounded format list | Source layout and any explicit Enhanced AC-3 JOC extension. A channel count, catalog tag or decoder preference alone is insufficient. |
| Richest decodable format | The available decoder representation. It can expose only the core even when an object extension is present. |
| Active system output | The current rendering mode on one eligible AirPlay or car route while the item is playing. A headphones preference cannot establish head tracking. |

Only confirmed ordinary mono and stereo pass through the existing EQ tap. Binaural, unknown, protected, multichannel and object-bearing items remain under system processing. A conflicting layout cannot turn off spatial effects by itself. System, Include stereo and Off use the host’s existing preferences domain. These controls do not authorize motion access, change the recording or convert a stereo mix into an object mix.

### Reproduce without a device

Run the [full cloud checks](README.md) and [Mac subset](MACOS.md). The mobile adapter requires 823 transport assertions, including 31 session checks and 31 remote command and output checks. It must reject stale generations and clear the active observation on mute, silence from a zero player volume, ambiguity, interruption and stop. A denied multichannel preference still permits ordinary playback. A reset during setup retires the attempt until an explicit retry. The Mac route replay requires 742 assertions. The separate Mac controls replay requires 48 tests with 21 named replacement and cancellation cases. These are synthetic host decisions with no speaker output.

A proposed Play must not cancel the current preparation. Pause, Toggle, a newer selection or a failed context check can supersede the proposal. A verified replacement retires the old task. A cancelled caller cannot kill a committed song, playlist or Next. Test the same queue with a new revision, a repeat-mode change, a restart crossing three seconds, two successive proposals and order-only Undo. On iOS a newer phone command cancels feedback from an older device-library CarPlay request. Preserve genuine library or session errors.

### Apple acceptance, still open

1. Build PlaybackKit and run PlaybackSpatialItemTests and PlaybackLookaheadTests with the existing generated PCM WAV. Confirm the original AVURLAsset identity, final read cancellation, absence of a mix on reserved paths and a fresh tap on the next ordinary item. Repeat over the actual authorized managed loader. Use no private material in shared receipts.
2. On Mac, repeat Play → Pause between selection and dispatch during a held read. Resume the original, switch output during preparation, try keyboard and system Next and cancel Shortcuts on each side of dispatch. Verify the first frame, release count and no spurious unavailable alert. Compare Basic and Full EQ, bypass status and restored settings on each output.
3. On phone and tablet repeat a reset, unplug, background Play, Bluetooth reconnect and a profile change. During a CarPlay request issue Pause on the phone. Check for no stale alert, then verify a genuine source loss still reports an actionable error. Check VoiceOver and accessible EQ processing state separately.
4. With an explicitly authorized immersive test asset and a stereo control, record only format facts, route class, reported mode and transition outcome. Test compatible headphones, stereo output, AirPlay and a qualified vehicle separately. Verify Fixed and Head Tracked choices in system controls. Follow [Apple’s rendering mode documentation](https://developer.apple.com/documentation/avfaudio/avaudiosession/renderingmode-swift.property) and the [spatial audio guide](../../.agents/skills/revamped-spatial-audio/SKILL.md). Absence of a verified output is an open gate.

## Native release limits

**NOT RUN.** The Linux adapters replace the AV asset and decoder. The manual clock has no output device. Freeze 59 has no ordinary controller call that selects the finite transport or commits a measured overlap. Its [decoder](../../packages/PlaybackKit/Sources/PlaybackKit/DecodedPCMSource.swift) requires an independently observed end of stream before marking a whole linear PCM window verified. Filling the 12-second head limit alone cannot establish that proof. Compressed timelines, long tracks, remote delivery, live route changes, callback lifetime, lock screen, CarPlay, hardware continuity and qualification of the later typed-source changes remain outside this review.
