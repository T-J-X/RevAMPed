# RevAMPed v1 finish audit — 2026-10-10

Owner: `/root/finish_release_audit_20261010`; this report only. Root O `01a0f0e5-44c5-7953-9b68-1610e5eebf40` owns queue/source/runtime. No product/test/build/runtime/network/Keychain/Music changes. Sol/Ultra requested; host Fast unexposed.

**The complete first release is unfinished.** The smallest ready correction is the authoritative sleep-timer boundary. Durable queues, statistics, bookmark workflows, smart/daily collections, ratings, system surfaces and backup/health tools also need implementation. Other owners cover audio/Plex/UI/toolchain details.

## Authority and evidence boundary

The [37-item checklist](../../../prompts/FULL_FEATURE_CHECKLIST_FOR_BOTH_CHATS_2026-09-30.md), [FE01–FE27 contract](../../FEATURES_AND_OPTIONS.md), [settings S01–S19](../../SETTINGS_AND_PLAYBACK_SPEC.md), [acceptance](../../ACCEPTANCE.md), and latest [queue](../../POLISH_WORK_QUEUE.md) remain authoritative. All 37 are essential; earlier PARKED Plex and handover descriptions of absent features are historical. This audit does not close a whole release gate.

Source was inspected now. Compilation and fixture facts below come from the newest directly named September/October evidence, **not a new October 10 qualification**:

| Evidence | Best recorded result | Exact limit |
|---|---|---|
| Current Mac product | Queue October 3 09:57:56: full native `cb7020b6` PASS; independent product `7f0c` PASS. | Current source compilation/product membership. Installed UI, Dock pixels, playback, live Plex and signing were NOT RUN. |
| Current iOS product | Queue October 3 10:44:54: child xcodebuild exit 0 / BUILD SUCCEEDED; supervisor `b5cf6798` FAILED deadline. | Keep the supervisory FAILED result. Current product review/install/GUI/physical acceptance pending in that record. |
| Shared Store | [Full03 independent result](../handoffs/P05-DOWNLOADED-PLAYLIST-STORE-FULL03-ACTUAL-INDEPENDENT-REVIEW-2026-10-03.md): PASS 299 declarations / 467 invocations / 18 suites. | Bound package snapshot, synthetic WAV/native decode, persistence, retained bytes and Store flows. Does not prove app workflow, physical audio, arbitrary codecs or live Plex. |
| Plex Home | [Full-suite01 independent result](../handoffs/P01-VERIFIED-HOME-ENROLLMENT-FULL-SUITE01-ACTUAL-INDEPENDENT-REVIEW-2026-10-03.md): PASS 144 declarations / 555 invocations / 10 suites. | Injected auth/retirement boundaries. Protected Home/PMS401 live defect and secure offline cold launch remain unclosed. |
| Current testing delivery | [Latest feature/delivery reconciliation](../handoffs/P00-ETA-GATE-RECONCILIATION-2026-10-03.md). | Local fixture testing can proceed independently; no signed physical iPhone or finished full v1 is established. |

Current Mac inline visualizer/lyrics, AirPlay, saved-playlist producers/browser, named intents and device curation supersede older handover absence claims.

## Complete 37-item checklist and FE crosswalk

“Present” means inspected source, never runtime PASS. Every row retains native/live/physical gates; paths are repository-relative.

| # / essential | FE / acceptance coverage | Current implementation and concrete remaining work |
|---|---|---|
| 1 Native iPhone/iPad/Mac | F01–F02, M01–M06 | Native targets and both app compositions present. Mac compilation recorded PASS; iOS child compile succeeded with supervisor FAILED. Complete signed physical iPhone delivery, iPad matrix and target 27.2 qualification remain NOT RUN/BLOCKED. |
| 2 Vivid premium glass identity | FE18; V01–V15 | Shared DesignSystem and native functional-glass surfaces present. Current populated/empty/failure dark/light/AX acceptance remains unclosed; preserve vivid Prism Pulse. |
| 3 Artwork-derived full backgrounds | FE18; V02/V03/V13 | Shared palettes and Mac/iOS reactive player surfaces present; intentional album selection and playing-track precedence must be exercised. EQ/native chrome continuity and stale person/source completions require actual acceptance. |
| 4 Twenty distinct visualizers | Visualizer amendment; V12–V15 | Twenty shared design routes and both inline player consumers present. All twenty actual spatial/motion designs need visual acceptance. Integer-clock successor is artifact-only; production clock/art/cadence correction unqualified. |
| 5 Saved visualizer palettes | FE18 | Mood/custom/playlist palette source and native controls present. Persist/relaunch, actual playlist/person/source isolation and fallback need task evidence. |
| 6 Inline Artwork/Visualizer/Lyrics | FE06/FE18 | `PlayerViews`, `PlayerVisualizerStage`, `PlayerLyricsStage` and Mac equivalents are reachable source. Verify switching/covered windows/transport/queue lifetime in both actual apps. Separate-window-only historical gap is superseded. |
| 7 Real HD/4K and level truth | Visualizer amendment; V13 | Renderer supports requested dimensions and measured playback level/fallback paths. Old completed-buffer evidence does not qualify current clock/render/art or physical power/thermal/cadence. Off and energy/accessibility gates stay required. |
| 8 Own music import | Personal-music amendment; F08 | `LocalMusicImport`, `LocalMusicInspection`, both model adapters and native Files/Mac drop flows present. Store synthetic-WAV subset PASS recorded. Genuine provider pending-read cancellation, native cold launch, low disk, broad formats and physical audio remain required. |
| 9 Plex/Home profiles | F03–F06, O11 | Secure auth/Home/source-scoped implementations present; Home fixture subset PASS recorded. Correct native PIN/user-presence live switch→identity→PMS qualification and protected offline restore remain BLOCKED/unclosed. |
| 10 Direct streaming | A15/A18, F06 | Authorized range-loader and remote source acquisition present. Real previously undownloaded Plex playback/stalls/permission/network recovery not established by current builds. |
| 11 Broad codecs | A01–A03, F09, S01 | Native AVPlayer path and codec research exist; source archives are not runtime backends. Full container/stream/local/seek/gapless matrix and justified native/open-source gaps remain. Audio owner details apply. |
| 12 Unified mixed sources | FE21 | `ListeningSourceIdentity`, representation/equivalence value types and source-resolution policies exist. Native playback remains selected-library-oriented; working mixed-source session/playlist, authorization and missing-edition recovery are unestablished. |
| 13 Premium Downloads | FE23; O12–O18 | Top-level native Downloads, separate Transfers, saved-playlist browsers/producers and ready/partial source exist. Store occurrence/retention fixtures recorded PASS. Both actual offline cold-browse/search/filter/remove journeys and current model/GUI checks remain unclosed. |
| 14 Quality/replacement | S06–S08 | Current producer uses Original; atomic retained-file machinery present. Proven lower profiles, per-collection overrides/estimates and safe quality replacement are incomplete, not mere missing screenshots. |
| 15 No duplicate physical storage | FE22; O07/O17, S11 | Retention/artifact identities, Original reuse and account-scoped asset accounting present. Exact imported-original versus Plex equivalence/delivery proof and concurrent cancel/restart/shared-reference scenarios remain. Never infer equivalence from title. |
| 16 Offline/cache reliability | O01–O11/O18, S09–S12 | Protected originals, durable catalog/queue/download state and snapshot work present. Bounded Wi-Fi cache producer/settings, complete scheduler/background/range resume and opt-in Keep Updated quality/network behavior remain incomplete/unqualified. |
| 17 Browse/search/metadata | FE07/FE23; L01–L06 | Native track/album/artist/library source with disc ordering and cached search present. Complete real facets/large-library performance, multi-disc/compilation/edition truth and fresh artwork tasks need acceptance; credits/explicit metadata gaps below affect this row. |
| 18 Labels and Audio Details | FE23; A10–A12/S13/S15 | Source/DSP/output descriptions and quality UI present. `Track` lacks an explicit-content status and contributor/edition provenance; full consistent show/hide label settings and delivered-versus-output facts need completion. |
| 19 Playlist management | P01–P12 | Local/device occurrence editors, undo/JSON backup, remote mutation journal/coordinator and Mac remote UI present. Live disposable write/readback/conflicts/ambiguous outcomes and full native parity remain unclosed. Local-only curation must retain truthful status. |
| 20 Up Next/history/save | FE03/FE04; A05/A06/S14 | Shared canonical occurrence queue/reorder/remove/undo/shuffle/repeat, paused restore and native controls present. `QueueSnapshot` only stores entries/currentID/position; durable history, repeat, unshuffle order and named sessions are missing. Save captures whole queue without explicit history/current/upcoming inclusion. |
| 21 Daily/smart collections | FE05/FE20 | Cached Plex-account smart evaluator + iOS editor exist; Mac metadata playlist suggestions exist. No shared daily engine/day/timezone/seed, no device/mixed-source smart catalog, source/quality predicates or Mac smart editor. Unplayed currently depends on unwired listening events. |
| 22 Gapless/fades/intensity | S01–S05 | Isolated prepared-PCM/transition research exists. Production controller remains AVPlayer and explicitly says gapless/fades unqualified. Stream/offline scheduling, 1–12 s/intensity behavior and physical samples need implementation/qualification; audio owner's packet controls. |
| 23 Loudness/full EQ | FE01; S13/S17–S19 | Actual shared ten-band DSP, presets/preamp/bypass/profiles/curve source present. Complete normalization provenance/precedence, production transition combined headroom, real stream/local parity and smooth physical measurements remain. |
| 24 Routes/profiles | FE16; A08/A11–A13 | Mac Core Audio observation/routing transaction + native AirPlay presentation and iOS route source present. Actual reconnect/DAC loss/remembered choice/route DSP/volume and processing-output proof remain unclosed. |
| 25 Sleep timer | FE02 | Duration/end-track/end-album and native Cancel present. Current next-album test fails to capture final contiguous occurrence: Repeat One and same-album Repeat All wrap can keep playing indefinitely. Details and smallest fix below. |
| 26 Lyrics/credits/bookmarks | FE06/FE07/FE09 | Shared saved/timed/embedded/automatic-lookup session plus native import/stages present. Genuine provider identity/rights/error/cancellation acceptance remains. Credits/edition role model absent. Device bookmark CRUD exists but has no app callers; legacy iOS bookmark create method has no visible complete workflow or acknowledged resume. |
| 27 Ratings/private stats | FE08; L07–L09 | Plex rating parsing and iOS local favourites present; Mac favourite action missing. No rating write/editor/journal, album rating model or live readback. Listening-event storage exists but **no playback/app caller**; pause/retention/export/statistics UI missing. |
| 28 Backup/health/storage | FE10/FE11/FE17; O17 | Versioned bounded JSON import/export with explicit unresolved entries and native local/device consumers present. No product M3U parser/exporter, library-health inventory or deliberate low-storage suggestion model/action preview. Protected-byte accounting is not an advisory workflow. |
| 29 iPhone↔Mac continuation | FE19 | Domain donor/receiver recording mapping exists, not a session-transfer service. No native transfer/receiving command integration found. Paired position/order/source/authorization/stale/offline proof absent. |
| 30 Deep Siri/Shortcuts | FE13/FE24 | Both platforms have native named device song/album/playlist and EQ enable/bypass intents; iOS transport includes Previous. Mac lacks Previous intent; neither has applicable preset or public supported volume action. Selected Plex entity catalog absent. Installed invocation/disambiguation/voice/permissions remain NOT RUN. |
| 31 System playback/widgets | FE14/FE15; LS01–LS03 | iOS `SystemPlaybackAdapter` publishes MediaPlayer metadata/artwork/controls. Widget is only static Downloads launch with `.never` timeline. No Mac WidgetKit target/real snapshot producer or Mac MediaPlayer equivalent found in current Mac Sources. Physical Lock Screen and useful listening/offline widget actions remain. |
| 32 Island/Mac capsule | FE25/FE26 | No ActivityKit/Live Activity or optional floating Mac capsule controller/scene was found. Current `Capsule()` shapes do not implement the feature. Both need native lifecycle/privacy/control source and actual system/Spaces/accessibility qualification. |
| 33 CarPlay | C01–C07 | Native scene/templates/bridge source present. Real entitlement/provisioning plus physical head-unit/offline/focus/lifecycle qualification remain BLOCKED/unclosed; simulator/template source cannot pass them. |
| 34 Casting both apps | FE27 | Mac native system AirPlay picker and shared receiver admission/producer/delivery-lease abstractions present. Cast/UPnP cases describe supplied provider evidence; no concrete Google Cast/DLNA discovery/provider or secure receiver HTTP delivery server was found. iOS/macOS real receivers/controls/delivery/security remain incomplete. |
| 35 Six icons | Icon amendment | Native controllers/previews/resources for six choices present; reviewed asset/product subsets recorded. Current applied Home/Dock all-six switching, failures/cold persistence and silhouette acceptance NOT RUN. Mac Dock choice differs from signed app/Finder icon. |
| 36 Controls/settings/AX | FE12/FE18; M01–M06/V01–V15 | Mac menu/focused selection/command search/native tables/windows and settings source present. Palette and menus route to model actions, but no shared searchable action registry covering playlist/queue edits. Searchable complete settings, VO/RTL/iPad/text/keyboard/multiwindow task matrix remain unclosed. |
| 37 Installable test build/full proof | All gates | Current private fixture GUI preparation is not a signed iPhone deliverable. Source, compiler, fixture, native UI, live Plex, physical output and release packaging must each retain exact identity/scope. No overall completion or defensible finish date follows from the recorded receipts. |

All FE IDs are represented above: FE01→23; 02→25; 03/04→20; 05/20→21; 06/07/09→26 (07 also17); 08→27; 10/11/17→28; 12/18→36; 13/24→30; 14/15→31; 16→24; 19→29; 21→12; 22→15; 23→13/17/18; 25/26→32; 27→34. Baseline authority also retains **F01–F09, L01–L09, P01–P12, A01–A18, LS01–LS03, O01–O18, C01–C07, V01–V15, M01–M06, S01–S19 and W1–W3**. No family is closed or silently dropped by this crosswalk.

## Five ranked implementation packets

Proposed requests, not leases or a claim that five packets finish v1. Root reconciles owners and runs `python3 scripts/bootstrap_skills.py --check` before implementation. Serialize shared files; native consumers may parallelize after interfaces freeze. Auth/audio/GUI owners retain their packets.

### 1. FE02 captured sleep endpoint — smallest immediate correction

**Exact proposed owned files:** `packages/PlaybackKit/Sources/PlaybackKit/PlaybackController.swift`; `packages/PlaybackKit/Tests/PlaybackKitTests/PlaybackCompletionTests.swift`; `packages/PlaybackKit/Tests/PlaybackKitTests/QueuePolicyTests.swift`. No platform-view change is needed for the first correction.

**Current defect:** controller lines 400–414 stores only booleans; lines 645–652 compares completed album with the result of `following(repeatMode:automatic:true)`. For `[A1,A2]` with Repeat All, A2's next is A1 of the same album, so it never stops. Repeat One selects the same occurrence and also never meets the boundary. The current tests separately cover repeat at line261, end-track at288, A1/A2/B1 at317, and unknown album at343, but do not combine end-album and repeat.

**Minimal corrective hunks:** capture a private revisioned request and contiguous final occurrence without Repeat All wrap/title matching; intercept completion **before** preparing a repeat successor. Proposed Repeat One behavior: stop at the current track's completed pass; explicitly record this policy. Retire/reconcile on selected occurrence, endpoint removal, replacement/cancel; stale timers cannot pause/clear newer sessions. Then publish genuine remaining/pending state from the authority.

**Minimal regressions:** extend the actual completion-study tests with (a) `[A1,A2]` Repeat All: exactly two resolver requests, paused at A2, no A1 reprepare, timer cleared, duplicate stale completion does nothing; (b) Repeat One EndAlbum: exactly one resolver request then pause, no repeated cycle. Then endpoint removal/reorder/replacement, cancel/rearm and repeated completion checks using the existing `captureEndCompletion`/resolver request barrier. Preserve existing end-track resume and unknown-album fallback tests. Prepared overlap must consume the same request when the audio owner wires it.

**Dependencies/independence:** needs the current shared playback owner's release; no Plex/metadata/UI dependency. **Validation:** meaningful model/completion regression run, then real stream/download background/repeat/seek/skip stop tests. **External gate:** physical locked/background behavior later; fixture correction itself has none. This report did not run the regressions.

### 2. FE03/FE04 durable queue session and inclusion preview

**Owned scope:** `packages/RevAMPedDomain/Sources/RevAMPedDomain/Models.swift` (`QueueSnapshot`108–115); `packages/PlaybackKit/Sources/PlaybackKit/QueuePolicy.swift`, `PlaybackController.swift`; `packages/LibraryStore/Sources/LibraryStore/StorageModels.swift`, `LibraryStore.swift`; separately granted Mac/iOS model persistence hunks. Consumers: `Apps/ios/Features/PlayerViews.swift`, `Apps/ios/Collection/LocalPlaylistDetailView.swift`, `Apps/macos/Sources/Views/MacPlayerViews.swift` and device destination-pickers.

**Deliver:** migrate three-field snapshots to bounded history, canonical/unshuffle order, repeat/shuffle/position and named sessions; no autoplay. Preview explicit current/upcoming/history inclusion and duplicates when saving a playlist. Current history is volatile/capped100; restore resets undo/unshuffle. **Dependencies:** shared controller after packet1; native consumers after freeze. **Validation:** old manifests, cold/crash reopen, duplicates, stale completions and native save/restore. **External:** none locally; disposable live destination/readback for remote saves.

### 3. FE08 qualifying listened-time producer and privacy

**Owned scope:** narrow shared `PlaybackController.swift` producer; `packages/LibraryStore/Sources/LibraryStore/LocalCuration.swift`192–202, `StorageModels.swift`; NEW `packages/LibraryStore/Sources/LibraryStore/ListeningHistory.swift`, `Apps/ios/Features/ListeningStatisticsView.swift`, `Apps/macos/Sources/Views/MacListeningStatisticsView.swift`; separately granted injection/navigation.

**Deliver:** one source/version/occurrence-scoped listened-interval producer; exclude seek distance/buffering/pause; bounded deduplicated durable events including device imports. Define qualifying threshold/retention/pause/reset/export. Existing `recordListening` has no product caller and legacy Plex MediaID cannot represent independent imports. **Dependencies:** controller after1–2; pure policy/new Store module can parallelize after typed events freeze. **Validation:** seeks/skips/retries/relaunch/privacy and two-window single producer; credential-free export. **External:** none locally; physical background continuity later.

### 4. FE09 native bookmarks using the existing Store

**Preserve:** existing `packages/LibraryStore/Sources/LibraryStore/DeviceBookmarks.swift`, Domain `DeviceBookmarkModels.swift`, Store `DeviceBookmarkTests.swift`. **NEW consumers:** `Apps/ios/Collection/DeviceBookmarkModel.swift`, `Apps/ios/Features/BookmarkViews.swift`, `Apps/macos/Sources/App/MacBookmarkModel.swift`, `Apps/macos/Sources/Views/MacBookmarkViews.swift`. Model/player injection and any acknowledged shared start/seek command require separate grants.

**Deliver:** CRUD/list named passages; preserve unavailable rows/drafts; exact SHA/version and source/session/operation fencing. Current `seek(to:) -> Void` is optimistic: Resume needs a genuine lease and actual start/seek acknowledgement through the same controller. Retain remote `sourcePartID` identity. **Dependencies:** CRUD consumers independent on frozen Store; Resume waits shared command. **Validation:** cold CRUD/missing/changed/stale recording, then actual stream/download resume. **External:** none for local CRUD; authorized Plex/physical seek for remote qualification.

### 5. FE05/FE20 shared smart catalog and daily mixes, then Mac parity

**Owned scope:** Store `LocalCuration.swift` rules; `Apps/ios/Collection/SmartCollectionViews.swift`, `LocalCollectionModel.swift`; NEW `packages/RevAMPedDomain/Sources/RevAMPedDomain/SmartCollectionModels.swift`, `packages/LibraryStore/Sources/LibraryStore/SmartCollectionCatalog.swift`, `DailyListening.swift`, `Apps/macos/Sources/Views/MacSmartCollectionViews.swift`; separately granted Listen/navigation. Preserve Mac metadata suggestions.

**Deliver:** eligible imported/Plex/retained catalog, known/unknown rating/genre/year/source/local-quality/offline/history rules; persisted day/timezone/seed and frozen ordered daily inspect/play/add/save. Extend current iOS AND editor. Metadata suggestions are not dailies. **Dependencies:** pure rule/day engine independent; native consumers after catalog freeze; history requires3, remote eligibility requires Plex admission. **Validation:** unknown fields, rollover/timezone, deterministic order, unavailable/duplicate editions and saved snapshots; both native tasks. **External:** no sonic/provider dependency; authorized Plex inclusion needs live proof.

## Mandatory follow-on ownership requests

- **Ratings/credits/labels:** Domain/Plex/Store owner for contributor/edition/explicit-unknown metadata and track/album capability/journal/write/readback; `Models.swift`, `WireModels.swift`, `LocalMusicInspection.swift`, `PlexClient.swift`, new rating store, then native consumers. Recheck official APIs; preserve independent favourites.
- **Backup/advisory:** bounded credential-free M3U ordered reconciliation; read-only health inventory and unique reclaimable-byte/action previews. Preserve JSON/device recovery.
- **System parity:** useful shared-snapshot widgets on both apps, Mac MediaPlayer, Previous/preset/public-volume/Plex intents, ActivityKit/Island and default-Off Mac panel. Root owns registration/signing; actual installed invocation is separate.
- **FE19/21/22/27:** native continuation/mixed-source/exact-reuse integration and concrete Cast/DLNA discovery/providers/secure delivery. Qualify existing AirPlay. Paired devices and physical receivers remain distinct gates.
- **Audio/offline/release:** production transitions/normalization/codecs/lower quality/cache/background delivery, current native GUI, signed physical iPhone/target runtime, Lock Screen/CarPlay/output/performance/energy/endurance. External blockers cannot suspend independent source work.

## Inspected source anchors and limits

Current SHA256 prefixes: iOS `AppModel.swift` **94f32c86f6a2**; Mac `MacAppModel.swift` **8f8cb71f1c67**; shared `PlaybackController.swift` **1f6a6337bcbd**; Domain `Models.swift` **5992ddda18c3**; Store `LocalCuration.swift` **d07cd9a0b361**; widget **c18cbee13229**. Reconcile ownership/drift before source work. The obsolete four-file patch was not applied.

Commands: scoped `rg`, `cat`, `sed`, `wc`, `shasum -a256`, Python document size/link/37-row check; contracts/source/named handoffs. Searches covered Apps/package Sources; Mac suggestions path corrected to App. Findings concern inspected source, not unpublished work.

This worker did not execute bootstrap, compiler/tests, constructors, apps/simulators, system probes, audio/GPU, live Plex/provider/receiver calls, signing, install or physical checks. Evidence is source-derived plus explicitly dated recorded subsets. **Full release remains OPEN/BLOCKED; no production-readiness claim.**
