# RevAMPed — complete first-release finish plan

Prepared 2026-10-10 for Terry. This consolidates five completed parallel investigations into work that can be assigned and tested. The entire 37-item checklist, FE01–FE27, settings gates and unnumbered user amendments remain mandatory. This is a current-source completion plan, not a production-readiness claim or a reduced feature release.

Original iOS chat I `01a0e13b-72d6-7683-98fd-c9be0c4a8115` prepared the research and a concrete player correction. Central orchestration chat O `01a0f0e5-44c5-7953-9b68-1610e5eebf40` retains the queue, production assignments and sole build/app/simulator/audio driver. Native chat/computer tools are unavailable in I; coordination uses the authorized [mailbox](../../MACOS_COORDINATION.md). Missing tools and old timestamps do not establish another chat is idle. New local investigators used GPT-6.1 Sol / Ultra; Fast is unexposed.

## Current results to preserve

- Downloads now carries downloaded-only intent through ordinary and saved-playlist actions, restoration and queue persistence. The formerly proposed four-file correction is integrated; do not apply its old patch again.
- The exact mixed-policy duplicate cold-restore test passed in the integrated Store full suite. This is Store persistence proof; native model request-boundary and playback outcomes remain distinct.
- Saved downloaded playlist producers, stable occurrence identities, ready/partial projections and both native browsers now exist. The older missing-producer finding is superseded.
- The earlier Home verification-host, misleading PIN-message and stale-result corrections are present. Process-local verified enrollment is not a protected offline grant or live PMS success.
- Shared Store 299 declarations/467 invocations and Home 144 declarations/555 invocations have recorded integrated fixture PASS. Reuse those results; repeat only for changes, failures or an unresolved behavior they do not cover.
- Current Mac compilation is recorded PASS. Current iOS child compilation succeeded while its supervisor FAILED at the deadline; preserve both outcomes. Neither establishes current UI, live Plex or physical qualification.

## Five completed research reports

| Investigation | Completed output | Practical result |
| --- | --- | --- |
| Complete release contract | [All 37 essentials](release-audit.md) | Actual implementation/evidence/open-work crosswalk; sleep endpoint, durable session, statistics, bookmarks and smart/daily packets. |
| Native iPhone/iPad experience | [UI research](ios-ui.md) | Scrub identity race, Downloads read/refresh states, browsing-state retention, direct Favourites and missing Plex editor; verified installed SDK corrections and native/accessibility tasks. |
| Audio, Downloads and visualizers | [Audio research](audio-downloads.md) | Production continuous scheduler, cache/renditions, codec/EQ qualification, existing native model checks and integer-clock successor. |
| Plex Home and private offline access | [Plex research](plex-home.md) | Current corrected Home boundaries, verified download completion, ratings, protected offline vault/session and Mac Keychain migration constraints. |
| Actual test setup | [Validation research](validation.md) | Fresh available toolchain/runtime observations, current product boundaries and the shortest genuine isolated native tasks. |

The reports cite current official Apple/Plex/upstream sources where needed and distinguish source, compilation, fixtures, UI, live server and physical evidence. They did not change production or run native playback.

## Assignable implementation order

These are exact ownership requests, not new grants. One writer owns each shared module and every AppModel file. Freeze shared interfaces before platform consumers; serialize the overlapping Downloads/Favourites files. Each packet returns changed paths, one runnable task, actual checks and remaining scope—no new evidence framework is needed.

| Priority | Concrete work | Owned scope and dependency | Completion evidence |
| --- | --- | --- | --- |
| 1 | Player scrub target | Only private PlayerTimeline in `apps/ios/Features/PlayerViews.swift`; concrete correction already prepared, existing synchronous seek authority unchanged. | Source review/build, normal drag, track/profile change mid-drag, duplicate occurrences, late callbacks, VoiceOver and keyboard. |
| 2 | Downloads and Favourites journeys | Serialized `ListeningViews.swift`, `LibraryViews.swift`, `DownloadedPlaylistViews.swift`; `RootView.swift` only for a frozen direct route. Typed initial/error read state may require a separate AppModel contract. | Real initial/empty/loading/error/ready/partial read, refresh, retained search/sort/scroll, direct Favourites, person retirement and iPad/large-text/VO tasks. |
| 3 | Sleep endpoint and durable sessions | One PlaybackKit/Domain/Store owner: current controller/completion tests, QueueSnapshot/session persistence and queue-save inclusion; platform consumers after contract freeze. | Stop before Repeat One/Repeat All wrap or captured album pass; durable IDs/order/history/repeat/unshuffle state; no surprise autoplay. |
| 4 | Missing personal collection features | Separate ready packets from release audit: qualifying listened-time/privacy producer, existing bookmark CRUD consumers, shared smart/daily catalog, ratings core/native controls, reliable credits/edition/explicit facts, M3U, health and low-space previews. AppModel writes remain serial. | Genuine qualifying events and privacy/reset/export; bookmark version/seek; deterministic smart/day rules; same-person rating readback; duplicate-safe import/export; nondestructive advisory tasks. |
| 5 | Production listening pipeline | One shared audio owner: continuous preparation/two-source lease authority/scheduler over existing PCM and DSP primitives. Separate Store cache owner; Plex rendition capability first, then settings/platform adapters. | Captured continuous/overlap audio, album intent, real fade intensity, headroom, pause/seek/skip/route failures; verified codec/stream/offline/EQ tuples and each exposed rendition. |
| 6 | Plex and secure cold offline | Serial PlexClient owner: opaque complete Original delivery receipt; rating authorization; vault/session/revocation after explicit policy and stored-content header freeze. iOS facade then remote playlist consumer. Preserve bootstrap migration as a distinct packet. | Injected stale/partial/denied/ambiguous cases, genuine selected-person PMS/library, designated disposable mutations, native presence and disconnected cold restore. |
| 7 | Full native/platform parity | Finish all remaining checklist rows: Mac hearts/MediaPlayer/widget and smart UI, useful shared widget snapshots, Siri catalog/invocation, continuity/mixed sources/exact reuse, Island/Mac capsule, concrete Cast/DLNA providers, all six icon tasks and CarPlay. Preserve one playback authority. | Actual installed commands/snapshots, paired source/position/order, real receiver controls, native system lifecycle and physical route/head-unit evidence. |
| 8 | Current UI and release qualification | Sole runtime driver: existing current iOS private product and reviewed launcher; Mac assigned isolated fixture entry; current visualizer successor before renderer source application. | Actual populated/empty/failure light/dark/iPad/AX/keyboard tasks; all20 native designs/levels/resolutions/energy; signed physical27.2, Lock Screen, CarPlay, packaging and complete release gates. |

Priorities 1–2 can proceed independently of the large audio work after grants. Shared audio/cache/header research can proceed alongside native UI. Native runtime visits remain serial. No required item becomes optional because it needs an external capability or later dependency.

## First concrete correction

Prepared artifacts: [corrected scrub README](../../../artifacts/polish/ios-player-scrub-context-return-I-2026-10-10/README.md) and [actual corrected patch](../../../artifacts/polish/ios-player-scrub-context-return-I-2026-10-10/scrub-context.patch).

It captures library presentation plus occurrence UUID, retires only the Slider when those identities change, guards setters/begin/end before mutations and keeps the existing synchronous seek. It includes an adjustable/keyboard path that does not depend on editing callbacks. Normal playhead progress keeps the same control identity.

Current source SHA256: `27683519fd6e514c1ea0c4e1936fe56c6ea881fd6413ad597c2a8664ea722757`.
Corrected patch SHA256: `4e03b6fc60af59a558c2eb10f3291f211f2cb52d7b2e53a48c343b21a4dd63be`.
Corrected four leaves total62242 bytes; original plus return124058 bytes. Author static readback, forward/inverse and git apply check PASS. Independent actual corrected review PASS: the getter now reads current state on every call and checks captured/live context. The original four leaves and their FAILED P2 (body-time Boolean capture) remain preserved. Production application, compilation, native callback ordering/remount, UI/VoiceOver and physical checks are NOT RUN. Source drift requires regeneration, not blind application.

## Current execution blockers and external gates

Fresh successful discovery found Xcode27.0/27A5252f, Swift6.4, hostmacOS27.2 and available iOS26.5/27.0 runtimes. Exact iPhone18Pro `523617F4-0F62-4ABD-9A85-7D67D024E2B3` was Shutdown; no iOS27.2 runtime was established. Initial free space was88GiB internal/693GiB removable. Personal Music was not touched.

Read-only metadata subsequently stalled in host uninterruptible I/O. Known owned discovery PID11030 (session84191) and Python11532 (session85632), plus six recorded read sessions, were not proven settled. No app/build was run; this is a host/tool issue, not a product test failure. A later parent ps check found PID11030 and11532 absent. Polling sessions84191/85632 returned Unknown process id; prior reaping/stdout/whole-session receipts cannot be verified from that observation. The sole driver must refresh actual readiness before a new build or native run. Do not signal unknown processes or delete caches/media to hide it.

Live Home requires Terry's native system Keychain/user-presence action and private SecureField PIN entry after a coherent candidate is admitted. No token/PIN is requested in chat. Lyrics provider identity/rights, physical receivers/output and actual target devices remain distinct inputs. CarPlay needs the appropriate developer-account entitlement/provisioning as documented by [Apple](https://developer.apple.com/documentation/carplay/requesting-carplay-entitlements); source templates or simulator rendering do not supply it.

The next native task is deliberately small: current isolated iOS Library render, early real Finish and actual cleanup; then one Library action. The unchanged seed qualifies Device Library, not populated Plex Downloads. A genuine saved-download producer fixture is separate. Mac must first complete its assigned private entry; opening the ordinary app would access fixed live storage/Keychain. Expand testing for actual changes and remaining gates, not by rerunning already accepted suites.

## Delivery state

Research: COMPLETE. First player correction: corrected artifact independent static PASS, application NOT RUN. Production feature completion, current UI/live/physical acceptance and full release: OPEN/BLOCKED. Exact source ownership and runtime requests go through O's queue/mailbox. This document does not claim another sidebar chat received or accepted them, and does not infer a lease transfer from an old timestamp.
