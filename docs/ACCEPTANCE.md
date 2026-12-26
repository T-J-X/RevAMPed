# RevAMPed — Acceptance and evidence contract

This document turns the product ambition into checkable release gates for **two native apps**, not into a claim that they have been built. Read alongside [DESIGN_DIRECTION.md](DESIGN_DIRECTION.md) and the shared architecture/protocol contracts.

**Release-one commitments:** iOS 27.2; macOS 27.2; expressive Prism Pulse visual identity; full native Liquid Glass; direct Plex server streaming; the widest practical mainstream and long-tail non-DRM music-format coverage; **true gapless playback and smart fades/crossfades; full 10-band EQ; automatic Wi-Fi caching; Original/MAX plus selectable lower download codec/bitrate profiles**; robust playlists; ratings; honest quality reporting; current-as-available artist artwork; offline downloads in a beautiful dedicated **Offline Library**; and CarPlay on iOS. Downloads is a first-class destination in five-tab iOS navigation—Listen/Library/Playlists/Downloads/Search—and a top-level Mac sidebar destination. Features in this list cannot be silently deferred to make a build appear complete.

**Also mandatory in release one:** smart playlists; sleep timer; queue undo/history/save; lyrics and credits where available and permitted; private statistics/bookmarks; playlist import/export; nondestructive cleanup suggestions; Mac commands/search; Siri/App Intents and widgets; and beautiful native iOS Lock Screen playback.

The current complete [37-item user checklist](../prompts/FULL_FEATURE_CHECKLIST_FOR_BOTH_CHATS_2026-09-30.md), FE01–FE27 and unnumbered visualizer/personal-import/six-icon amendments are part of this same release gate. Qualify all20 materially different designs inside both players with artwork/Mood/custom/playlist palettes and exact completed Full HD/4K buffers; actual manual1–12second/Smart-intensity rendering; supported track and album ratings; normalization Off/Automatic/Track/Album; repeat-aware contiguous album timer stopping; complete durable queue history/Undo/restore/save; paired continuation; deep Siri; widgets/physical Lock Screen/Island/optional Mac capsule; and allthree casting protocols on both platforms. Baseline and amendment gates cannot substitute for each other.

Item37 also requires a genuinely feature-rich installable iPhone testing build, actual signing/device/bundle/build/entitlement/install/launch identity and concrete installation instructions, alongside the complete Mac counterpart. Simulator/ad-hoc compilation is separate evidence. Physical iOS27.2, locked/background audio, CarPlay provisioning/behavior and applicable external qualification stay explicit PASS/FAILED/NOT RUN/BLOCKED entries; release remains OPEN while required evidence is incomplete. Local testing delivery does not itself authorize publishing or developer-account changes.

The detailed transition, full-EQ, cache, quality-picker and settings requirements live in [SETTINGS_AND_PLAYBACK_SPEC.md](SETTINGS_AND_PLAYBACK_SPEC.md). The integrated essentials contract is [FEATURES_AND_OPTIONS.md](FEATURES_AND_OPTIONS.md), despite its legacy filename. Their **S-series and FE-series gates are mandatory additional release gates**, not optional examples or a later backlog. Include both sets alongside this document's base and LS-series gates in the same candidate evidence report without duplicating the full specifications here. Provider availability remains a truthful per-item state, not permission to fabricate lyrics/credits or omit required integrations.

## 1. Evidence and status rules

At prompt-pack preparation, no application implementation or runtime qualification is claimed here. The inspected toolchain is **Xcode 27.0 beta, build `27A5252f`**, Swift 6.4 and 27.0 SDKs. The arm64 host is already **macOS 27.2, build `26B5091g`**, enabling real Mac runtime testing; installed iOS simulator runtimes are 26.5/27.0, not 27.2. A 27.2 SDK/API surface is not verified as installed. See [TOOLCHAIN_BASELINE.md](TOOLCHAIN_BASELINE.md). The requested target, selected SDK and actual tested runtime must remain separate fields in every report.

| Status | Meaning |
|---|---|
| NOT RUN | A requirement exists; no qualifying execution evidence has been collected. Default status for these gates. |
| PASS | The exact scenario passed on the named build, hardware/runtime and data set with a retained artifact. |
| FAIL | The scenario was executed and did not satisfy the requirement. Include reproduction and owner. |
| BLOCKED | A concrete dependency prevents execution, such as entitlement, hardware, account access or unavailable SDK. |
| PARTIAL | A defined subset passed; the missing portion remains open. Never equivalent to release PASS. |
| NOT APPLICABLE | Valid only with a documented reason consistent with the agreed scope; not a mechanism to drop offline or CarPlay. |

Candidate performance/usability budgets below are **proposed goals, not observed measurements**. Calibrate on the user's hardware and representative library before locking them; retain the original baseline and explain changes. Correctness invariants are not relaxed merely because a performance budget was recalibrated.

Every evidence record includes:

- Gate ID, scenario, date/time and result; owner and linked defect if open.
- Git commit/worktree state; build configuration and bundle identity; selected developer directory, Xcode build, SDK and actual OS build.
- Physical hardware model, architecture, display/refresh mode and audio route where relevant. Label simulator runs explicitly.
- Fixture/library identity, account/server scope without secrets, Plex server version and observed capabilities.
- Network conditions, power/thermal state and relevant accessibility/appearance settings.
- Reproduction steps and retained artifacts: test result bundle, redacted trace, screenshot/video, decoded sample comparison, structured log or server-state capture.
- What was **not** established. For example: “source and PCM verified; physical Bluetooth output not proven lossless”.

Never fabricate measurements, mark a test passed because code compiles, record a mocked response as a live Plex result, or use a simulator screenshot as proof of physical glass rendering.

## 2. Test realms and fixture inventory

| Realm | Purpose | Boundary |
|---|---|---|
| Deterministic model tests | Queue/playlist operations, sync reconciliation, identities, ratings and download state machine | No claims about server compatibility or audible output |
| Protocol fixtures | Parse/error handling against redacted captured and deliberately malformed payloads | Must state fixture provenance and schema limits |
| Local test server/fault harness | Timeouts, range responses, interrupted downloads, version conflicts and auth expiry | Does not stand in for a live Plex integration pass |
| Dedicated Plex test library | Real API behaviour and read-after-write verification using disposable playlists/media | Avoid changing the user's valued playlists during destructive/fault testing |
| Physical iPhone | Actual background playback, interruptions, routes, glass, energy and touch/VoiceOver | A simulator is not a substitute |
| Host/target Mac | Actual windowing, keyboard, glass, Core Audio route and sleep/wake behaviour | Record the observed host/runtime; do not substitute SDK or requested version for it. |
| CarPlay simulator | Template structure and supported command flows during development | Not entitlement/provisioning, vehicle audio or physical lifecycle evidence |
| Provisioned physical CarPlay path | Real connection, command, audio-focus and phone-background behaviour | Missing capability/hardware is BLOCKED, not PASS |

Maintain legally usable fixture media with a hash, expected container/codec, channel layout, sample rate, bit depth where meaningful, duration, embedded metadata and expected decode outcome. Include:

- MP3 CBR/VBR; AAC in the actually supported containers; FLAC; ALAC; PCM WAV and AIFF.
- Vorbis and Opus, plus a broad long-tail research/qualification corpus including WavPack, APE, Musepack, WMA/ASF and DSD/DSF/DFF, with music-relevant variants from the codec audit. Actively qualify them even if absent from the user's current library; record actual local/streaming support, selected fallback and remaining gaps—not unverified native-support promises.
- Every format actually present in the user's inspected music library, prioritised by usage. Discovery must identify unsupported items before declaring that library supported. Current ownership determines early priority, not the maximum coverage scope.
- 16/24-bit and 44.1/48/88.2/96/192 kHz files where the decoder claims support; mono/stereo and other claimed channel layouts. File support does not imply hardware output at that rate/layout.
- Accurate-duration and VBR-seeking cases; track pairs from a known gapless album; silence and impulse fixtures; long tracks; multi-disc metadata; non-ASCII/RTL text; missing/corrupt artwork; truncated/invalid media and metadata.
- Duplicate songs in a playlist, two editions of the same album, same-named artists, missing library items, empty metadata fields, extremely long names and mixed-quality albums.

Use at least one small library for understandable assertions and one production-like large library. A **candidate stress fixture** is 100,000 tracks, 10,000 albums and a 10,000-entry playlist; adjust only after the actual library is characterised, and record the largest tested size. No demo-only hardcoded catalog is eligible for release evidence.

## 3. Foundation, identity and integration gates

| ID | Scenario / requirement | Pass condition and evidence |
|---|---|---|
| F01 | Reproducible builds for both apps | Clean checkout builds with documented commands and required dependencies; record real SDK/runtime. No unexplained warnings in owned code; signing-sensitive checks report their actual status. |
| F02 | 27.2 qualification | Both requested targets build with the recorded compatible SDK and run on named 27.2 runtime/hardware. SDK-specific symbols are verified in the active SDK; a 27.2 runtime does not prove availability of a presumed 27.2 SDK API. Mac runtime testing can use the current host; unavailable iOS 27.2 infrastructure remains BLOCKED. Earlier-runtime evidence is interim only. |
| F03 | Sign in, cancel, expire, revoke and reconnect | Supported observed Plex authentication flow; cancellation is recoverable; secrets remain in intended secure storage; expired credentials produce a useful reconnect path rather than an empty library. |
| F04 | Server/library selection | Reachable/unreachable/unauthorised/empty/no-music cases remain distinct; selected account/server/library identity persists correctly and scopes every cached object and write. |
| F05 | Account boundary | Switching/signing out cannot show another account's queue, ratings, artwork or private downloads through stale state. Sign-out/download retention policy is explicit and tested, including pending edits. |
| F06 | Protocol capability discovery | Claimed playback, download, rating and playlist operations have live evidence against the user's server version or explicit unsupported/fallback outcomes. No guessing based only on Plexamp behaviour. |
| F07 | Privacy and diagnostics | Tokens, signed media URLs and sensitive headers are redacted from logs, crash output, fixtures and exported diagnostics; art/metadata requests do not leak credentials to unrelated hosts. |
| F08 | Untrusted content | Malformed metadata/images/media, path-like names, oversized responses and malicious redirects fail safely; imported/downloaded paths cannot escape app-owned storage; no UI hang or uncontrolled resource growth. |
| F09 | Dependency provenance | Each added decoder/network/artwork dependency has recorded version, source, licence/notice obligations and reason for use. No unknown competitor binaries or copied proprietary internals. |

## 4. Library, artwork and ratings gates

| ID | Scenario / requirement | Pass condition and evidence |
|---|---|---|
| L01 | Browse and refresh | Artists/albums/tracks/discs appear from real metadata; refresh preserves current playback, selection and scroll position. Missing data has deliberate placeholders. |
| L02 | Search correctness | Result kinds are clear; stale requests cannot overwrite a newer query; offline coverage is disclosed; cancelled navigation does not clear the query unexpectedly. |
| L03 | Sorting/filtering | Locale-aware title/artist ordering and real metadata filters produce deterministic results; unknown quality/year remains distinguishable; display sorting does not mutate a playlist. |
| L04 | Large collection | The largest declared fixture is browsable and searchable without loading every decoded artwork image or rebuilding all rows on playback ticks. Retain memory/SwiftUI traces. |
| L05 | Artwork refresh | Validated cached art appears promptly, stale art can refresh, failed refresh retains useful cached data, wrong-identity matches are rejected and user-pinned choices survive refresh/relaunch. |
| L06 | Portrait truth | Every non-user image has a known allowed source and matching rationale; “last checked” reflects actual result; unavailable current portrait is a placeholder, not a fabricated photo. |
| L07 | Track and album rating round trip | Discover read/write permission and support separately for tracks and albums. For each supported kind, unrated, minimum, midpoint, maximum and all supported half-star values survive server read/write and relaunch without drift. Record raw-server-to-UI mapping; test clear separately from zero. Unsupported album operations have an explicit capability/fallback state, never guessed writes or silent feature deletion. |
| L08 | Offline/concurrent track and album rating | For each supported kind, local pending state survives termination; reconnect converges according to documented policy. Conflicts preserve scoped track/album identity and never quietly change another account or edition. Test denied/revoked permission and ambiguous write recovery separately. |
| L09 | Favourite contract | If both favourite and rating exist, their mapping/storage is explicit and round-trips; toggling one cannot silently destroy the other's distinct value. |

## 5. Playlist correctness is a release gate

Test the model and protocol adapter independently, then test them together against disposable server playlists. Stable **playlist-entry occurrence identity** is required; a track ID is not unique when a playlist intentionally contains the same track twice.

### Required invariants

1. Adding `A, B, A` and reordering/removing one occurrence preserves exactly the intended occurrence and order.
2. Add/remove/move/rename changes only the declared playlist/account/server; playlist removal never deletes source media.
3. Retry after timeout does not blindly duplicate additions or reapply a move. Unknown server-write outcome is reconciled before replay.
4. Local optimistic state and confirmed remote state are separate; “Saved to Plex” is only shown after the defined acknowledgement/readback succeeds.
5. A persisted pending edit survives process termination, restart, offline periods and credential renewal without being lost or applied to a different identity.
6. Concurrent edits are either safely reconciled from known identities/revisions or surfaced as a recoverable conflict. No destructive whole-playlist replacement based on stale state.
7. Sorting/filtering a view cannot silently change canonical order; undo operates on the actual edit and its relevant base state.
8. Removing/reordering entries does not reset a currently playing occurrence unexpectedly or corrupt the independent queue snapshot.

| ID | Scenario / requirement | Pass condition and evidence |
|---|---|---|
| P01 | Create/rename/delete | Empty and populated playlists round-trip; naming validation is humane; deletion scope is explicit; disposable test data only for fault/destructive tests. |
| P02 | Batch add/duplicates | Add absent tracks, existing tracks and repeated tracks with each offered duplicate policy. Counts and actual occurrence list match exactly. |
| P03 | Stable reorder | Move first↔last, adjacent/non-adjacent, multi-select and duplicate occurrences; verify exact canonical order on app/server after relaunch. Include long lists and multi-disc input. |
| P04 | Search/sort while editing | Reorder is safely mapped or clearly unavailable in non-canonical views; remove targets the correct occurrence; selection stays attached to identity. |
| P05 | Undo/redo | Single and batch edits restore intended state; unavailable undo after external change is explained rather than corrupting a newer version. macOS menu/keyboard and iOS accessible paths work. |
| P06 | Offline persistence | Add/remove/move/rename while disconnected, terminate at several journal phases, restart, reconnect; each intended edit is applied at most once or remains visibly conflicted. |
| P07 | Unknown write outcome | Server applies a mutation then connection drops before response; retry/relaunch reconciliation preserves exact intended multiplicity and order. |
| P08 | Two-client conflict | Edit the same playlist from the phone/Mac/another Plex client; exercise insert-vs-insert, remove-vs-move and same-title duplicates. Preserve all recoverable user intent and show unresolved conflicts. |
| P09 | Partial failure | Batch includes unavailable/deleted/unwritable items; successful and failed subsets are accurate; retry does not duplicate the successful subset. |
| P10 | Property/model-based sequences | Seeded generated add/remove/move/undo/retry/reconnect sequences compare against a reference model; persist failing seeds; assert all invariants above, not merely implementation calls. |
| P11 | User task efficiency | Candidate target: from a visible track, add to a recent playlist within three deliberate taps/clicks; explain duplicate choice only when relevant. Test with an actual task recording, not a diagram. |
| P12 | Queue separation | Reordering/deleting a playlist during playback does not accidentally change queue occurrence identities or play the wrong next track. Any intentional live-link policy is documented and separately tested. |

## 6. Audio, queue and output-truth gates

### Capability ledger, not a codec marketing list

The objective is the widest practical non-DRM music coverage across both Plex streaming and offline playback, including mainstream and long-tail families. Each **codec + container + transport + playback engine** candidate gets an implementation-maintained ledger row with seek, gapless, interruption, offline, metadata and failure results. “FLAC supported” cannot conceal an untested HTTP/range or background path. Choose Apple decoding first where it meets the requirement; selected open-source decoder/demux backends extend coverage through the same playback contract. Do not bundle duplicate native/third-party decoders merely to count dependencies, and do not treat a file-only engine as streaming-capable.

Coverage is not complete merely because every unknown format has an error screen. Retain the evaluation and implementation result for each prioritised family: native verified, selected open-source path verified, disclosed server conversion verified, or concrete unsupported/blocking reason with remaining work. Conversely, one passing local decode cannot justify “all codecs, all use cases”. Online/LAN/remote/relay connectivity, original/remux/transcode delivery, authenticated HTTP/range/segmented transport where used, offline cold start, seek, background, interruption and output-route behaviour must be accounted for separately.

| ID | Scenario / requirement | Pass condition and evidence |
|---|---|---|
| A01 | Decoder probe | Every claimed combination decodes the fixture, reports real properties and handles corrupt/truncated input safely. Lossless decoder output is compared with a trusted reference PCM under documented normalisation. |
| A02 | Stream decision | Direct play, permitted server transcode and unsupported outcomes follow actual capability/network policy; no endless retry loop or hidden quality downgrade. Capture selected stream facts. |
| A03 | Seek and duration | Seek near start/middle/end, rapidly scrub, seek across buffering/range boundaries and use VBR media. Position/duration remain within a defined measured tolerance; never replay stale decoded segments. |
| A04 | Gapless transition | Known continuous test pair plays without unintended inserted/dropped samples or artificial overlap/fade through the claimed path; capture/compare relevant PCM or physical output as appropriate. Test different-rate/format boundaries separately. Smart overlap is a separate required mode governed by the settings specification's S-series gates, not proof of gapless. |
| A05 | Queue semantics | Play now/next/append, repeat one/all, shuffle and return from shuffle obey the documented policy with duplicate occurrences and unavailable items. Saved playlist order remains unchanged. |
| A06 | Rapid commands | Rapid next/previous/play/pause/seek and simultaneous system/UI commands never yield two engines, stale Now Playing state or a wrong active item. |
| A07 | Background/lock screen | Physical iPhone plays through screen lock and app backgrounding; system media controls and metadata track the real state; permitted lifecycle restoration does not autoplay unexpectedly. |
| A08 | Interruption handling | Calls/Siri/other audio interruption begin/end, headphone unplug, route loss and audio-session reset pause/resume only according to platform/user intent; no surprise speaker playback. |
| A09 | Network continuity | LAN↔cellular, transient loss, server restart, buffering exhaustion and authentication expiry produce coherent state, bounded recovery and retained queue. Local downloads remain usable. |
| A10 | Source/delivery labels | FLAC→AAC transcode, original FLAC, ALAC, lossy input, mixed album and unknown metadata produce truthful badges and Audio Details. No “Lossless output” inferred from file extension. |
| A11 | Physical route matrix | Test built-in speaker, wired/USB DAC, Bluetooth headphones and AirPlay when available on each relevant platform. Record negotiated/observable facts and limits; untested routes remain explicit. |
| A12 | Route quality claims | Sample-rate conversion, local gain/EQ/normalisation and server transcode are reflected in the path. Bluetooth/unknown route is never claimed bit-perfect. Hardware bit-perfect claims require independent path evidence beyond a reported sample rate. |
| A13 | Mac lifecycle/output | Sleep/wake, audio device change/removal, external DAC reconnect and closing/reopening windows do not crash, duplicate engines or lose the queue. Defined background/quit policy is observed. |
| A14 | Playback endurance | Candidate: two-hour mixed-codec session with navigation, backgrounding, route changes and offline segments; no unhandled failure, accumulating engine instances or unexplained memory growth. Record all interruptions as expected/unexpected. |
| A15 | Direct Plex server streaming | Start an undownloaded track from authorised Plex media delivery on LAN and available remote paths; output begins before full-file download on supported streaming paths, memory/disk buffering is bounded, auth/ranges/redirects work and no server-local file path is used as a client URL. A local-file-only engine or finished download does not pass this gate. |
| A16 | Broad-format implementation audit | Mainstream and long-tail families in the fixture inventory have dated investigation, chosen engine/fallback and live decode/playback evidence or a concrete unresolved reason. Required formats cannot be dismissed solely because absent from today's library. Exact selected sources/configuration are reproducible; no unused duplicate library is required. |
| A17 | Streaming/offline use-case matrix | Every advertised format/path has online and local qualification where claimed, including cold start, seeks, format switches, gapless applicability, malformed input, background, interruptions and routes. A missing dimension stays PARTIAL/BLOCKED, not a blanket support badge. |
| A18 | Streaming/local asset continuity | Downloading a currently streaming track does not restart it unexpectedly, duplicate the queue or show a false quality switch. Subsequent local playback chooses the verified retained variant; expired URLs/network failure do not invalidate a complete authorised local asset contrary to the documented policy. |

A listening check matters but is not sufficient for sample-accurate or bit-perfect claims. Conversely, a unit-level PCM comparison does not prove the whole physical output path. Evidence must name the stage it proves.

For the required smart-transition modes, the S-series evidence must show album-preserving automatic gapless policy, suitable inter-track fades/overlap, user overrides, analysis-unavailable fallback and truthful DSP disclosure. “Plexamp or better” is an experience objective to assess against repeatable authorised examples, not a parity claim inferred from a setting label.

The required full-EQ S-series evidence covers 10-band processing, preamp, actual response-curve behaviour, factory/custom presets, per-output preferences, bypass, clipping/headroom, safely smoothed live changes and consistent streaming/downloaded playback. A rendered equaliser UI alone cannot pass these processing and accessibility gates; enabling it must update Audio Details honestly.

### Native iOS Lock Screen playback — required

| ID | Scenario / requirement | Pass condition and evidence |
|---|---|---|
| LS01 | Current artwork and metadata | On a physical iPhone, stream and play downloaded tracks through lock/unlock and rapid skips. Correct high-resolution cover/title/artist/album follow the active occurrence; late artwork responses cannot restore the previous cover. Offline cold launch uses retained art or an intentional fallback. Exercise expanded native artwork where the tested OS/user setting supports it without claiming forced custom layout. |
| LS02 | Coherent system controls | Physical Lock Screen, Control Center, headset/route commands and in-app state agree on elapsed time, duration, rate, seekability and play/pause/skip. Test seeking, backgrounding, calls/Siri, route disconnect and app lifecycle; no duplicate engine, stale transport command or unwanted speaker playback. |
| LS03 | Native appearance and accessibility | Record actual light/dark/tint/system presentation on the physical runtime, long metadata and VoiceOver operation. Art remains recognisable and controls have correct semantic state. RevAMPed supplies native Now Playing inputs, not an unsupported custom glass Lock Screen or a competing duplicate-transport Live Activity; simulator-only images do not pass this gate. |

## 7. Offline Library and download gates — first release

The Downloads destination is an artwork-rich listening library with album/artist/playlist/track browsing, local search, meaningful sorting/filtering, pins/favourites, ready/partial states and quality-aware storage. Its separate transfer tray is operational support, not the main interface. Hold this destination to the same light/dark, full-glass, accessibility and visual-identity gates as the streaming library.

The settings specification's S-series gates additionally verify automatic Wi-Fi caching remains bounded/evictable and separate from protected downloads, and that Original/MAX plus server-supported lower codec/bitrate choices are real, explicit and do not silently replace existing assets. An ordinary streaming buffer or a static quality menu cannot satisfy those requirements.

| ID | Scenario / requirement | Pass condition and evidence |
|---|---|---|
| O01 | Complete then airplane mode | Download track/album/playlist, verify integrity/playability, terminate and relaunch offline; playback works from the protected local asset without contacting the server. |
| O02 | Truthful state machine | Queued/downloading/verifying/downloaded/paused/failed states reflect actual durable state; partial files never appear as ready; progress does not reset deceptively. |
| O03 | Resume/range correctness | Interrupt transfers; test valid/invalid range responses, changed validators/content, expired URL and server ignoring Range. Resume safely or restart explicitly; never concatenate incompatible bytes. |
| O04 | iOS background lifecycle | Supported background transfer completion and relaunch callbacks reconcile correctly. OS suspension/force-quit limitations are represented honestly; no promise that arbitrary work continues indefinitely. |
| O05 | Storage safety | Full disk, low space, quota reduction, cancel and crash during finalisation leave consistent metadata/files. Eviction removes disposable cache before explicit downloads according to policy. |
| O06 | Membership policy | Add/remove/reorder downloaded playlist entries elsewhere; show the documented snapshot/update policy, missing items and cellular implications without silent destructive changes. |
| O07 | Pinning/reference counts | A track downloaded through two playlists or an album remains available until its final explicit retention reason is removed. Removing one playlist download does not break another. |
| O08 | Partial playlist | Unavailable/failed items do not make the entire list falsely “Downloaded”; ready count and retry actions are accurate; available tracks play in canonical order. |
| O09 | Corruption and migration | Tamper/truncate a local file and migrate a prior cache/database version; detect bad assets, recover safely and never pretend corrupt bytes are playable. |
| O10 | Network/power policy | Wi-Fi-only and user pause/cancel are honoured; reconnect scheduling is bounded; low-power/thermal constraints do not remove completed downloads or stop valid playback. |
| O11 | Account/credential policy | Document and test locked-device access, sign-out, token expiry, server permission change and account switching. Local availability follows the intended personal-access contract, never accidental stale authorisation. |
| O12 | Local-only UI | Downloaded filter, empty state, storage display and Now Playing badges agree with actual playable local assets; remote-only cached metadata is not confused with a download. |
| O13 | First-class Offline Library | iOS has native Listen/Library/Playlists/Downloads/Search destinations; Mac has top-level Downloads. One destination selection opens downloaded music, not Settings or a transfer-history page. Both platforms provide album/artist/playlist/track browsing with appropriate grid/list modes. |
| O14 | Disconnected cold browsing | After process termination and device restart with Plex/network unavailable, cached album/artist/playlist art and metadata populate Downloads; local search, grouping, sorting, pins/favourites and selection work. A refresh failure cannot replace usable content with an error wall. |
| O15 | Local quality and readiness filters | Original versus converted download, actual local codec/quality, Ready to play versus partial and meaningful size/recency filters agree with durable asset facts. FLAC source→AAC download is not classified as a lossless local file. Ready counts distinguish complete collections from partial members. |
| O16 | Transfer/library separation | Pause/fail/retry/cancel several transfers while browsing and playing completed music. Transfer tray and detailed job view remain truthful; completed jobs become library content; failures do not block existing offline listening. |
| O17 | Batch removal and honest storage | Multi-select downloaded albums/playlists/tracks, inspect actual reclaimable bytes and remove. Remote files/playlists/ratings are unchanged; shared/pinned assets remain until their last retention reason is removed. Unique bytes, overlapping membership, quality variants and streaming cache are not double-counted. |
| O18 | Downloaded snapshot/live distinction | Rename/edit/delete a remote playlist after download; local snapshot, updated-live status, ready/partial counts and Keep updated policy remain understandable and correct. Local-only removal does not mutate Plex; failed updates do not destroy the last retained playable copy. |

### Required end-to-end walkthroughs

**W1 — Stream now, keep for later:** From the online Library, play a previously undownloaded album through the selected Plex server; verify actual streaming and quality details (A10/A15). Start an original or supported converted download while listening; open Downloads immediately and see ready/partial status with a compact transfer tray, without a playback restart (A18/O13/O16). After verification completes, terminate, disable connectivity and cold-launch; locate the album using cached artwork and local search, then play and seek successfully (O01/O14/O15). Run on both apps and record the actual media path.

**W2 — Offline playlist you can trust:** Download a playlist containing duplicates and two intentionally unavailable items. Confirm ordered playable occurrences, “18 of 20 ready”-style truthful counts, and a named local snapshot. Change the live playlist from the other client, then reconnect; inspect the update without silently losing local music or fetching on a disallowed network. Re-enter airplane mode and play available items, including in the qualified CarPlay path (P02/P06/O06/O08/O18/C05).

**W3 — Beautiful local collection, sensible space:** Cold-launch offline with multiple albums/artists, a converted quality variant, overlapping downloaded playlists, a pinned album and favourites. Switch grid/list, search, sort by artist/recent/size, filter ready/local quality, and open Audio Details. Batch-remove one playlist plus an album and verify preserved shared/pinned files, honest reclaimed space and unchanged Plex source data after reconnection. Repeat light/dark and accessibility settings; the UI must remain recognisably the premium Prism design (O07/O13–O17/V01–V15).

## 8. CarPlay gates — first release, iOS only

| ID | Scenario / requirement | Pass condition and evidence |
|---|---|---|
| C01 | Capability/provisioning | Correct audio-app entitlement, signing and allowed templates verified on the real build. If approval/provisioning is unavailable, mark BLOCKED and identify the exact dependency; do not claim a personal project bypasses it. |
| C02 | Supported navigation | Recent listening, playlists, favourites/downloads and Now Playing fit current platform template limits; no custom distracting glass/animation layer or editing flow. Simulator structure evidence is labelled as such. |
| C03 | Shared authority | Vehicle controls, phone controls, lock screen and headset commands operate one queue/engine and agree on current item, playing state and elapsed time. |
| C04 | Physical connection lifecycle | Connect/disconnect/reconnect while idle and playing, with phone locked/backgrounded; no duplicated queue, audio-session deadlock or surprise autoplay. Retain real test-path details. |
| C05 | Offline journey | Start a downloaded playlist with the Plex server unreachable and connectivity disabled; browse and skip downloaded items without a sign-in/network dead end. |
| C06 | Audio focus | Navigation prompts, voice interactions, calls and other audio interruptions respect platform behaviour and the user's previous play/pause intention. |
| C07 | Error recovery | Missing item, server timeout, expired token and partial playlist remain understandable through supported templates without requiring dangerous interaction. |

A completed CarPlay simulator flow can make C02 PARTIAL/PASS for its named structural subset. It cannot pass C01, C04 or physical audio-focus portions of C06. The release report must expose that distinction prominently.

## 9. Visual, motion and accessibility matrix

Run these checks on the main destinations, Now Playing, queue, playlist editing/smart rules/import-export, search, the rich Offline Library **and** its separate transfer/storage management, lyrics/credits, statistics/bookmarks, cleanup suggestions, settings, widgets/system entrypoints, sheets/popovers and error states. Native Lock Screen coverage additionally follows LS01–LS03. Include iPhone compact widths, actual supported orientations, narrow/wide Mac windows and more than one Mac window. Pairwise coverage may reduce redundant combinations, but every setting and every critical screen must be represented, and high-risk combinations below are mandatory.

| ID | Configuration / interaction | Required observation |
|---|---|---|
| V01 | Light / Dark / System | Each is deliberately composed; live switch updates all windows/sheets and cached palettes correctly; no unreadable intermediate frame or inverted-cover trick. |
| V02 | Bright/dark/saturated/monochrome/missing artwork | Text, glass controls, focus and quality states remain readable. Artwork-derived colour never overrides semantic status or forces a bad contrast pair. |
| V03 | Native/custom glass inventory | Glass belongs to functional chrome; nearby custom effects are intentionally grouped; no cell-by-cell blanket glass, ancestor-opacity flattening, inert interactive surfaces or nested sampling accidents. |
| V04 | Reduce Transparency + Increase Contrast | System material adapts; app content remains legible; no disappearance of control boundaries or colour-only status. Test with bright artwork in both appearances. |
| V05 | Reduce Motion, toggled live | Authored ambient loops stop, parallax/long travel/bounce are removed or substituted, glass transitions are non-spatial, and gestures remain usable. Playback is unaffected. |
| V06 | System glass appearance extremes supported by tested OS | Record actual setting names/values and test native/custom controls. No assumption that a remembered beta UI exists in the tested build. |
| V07 | Largest text/accessibility sizes and long strings | Controls expand/reflow, action labels and ratings remain reachable, player/queue do not occlude content, and critical text is not clipped. Test at the relevant platform settings, not an iOS-only assumption on Mac. |
| V08 | VoiceOver | Complete sign-in recovery, find/play/download music, rate, add/reorder/remove playlist entries, manage queue and navigate errors; labels/values/order/focus are correct and progress announcements are not excessive. |
| V09 | Keyboard / Full Keyboard Access / pointer | Core tasks work without touch or hover; visible focus survives animated navigation and window changes; text inputs own their keys; context menus are not the sole route. |
| V10 | Touch and target stability | iOS targets are appropriately sized (normally 44 × 44 points minimum); neighbouring actions do not overlap; controls remain targetable while related glass expands. Mac uses native control metrics. |
| V11 | RTL and localisation stress | Leading/trailing layout, numeric metadata, multi-line labels and ordering remain coherent; no concatenated English-only status sentence breaks the layout. |
| V12 | Motion interruption | Repeated open/close, rapid tab changes, mid-drag cancellation and window resize do not snap from stale targets, trap input or leave detached glass; animations have one source per property. |
| V13 | Inactive/offscreen/background/low-power/thermal | Decorative animation ceases or degrades according to policy; no offscreen repeating artwork cost; audio remains independent. Retain trace evidence. |
| V14 | Real physical glass review | Capture physical iPhone and host Mac screenshots/video with settings recorded; verify refraction, contrast, hit testing and motion. Simulator snapshots are explicitly supplemental. |
| V15 | Expressive identity review | Prism ribbon, vivid controlled palette and native glass are recognisable in both modes; a neutral generic reskin is not accepted as the confirmed direction. Confirm through representative populated screens, not splash art alone. |

Use measured contrast targets for app-owned foreground/background pairs: normally at least 4.5:1 for body text and 3:1 for large text/essential non-text controls, with stronger treatment where needed. Evaluate changing artwork backdrops throughout transitions; a ratio against only one static gradient endpoint is insufficient. System-adaptive glass still requires visual and assistive-technology review.

### Mandatory high-risk combinations

- Dark mode + bright artwork + Increase Contrast + custom player glass.
- Light mode + saturated artwork + most transparent supported glass setting.
- Largest accessibility text + playlist duplicate/conflict sheet + VoiceOver.
- Reduce Motion toggled while the player ribbon and a glass transition are active.
- Mac narrow window + queue inspector + keyboard playlist multi-select.
- Disconnected cold launch + missing/corrupt artwork + Offline Library search/sort/quality filters + partly downloaded playlist playback.

## 10. Native Mac behaviour gates

| ID | Scenario / requirement | Pass condition and evidence |
|---|---|---|
| M01 | Multi-window | Open library/playlist/player windows; browsing/focus is window-local, playback is app-wide; closing one does not invalidate another window's model. |
| M02 | Menu/keyboard contract | Discoverable native commands have correct enabled state and focus routing; common edit/search/undo/selection bindings behave as expected and transport does not hijack typing. |
| M03 | Drag/drop | Drag one/many tracks to a playlist/queue, cancel and retry; insertion location/count is exact; duplicate policy and undo work; keyboard equivalent exists. |
| M04 | Resize/state restoration | Narrow↔wide, full screen, multiple displays and relaunch preserve usable navigation and preferences; no inaccessible inspector or permanent clipped controls. |
| M05 | Compact player | The required compact player reflects the shared queue/session, supports normal focus/accessibility and cannot create a second engine; its close behaviour is clear. |
| M06 | Platform polish | Proper window/titlebar/sidebar/material integration, pointer feedback, context menus and native control sizes; no oversized phone UI posing as a desktop app. |

## 11. Candidate performance and usability budgets

These are **unmeasured starting targets** for a representative physical iPhone and the user's Mac, using an optimised build, known library size, warm/cold cache definition and recorded power/network conditions. Benchmark harnesses must record distributions, not only one best run. If a target is unrealistic on the actual hardware or Plex server, revise it transparently after measurement rather than inventing a pass.

| Metric | Candidate target | Measurement conditions |
|---|---|---|
| Local control feedback | p95 ≤ 100 ms from input to visible acknowledgement | Does not include server acknowledgement or audio-buffer latency; 30+ samples per core action |
| Cached search results | p95 ≤ 200 ms after the app's documented query debounce | Production-like indexed catalog; exclude server response and report it separately |
| Warm cached screen navigation | p95 ≤ 250 ms to usable content | Known cache and library fixture; no fake loading delay |
| Cold usable shell/cached collection | p95 ≤ 2 s | Optimised build, target hardware, no debugger; measure signpost boundaries |
| Local playback start | p95 ≤ 500 ms from Play to audible/verified advancing output | Downloaded supported fixture, prepared route; report cold engine startup separately |
| LAN playback start | p95 ≤ 2 s | Named Plex server and stable LAN; separate direct-play/transcode, cold/warm and file format |
| UI fluidity | No app-attributable hang ≥ 250 ms in core journeys; candidate animation hitch ratio < 1% | Instruments on hardware; use actual display cadence, not an assumed constant 120 Hz |
| Playlist manipulation | Local edit feedback within control budget at 10,000 entries | Network sync timed separately; exact order correctness is non-negotiable |
| Artwork/metadata memory | Bounded cache; no sustained growth after repeated navigation/eviction cycles | Choose byte/count ceilings from device baseline; report peak/steady-state, not an invented universal MB limit |
| Ambient-motion energy | Candidate ≤ 10% incremental app energy over static player baseline | Paired 30-minute physical-device runs, same audio/network/brightness; use supported energy metrics, report uncertainty |
| Inactive decorative work | No continuing app-authored animation update loop when inactive/offscreen | Trace/runnable-work evidence; OS/system rendering is distinguished from app updates |
| Stability | No crash or data loss in defined two-hour mixed-use endurance scenario | Not a claim of fleet crash-free rate from one personal test session |

At 60 Hz a frame interval is about 16.67 ms; at 120 Hz about 8.33 ms. These are explanatory budgets, not evidence that the device is always refreshing at either rate. Use Time Profiler, SwiftUI/Hangs/Animation Hitches instruments when supported, and carefully scoped signposts. A physical Mac is valid hardware evidence; iOS Simulator GPU/SwiftUI behaviour is not physical iPhone evidence.

Record a baseline before optimisation. Fix measured blocking work, excessive invalidation or costly decoding before speculative rendering rewrites. Audio position updates must not invalidate the entire library; row IDs must remain stable across rename/reorder/rating changes; artwork decoding/filtering must not run inside per-frame closures.

## 12. Release report and decision

The implementation team maintains one report per candidate with:

1. Exact build/SDK/runtime/hardware identity for **each** app.
2. Feature scope fulfilled and explicit gaps; direct Plex streaming, true gapless/smart fades, full EQ, Wi-Fi caching, download-quality choices, the dedicated Offline Library, native Lock Screen playback, CarPlay and every confirmed integrated essential are always named.
3. Gate table with PASS/FAIL/BLOCKED/PARTIAL counts **and links**, including this document's LS-series, the mandatory S-series from [SETTINGS_AND_PLAYBACK_SPEC.md](SETTINGS_AND_PLAYBACK_SPEC.md) and mandatory FE-series from [FEATURES_AND_OPTIONS.md](FEATURES_AND_OPTIONS.md), not a green overall badge hiding missing physical tests or deferred essentials.
4. Mainstream and long-tail codec/container/transport/route coverage, actual selected native/open-source backends, unsupported/fallback list and the cross-use-case gaps; not only coverage of the owner's present files.
5. Data-integrity/model-test results, live Plex write/readback results and unresolved conflicts.
6. Physical screenshots/video for both appearances and the required accessibility combinations.
7. Measured latency, hitch, energy and endurance results compared with the agreed budgets.
8. Dependency/licence and redacted diagnostics review; backup/recovery instructions for personal use.
9. Remaining user-supplied infrastructure needs, if any, phrased concretely: a named account capability, target OS/device, CarPlay approval or physical test connection.

**Release-ready** requires no open data-loss, privacy, playback-authority or inaccessible-core-flow defects, plus actual completion of the agreed first-release gates. Where hardware or entitlement is missing, deliver the finished reviewable implementation and mark its qualification BLOCKED; do not rename that as release readiness or abandon the requirement.

The prompt pack itself can be complete while every app runtime gate is NOT RUN. Keep those two deliverables unmistakably separate.
