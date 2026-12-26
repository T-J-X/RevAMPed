# Production polish launch-wave evidence — 2026-09-30

Owner: host chat `01a0f0e5-44c5-7953-9b68-1610e5eebf40`, local collaboration identity `/root`. This is bounded implementation and verification evidence, **not production readiness or complete v1 acceptance**. The sole [active queue](../../POLISH_WORK_QUEUE.md) records exact leases and ongoing work. All 134 named full qualifying gates remain visible in the [current complete gate ledger](../../polish/handoffs/P00-gate-baseline-2026-09-30.md).

## Environment, identity and coordination

Fresh toolchain: `/Applications/Xcode-beta 2.app/Contents/Developer`, Xcode27.0 /27A5252f, Apple Swift6.4 /swiftlang-6.4.0.33.1, iOS/macOS SDK27.0. Native host is arm64 macOS27.2 /26B5091g. No simulator boot, physical iPhone, valid signing identity, live audio or remote mutation was used in the launch subset. Required compatible27.2 SDK qualification remains **BLOCKED**. Physical iOS/Lock Screen/CarPlay dependent evidence is **BLOCKED** by unavailable attached hardware/signing; CarPlay approval itself is **unknown**, not inferred absent.

Skill integrity **PASS29**; initial document validation **PASS27 required/30 authored**. The final expanded documentation check is recorded separately when run. Project configuration and delegated roles preserve GPT6.1Sol /Ultra/Fast; actual root/sidebar model selection cannot be inspected or switched with the exposed tools. Delegated roles use Sol6.1/Ultra and host priority. No substitute model is claimed.

No native thread search/create/read/message/model-selection tools are exposed. Root did not create a sidebar chat, type into a composer or edit private chat storage. Concurrent user-owned chats explicitly withheld product/queue/runtime writes and submitted uniquely owned reviews/proposals. Root acknowledged their actual IDs in the mailbox and queue. Their working requests do not grant overlapping source ownership. Real delegated workers implement the recorded packets; root alone drives runtime.

All implementation is predominantly untracked on an unborn branch. No clean/reset/broad staging, source deletion or destructive test was performed. Pre-edit snapshots and SHA records are in `artifacts/polish/launch-wave/before/`; `integrated-source-manifest.json` binds 100 selected Swift/package/project inputs before subsequent P03/P04 source development. This bounded manifest excludes assets and unlisted documentation; it is not a frozen release commit. Later packet identities are recorded independently.

## P01 protected-profile correction and Mac retained authorization

Changed shared paths: `packages/PlexKit/Sources/PlexKit/PlexClient.swift`, `WireModels.swift`, `packages/PlexKit/Tests/PlexKitTests/ProtocolTests.swift`.

Home-returned credentials are now verified at fixed `https://plex.tv/api/v2/user`, the documented stored-token identity endpoint. Existing modern browser/JWT and official resource discovery host stay unchanged. Successful switch followed by failed identity verification has a separate safe error, with no claim that the PIN is wrong. Identity mismatch is distinct. Selection generation and cancellation are checked before status/decode and before publishing every failed completion; late old-profile results cannot poison a new selection. Bootstrap/profile/server authority remains separate; no owner fallback, PIN/token query or new secret persistence. Recorded historical201→401 sequencing remains an inferred endpoint hypothesis, not explicit live success.

Changed Mac integration paths: `apps/macos/Sources/App/MacAppModel.swift`, `RevAMPedMacApp.swift`. Cold start, reconnect and newly completed browser authorization enter explicit Home selection before restoring any bootstrap-scoped catalog or queue when no verified in-memory selected profile exists. Library/player/EQ/search/settings subtrees reset by effective profile identity. The existing model clears old scope before selecting a person. Protected disconnected cold unlock still needs its secure authorization policy and remains **OPEN**.

**PASS:**

```sh
swift test --package-path packages/PlexKit --scratch-path artifacts/polish/launch-wave/plex-tests
```

Final `artifacts/polish/launch-wave/plex-tests/P01-tests.log`: **58 tests /five suites PASS**, exit0. Host-sensitive switch200/201→verification failures, malformed/missing/wrong identity, cancellation/supersession, selected grants and stale resource completion are fixtures; none is live Plex qualification. Initial test compile failure was corrected and retained in the worker handoff.

**PASS:** actual copied-native startup/store fixture for saved Home lock flag **absent, false and true**. The fixture seeds a distinct bootstrap catalog, verified silent-WAV protected download, duplicate local playlist and duplicate queue at a saved position; actual `MacAppModel.start()` keeps them hidden while preserving exact durable records. Cancel/reconnect remain locked and only the fake Home directory endpoint is requested. Results: `native-migration-results.json` and three `native-migration-*.log` files.

**FAILED before correction / expected reproduction PASS:** the copied pre-edit Mac model restored `signedIn=true`, tracks1, downloads1, localPlaylists5, queue2, profilePicker=false under the false flag. Retained log: `native-migration-security-before-false.log`; reproduction manifest confirms the old privacy gate failure. These are synthetic counts in an isolated sandbox, never the user's records.

Live protected-profile unlock, PMS401 resolution, first authenticated audio and secure offline enrollment/revocation: **NOT RUN**. No user PIN/token requested or entered by agents.

## P02 native Mac composition subset

Changed exact paths: `MacBrowseDestinations.swift`, `MacVisuals.swift`, `MacCollectionViews.swift` under `apps/macos/Sources/Views/`.

Home uses compact artwork-led hierarchy, shared vivid extracted atmosphere and semantic light/dark text. Recovery is contextual rather than a promotional hero. Local-playlist starter is compact with real New/Import/album actions; restored/locked/linked conditions use actual state. A native screenshot found duplicate creation buttons, corrected with one shared starter/header visibility predicate. Actual restoration progress removes competing profile actions. Collection headers/action bars adapt while preserving manual order, occurrence IDs, actions and cover pixels.

**PASS:** native source parsing and independent final source review. Root inspected actual macOS27.2 windows at900/1240 widths, light/dark and long/dark/bright art. These copied app windows use actual native views and a visibly labelled synthetic catalog/artwork. Plex default transport/credential store are replaced only in the isolated copy with in-memory fakes; real network entitlement is removed. Native fixture store is separate. No production fixture path was added.

Final captured source for composition: `study-verified-source-manifest.json` and the final three hashes in [worker handoff](../../polish/handoffs/P02-worker-2026-09-30.md). The older study-final Browse snapshot does not contain the final duplicate/restoring corrections; do not cite it as proof of those branches.

Retained renders in `artifacts/polish/launch-wave/screenshots/`:

- `before-home-light.png`: earlier composition only, not an auth-before build.
- `verified-home-light-1240-bright.png`: final compact Home, vivid original synthetic covers and semantic text.
- `verified-home-dark-900-dark-long.png`: narrow long-title/dark-art case.
- `verified-playlists-light-900-bright.png`: one actual creation/import pair and album starter; AX also records one pair.

The study's external fixture-label safe-area inset clips part of the bottom player/sidebar at this constrained size. That is a harness limitation; these images qualify the inspected destination hierarchy, not final bottom-player layout. Full system contrast/transparency/motion/VoiceOver/keyboard/RTL/performance, all recovery states and Terry's visual acceptance: **NOT RUN**. No compile-only or fixture visual result is promoted to full P02 completion.

## P07 reachable singleton visualizer and actual lifecycle correction

Changed scene/menu in root-owned `RevAMPedMacApp.swift`; view worker changed `MacPlayerViews.swift`, `MacCommandSearchView.swift`, `MacVisualizerView.swift`. All entry points open one `Window(id: "visualizer")` using the existing shared renderer and playback authority. Completed-buffer text requires matching successful GPU dimensions; request/display/audio/output facts stay distinct. Available finite post-EQ levels are admitted; unavailable or paused levels are explicitly ambient artwork.

Actual native checks initially found **FAILED close/reopen**: retained mode and a closing guard left the reopened window paused. Root changed only `MacVisualizerView.swift` to reset transient mode/status/sampling on actual window close and allow visible key/deminiaturized reactivation. The callback is explicitly `@MainActor @Sendable`. Initial correction build failed callback isolation; corrected retry **PASS** with no compiler warning/error. The failed build/log and pre-fix source are retained.

**PASS:** `python3 artifacts/polish/launch-wave/probes/check_visualizer.py`, final log `native-visualizer-round4-check.log`, results `native-visualizer-round4-results.json`:

- Player, native Playback menu, mini-player utility menu and command search/native Return reuse exactly one visualizer window.
- Default Off and return to Off have **zero actual MTKViews**.
- Full HD and4K report GPU-completed buffers **1920×1080 /3840×2160**, one actual MTKView. No media plays; unavailable/paused signal copy is explicit.
- Focus loss and minimization remove the actual renderer; restoring focus recreates it.
- Close/reopen defaults Off, zero MTKViews. A separate `visualizer-reopen-enable-result.json` confirms Full HD renders successfully after reopening, then returns Off.

The isolated AppKit resource observer counts actual NSView-tree MTKViews; it does not invent completed dimensions. Its initial180-second observation timeout and ineffective direct-PID Return helper caused harness failures, retained separately. Corrected observer is MainActor-isolated with bounded30-minute lifetime; command search is executed by native System Events Return. Round4 uses the corrected helper and actual close-fix source. Root alone manipulated these isolated windows.

Native screenshots `visualizer-1920-native.png`/`visualizer-3840-native.png` are paused still-render examples with unavailable levels, not physical audio, sustained30fps or display4K claims. Low Power Mode/thermal/Reduce Motion/real nonzero audio, output fidelity, two-consumer aggregation, Instruments and physical iOS qualification remain **NOT RUN /OPEN**. One singleton bounds the current Boolean sampling requester; future consumers require shared aggregation.

## Builds and runnable entrypoints

**PASS, exit0:** both root-run Provisional27 native targets.

```sh
xcodebuild -project apps/macos/RevAMPed.xcodeproj -scheme RevAMPedMac -configuration Provisional27 -destination 'platform=macOS,arch=arm64' -derivedDataPath artifacts/polish/launch-wave/macos-derived-data build
xcodebuild -project RevAMPed.xcodeproj -scheme RevAMPed-Provisional27 -configuration Provisional27 -destination 'platform=iOS Simulator,id=523617F4-0F62-4ABD-9A85-7D67D024E2B3' -derivedDataPath artifacts/polish/launch-wave/ios-derived-data CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- build
```

Logs: `macos-integration-build.log`, `macos-final-build.log`, `ios-integration-build.log`. Final Mac initial-wave build includes P01/P02/P07 scene/affordances before the close fix and P03/P04 development. iOS includes the frozen P01 correction, no simulator launch; two asset trait warnings retained. Root will bind a subsequent integrated source build after the current shared checkpoint; no ongoing source is retroactively claimed compiled by these logs.

Actual Mac entrypoint: `artifacts/polish/launch-wave/macos-derived-data/Build/Products/Provisional27/RevAMPed.app`. This is provisional/ad-hoc, not distribution-ready. Isolated study entrypoint: `study-verified-build/Build/Products/Provisional27/RevAMPed.app` under the same artifact directory. Study builds are separate native copies; build logs identify their exact source phases. No final27.2 SDK, clean-checkout, signing or physical result is claimed.

## Ongoing next packets and independent reviews

P03.a editor source ready: compact adaptive header/actions/add sheets, unary suggestion/picker rows, real loading/errors and hidden-search selection/duplicate count feedback. Exact preserved occurrence/manual-order/payload source checks PASS; root native tasks/typecheck pending. Full reviewed-source refresh transaction/redo/remote delivery remain visible gaps.

P03.b atomic shared queue removal source ready: one Set-based action/Undo/publication, preserved final continuation and canonical shuffle recovery; root Mac facade consumes one guarded call. Pure frozen-input suite **PASS11**, explicit two unrelated in-progress P04 Domain files excluded. Integrated Domain/controller/native/audio/persistence proof is not inferred from this suite.

P03.c Up Next view worker active: actual visible occurrence selection, compact command-search starter and action feedback; P07 entries preserved. P04.a one shared Domain/LibraryStore owner active: additive remote intent/store/coordinator, deterministic fake gateway faults; old local-only journal stays local-only. P04 Plex mutation/rating adapters, nil-vs-zero contract and native consumers remain separately assigned future work. No live writes or unsupported remote exactly-once claim.

Independent handoffs: [P01 auth](../../polish/handoffs/P01-auth-review-2026-09-30.md), [Mac migration](../../polish/handoffs/P01-mac-review-2026-09-30.md), [P02 final](../../polish/handoffs/P02-final-review-2026-09-30.md), [P07 initial](../../polish/handoffs/P07-independent-review-2026-09-30.md). Close-fix/editor/queue review updates are requested. All first-release features and external gates remain in the queue/complete ledger; none is quietly deferred or closed by this report.

## Later bounded integration evidence — local-first amendment

This supplement supersedes ongoing-source/Boolean-requester assertions above for the exact later snapshots only. Historical screenshots/builds remain retained and do not qualify newer source. Terry now prioritizes own-music device libraries, real supplied lyrics and20visualizers replacing artwork in Now Playing on iOS/Mac; further Plex/live Home/PMS implementation is parked, with every full-v1 and external gate still OPEN.

- Corrected P04 source independent review PASS:11 Domain/56 Store tests, explicit create/rename Undo and durable lifecycle conflict corrections. Live remote mutations/native conflict flows NOT RUN. Native root atomic duplicate queue Set-removal/one Undo and preservedcurrent/position17 subset PASS; editor row selection/move attempts were NOT APPLIED and are not task success.
- P05 stable UUID requester aggregation independent review/7idle-controller tests and actual PlaybackKit compile PASS. Existing one tap/task is shared; later generic local label is “Local file · native decoder”. Actual live PCM/physical output/two-active-surface qualification remains NOT RUN.
- All20style native Metal readbacks PASS72:1920×1080 time0/time2,3840×2160 time0 plus12palette edge cases. Final nonnegative normalized tint correction shader SHA256 `2122358f9b4e5a65b632785ff147677c06f25ebdb1d2a055b490c19f3138eb4a`; actual outputs/contactsheet/readbackJSON/input hashes bound in `artifacts/polish/launch-wave/style-renders-final/source-evidence-manifest.json`. Root inspected distinct spatial compositions and corrected artwork swatches. This proves genuine buffers/images, not integrated task flows, live response, display4K, cadence or energy.
- Shared preference/native controls source reviews PASS. Explicit artwork, saved/custom mood and playlist colors,20design choices, transientFullHD/4K and failure/request/context fences implemented. New device scope helper independentreview/16preferences tests PASS; no rawUUID or fabricatedPlexauthorization. Native edit/relaunch/device-context proof remains pending.
- Corrected local ArtworkKit five-file source independent review PASS after rejected input was prevented from superseding accepted revision/capacity state;50tests/3suites PASS. One existing cache/palette/worker/budget/retention authority, genuine originalSHA and actual sampled-thumbnail paletteSHA. Native importer integration remains NOT RUN.
- P08 supplied Lyrics parser/store/session six-file source independentreview PASS; Domain21tests/2suites, Store+Session23tests/2suites, whole actual Domain/Store iOSSDK static typecheck PASS. First-create no-replace atomic publication prevents a competing document overwrite; native availability derives actual store. Provider/native file-chooser/context/task proof remains NOT RUN.

## Exact fresh native build scope

Immutable wave02:159inputs, Mac andiOS Simulator compile/link PASSexit0. Includes corrected P04/P05,20styles/preferences/native controls andIOS-U01, excludes later inline/lyrics/importer source.

Wave03: **FAILED** both exit65 because root's preparation regex omitted six basename-labelled P08 source/test paths. Failed snapshot/logs retained unchanged; this was corrected in preparation, without product-source workaround.

Wave04: **PASS** both exit0,170SHA256-manifested inputs and23verifiedoverlays. Baselinewave02 + frozenP08sixfiles/P06localart/Macinline corrected visibility/IOS-U02 and root model/scene/actual iOSmembership/label changes. Neither copied source changed during either build. Logs `artifacts/polish/integration-wave-04/{mac-build.log,ios-build.log}`, result/source manifests beside them. iOS emitted two existing asset/device trait warnings; no Swift compiler warning/error. Excludes later native lyric panes, P06importer and subsequently granted iOS feature writes. No later source is retroactively qualified.

Actual commands from copied source directory:

```sh
xcodebuild -project apps/macos/RevAMPed.xcodeproj -scheme RevAMPedMac -configuration Provisional27 -destination 'platform=macOS,arch=arm64' -derivedDataPath ../mac-derived CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- build
xcodebuild -project RevAMPed.xcodeproj -scheme RevAMPed-Provisional27 -configuration Provisional27 -destination 'platform=iOS Simulator,id=523617F4-0F62-4ABD-9A85-7D67D024E2B3' -derivedDataPath ../ios-derived CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- build
```

Runnable provisional Mac: `artifacts/polish/integration-wave-04/mac-derived/Build/Products/Provisional27/RevAMPed.app`; native Playback >NowPlaying (`⌘⌥L`), footer/mini-player entry, Artwork/Visualizer and standalone Visualizer. Simulator app: corresponding `ios-derived/Build/Products/Provisional27-iphonesimulator/RevAMPed.app`. Source membership includes new PlayerVisualizerStage; no fixture/install/launch here is claimed. Earlier round5 singleton Off/close/reopen/completed-buffer proof belongs to its old fixture only. Corrected inline source independentreview PASS, actual drawable-offscreen tasks still NOT RUN.

Current host macOS27.2/26B5091g and Xcode27.0/27A5252f/SDK27.0 are distinct facts. Required27.2 SDK, physicaliOS LockScreen/CarPlay/audio, signing/entitlement, broadcodecs/gapless/fades and completeoffline/sync/runtime gates remain BLOCKED or OPEN per ledger. Next independent step: actual native player mode/chooser/layout/lifecycle critique while sole shared owner implements bounded personal-music import.

## Coordination and guidance capabilities

Actual root andoriginaliOS GUI selectors verifiedGPT6.1Sol/Ultra/Fast. Native agent exactleases are active. Public CLIapp-server created one observed sidebar readonly review chat but exact6.1inference failedHTTP400 onthatCLIChatGPTroute; nofallback. Onlythatnewfailedchat archived throughpublicAPI. ComputerUse settings expose disabledChrome only; nohostthreadMCP tools connected. No composer/privatechatstorage/globalconfig/auth changes claimed.

User-requested focusednativeplayer skill plus closer iOSFeatures/MacViews AGENTS added andregistered;30skilltrees integrity and27required/31authoreddoc/frontmatter/link validation PASS. Vendorpins unchanged. Mainqueue/filemailbox remains the supported cross-chat coordination path until hosttools become available.
