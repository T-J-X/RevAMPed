# RevAMPed — orchestration and work-packet registry

> **Historical handover.** Keep the product requirements and recorded evidence. The [current work queue](POLISH_WORK_QUEUE.md) supersedes earlier assignments, runtime access and environment assumptions. See the [cloud entry points](cloud/README.md).

Implementation began on 2026-09-27 under the macOS orchestrator. The original release gates remain mandatory; foundation work is not release completion.

## Ownership protocol

Choose one lead integrator and one shared-core owner before parallel coding. They may be the same agent. The iOS orchestrator owns `apps/ios/`; the macOS orchestrator owns `apps/macos/`. Shared package files have one assigned writer at a time; platform agents request interface changes, not fork them.

Research/review can run in parallel because it need not mutate implementation. Schedule integration as real work. Avoid concurrent Xcode-project rewrites or multiple simulator/device actions against the same target.

Every implementation packet records:

```text
ID / objective:
Owner / reviewer:
Status: NOT STARTED | ACTIVE | READY FOR REVIEW | BLOCKED | PASS | FAILED
Owned paths:
Read-only dependencies / contract version:
User-visible behaviour:
Invariants and failure modes:
Evidence required / commands actually run:
External requirements:
Integration notes / handoff:
```

An unavailable external requirement blocks dependent validation, not unrelated local work. Do not repeatedly ask for permission to perform already-authorized local work. Do not convert `BLOCKED` into `PASS` by replacing a requirement with mock data.

## Initial dependency graph

| Packet | Goal | Initial owner | Depends on | Required proof |
|---|---|---|---|---|
| R00 | Verify toolchain, SDK APIs, skills, signing availability | Lead | None | Baseline, exact simulator/runtime, skill checks |
| R01 | UI/GUI studies and interactive design prototypes | Design owner | R00 | Native flow comparison, light/dark/motion/accessibility review |
| R02 | Auth/discovery/library/playlist endpoint probes | Shared-core owner | R00 | Current docs, sanitized fixtures, capability findings |
| R03 | Codec, gapless, smart/manual fades, route and streaming engine probes | Audio owner | R00 | Format/transport/transition/route matrix; justified engine and dependency choice |
| R04 | Offline endpoint/permission/background-transfer probes | Download owner | R02 | Actual byte delivery/resume/lifecycle constraints |
| R05 | CarPlay capability/template/deployment spike | iOS owner | R00 | SDK/template build; entitlement/provisioning evidence or explicit blocker |
| C00 | Agree initial domain/service contracts; freeze proven parts incrementally | Shared-core owner | R00 and available R02–R04 findings; live access is not required to start | Account/server/item/occurrence IDs, fixture contracts, explicit unverified edges |
| C01 | Create targets and shared products | Lead | C00 | Reproducible build for both platform shells |
| C02 | Shared auth, library, persistence vertical slice | Shared-core owner | C01 | Login/read/cache/error integration |
| C03 | Playback/queue/quality/transition/EQ vertical slice | Audio owner | C01, R03 | Actual audio, true gapless, smart/manual fades, full EQ, transport controls and quality facts |
| C04 | Playlist/rating durable mutation pipeline | Sync owner | C02 | Duplicates/offline/restart/ambiguous-write/conflict tests |
| C05 | Offline library, selectable quality and Wi-Fi caching | Download owner | C02, C03, R04 | Airplane-mode cold start, Original/lower profiles, protected-download/evictable-cache separation and recovery |
| U01 | iOS/iPad native features and full glass motion | iOS owner | R01, C02, C03 | Usable complete flows; real state/error bindings |
| U02 | macOS native features and full glass motion | macOS owner | R01, C02, C03 | Keyboard/multiwindow/mini-player, real state |
| U03 | Artwork, freshness, accessibility and energy polish | Platform owners, separated files | U01/U02 | Provider/fallback correctness and device evidence |
| U04 | CarPlay real shared-player integration | iOS owner | R05, C03, C05 | Browse/play/offline/locked-phone lifecycle |
| U05 | Lock Screen, Siri/App Intents and widgets | Platform owners with separate file ownership | C02/C03/U01/U02 | Native Now Playing artwork/control correctness; real intent/widget targets, retry-safe shared commands and system activation |
| U06 | Required collection and listening features | Shared feature owner plus platform owners | C02/C03/C04 | Smart playlists, sleep timer, queue history/undo/save, lyrics/credits, private stats/bookmarks, import/export, advisory cleanup and Mac command search; FE gates |
| Q01 | Cross-platform data/audio/visual regression review | Independent reviewers | C04/C05/U01–U06 | High-signal defects resolved and retested |
| Q02 | Final 27.2/runtime/signing/device acceptance | Lead | Q01 | Full evidence matrix including physical CarPlay |

Packet labels are scopes, not a requirement to keep nine agents busy. Split large packets into bounded file-owned tasks only after dependencies are concrete. Prefer one proven slice over multiple incompatible scaffolds. Missing Plex credentials, download entitlements, or CarPlay provisioning must not block fixture-backed app shells, design prototypes, local codec probes, model tests, or initial domain contracts. A dependency on a research packet means its relevant documented findings or explicit provisional boundary are available; live validation gates remain open until real evidence is collected.

## Suggested orchestration waves

1. **Discover:** R00, then independent design/protocol/audio/offline/CarPlay investigations. Write short decisions with evidence and uncertainty; avoid binding every choice before probes.
2. **Prove the core:** C00–C03 establish authentic library and audio functionality in both shells. One source of truth and one playback authority per process.
3. **Build the product:** C04/C05 plus U01/U02 proceed on stable contracts with ownership isolation. Review design on real content and extreme cases.
4. **Integrate fully:** U03/U04 plus cross-platform sync/offline validation, physical routes, performance and accessibility.
5. **Qualify:** Q01/Q02. List blocked external gates honestly while continuing fixes that do not depend on them.

## Evidence artifact conventions

As implementation begins, create `docs/decisions/` for concise architecture decisions and `artifacts/` for redacted build/test/profile reports. Do not create empty evidence files or fabricated screenshots now. Sensitive captures stay in ignored `artifacts/private/` and require redaction before sharing.

A useful handoff contains: current commit/diff identity where git exists, owned paths, interface changes, exact build destination, actual commands/results, known failing case, unresolved credentials/capabilities, and the next runnable action. Keep cross-platform contract changes visible to both orchestrators.

## macOS workstream ownership reconciliation — 2026-09-27

The independent Mac workstream detected concurrent iOS shared implementation before making any shared source edits. **The iOS C00.1 lead and its existing package owners retain all shared packages.** The Mac team's initial shared claims are withdrawn. See [Mac coordination](MACOS_COORDINATION.md) for cross-chat notices and API requests. Agent names such as root are local to their chat; use platform-qualified ownership.

| Packet / owner | Exclusive paths | Inputs / invariants | Required proof / status |
|---|---|---|---|
| R00-M / macOS lead | `docs/evidence/MACOS_ENVIRONMENT.md`, `artifacts/macos/` | Actual CLI environment; no toolchain change | Xcode27.0/SDK27.0/host27.2 verified; 29 skills PASS |
| U02-M / macOS shell agent | `apps/macos/Sources/Views/` | C00.1 media API and Mac facade, shared DesignSystem read only; window-local navigation, one shared player | Actual Mac build, keyboard/window and appearance checks; ACTIVE |
| C01-M / macOS lead | `apps/macos/RevAMPed.xcodeproj/`, `apps/macos/Configuration/`, `apps/macos/Sources/App/`, `scripts/build_macos.sh`, `scripts/run_macos.sh` | Shared packages from iOS owners; native Xcode target avoids concurrent root project edits | Build and launch, main/mini/settings integration; ACTIVE |
| Q01-M / macOS read-only specialists | Read-only shared source; Mac-specific review records | Credential, audio and durable-state findings submitted to shared owner; no competing package edits | Evidence-backed review after interfaces published; ACTIVE |

The Mac lead owns `docs/MACOS_COORDINATION.md` and `docs/evidence/MACOS_*`; iOS may append coordination replies. No Mac writer owns the iOS project, simulator session, shared package, README, or general evidence documents. Full FE/S/base gates remain mandatory; foundation evidence does not close release gates.

### Mac connection and design refinement wave

| Packet / owner | Exact writable paths | Dependencies and invariants | Validation / status |
|---|---|---|---|
| C02-M2 / Mac composition | `apps/macos/Sources/App/MacAppModel.swift`, `MacTransportModel.swift`, `MacDemoLibrary.swift`, `MacEqualizerPresets.swift` | Existing shared auth/player APIs; preserve linked account on server denial; one player; normalized local EQ persistence | Cancellation/auth helper checks, build, live session restore; ACTIVE |
| U02-M2 / Mac shell | Six existing files in `apps/macos/Sources/Views/` excluding new Equalizer/CommandSearch files | Published Mac facade; vivid Prism design; real actions and states | Dark/light/narrow and recovery-state captures; ACTIVE |
| U02-M3 / Mac audio UI | `apps/macos/Sources/Views/MacEqualizerView.swift` | Stable facade EQ/sleep API; actual DSP coefficient response, honest sample-rate basis | Native build/accessibility and persisted edits; ACTIVE |
| U06-M1 / Mac lead | `apps/macos/Sources/Views/MacCommandSearchView.swift`, `apps/macos/Sources/App/RevAMPedMacApp.swift` | Existing model actions; focus-safe keyboard commands; no second player | Search, commands, multiple windows and integrated build; ACTIVE |

The narrowed paths above supersede broad Mac ownership for this wave. Shared packages remain exclusively iOS-owned. Root integrates and owns runtime automation; no agents drive the UI concurrently.

## Execution wave 2026-09-27 — iOS provisional vertical slice

Instruction pack recovered from `/Users/terry/RevAMPed` into the initially empty Git workspace; original preserved. No other active shared-core or macOS writer found. `/root` is integration and shared-contract owner. Contract revision **C00.1** is the checked-in `RevAMPedDomain` API. A packet below is a bounded implementation subset, not completion of its entire parent release gate.

| ID | Owner | Status | Exclusive paths | Dependencies / contract | Proof required |
|---|---|---|---|---|---|
| R00.1 | toolchain_research (read only); root records | ACTIVE | root owns docs/TOOLCHAIN_BASELINE.md and artifacts/baseline* | selected host | exact SDK/runtime/signing/device evidence |
| C00.1 | root | ACTIVE | packages/RevAMPedDomain/, all initial package manifests, docs/, root build config | pack | scoped identities, compile/tests |
| C02.1 | plex_research | ACTIVE | packages/PlexKit/ (including its manifest after root creates it) | C00.1 | JWT auth, secure discovery/library/decision requests, sanitizer and fixture tests |
| C03.1 | audio | ACTIVE | packages/PlaybackKit/, apps/ios/Audio/ | C00.1 | one player, queue/seek/error lifecycle; public streaming resource loader; native Now Playing |
| C05.1 | storage | ACTIVE | packages/LibraryStore/, apps/ios/Downloads/ | C00.1 | atomic catalog/queue/artifact persistence and recovery, real Original download path |
| U01.1 | experience | ACTIVE | packages/DesignSystem/, apps/ios/Features/ | C00.1; composition facade | five adaptive destinations, Prism identity, actual actions and truthful states |
| U03.1 | artwork | ACTIVE | packages/ArtworkKit/ | C00.1 | bounded authenticated artwork, cache/account separation, decode limits |
| U05.1 | system_integrations | ACTIVE | apps/ios/Integrations/, apps/ios/Extensions/Widgets/ | C00.1; app facade | actual app intents, widget target source, CarPlay scene shared commands; root embeds/configures |
| C01.1 | root | ACTIVE | RevAMPed.xcodeproj/, apps/ios/Composition/, apps/ios/Resources/, scripts/build-ios.sh, apps/ios/Tests/ | all packages | explicit Provisional27 configuration; Release27_2 retained; build/launch/test |
| Q01.1 | independent reviewer | NOT STARTED | read only | integrated slice | privacy, races, persistence and UI correctness |

Mac implementation is owned by the independent macOS workstream above (see MACOS_COORDINATION.md). Public API changes must be requested from root before changing C00.1. One writer per package; root owns initial manifests then transfers ownership as listed. App/extension project configuration, evidence and simulator mutation remain root-owned. Every handoff lists files, assumptions, actual checks, risks and integration prerequisites.
| R03.2 | root | NOT STARTED | research/audio/, artifacts/audio-probe/ | public native SDK; synthetic fixtures only | actual host native decode/container/seek probes and honest per-format ledger; no physical playback claims |

### Native collection/editor and visual qualification wave

| ID | Owner | Status | Exclusive paths | Dependencies / contract | Proof required |
|---|---|---|---|---|---|
| U06.1 | collection_ui | ACTIVE | apps/ios/Collection/ | LibraryStore final APIs, C00.1; root injects store and selected account | device-local occurrence editor/create/undo/save/export, bookmarks and explainable smart collections; no fake Plex sync |
| U01.2 | experience | ACTIVE | existing U01.1 paths | user emphasis 2026-09-27 on exceptional UI/GUI; explicit DEBUG study context | critique actual populated light/dark/iPad/accessibility captures; refined functional composition |
| Q03.1 | root | ACTIVE | apps/ios/DesignStudies/, apps/ios/Tests/, artifacts/screenshots/ | verified synthetic local files in a separate app-support store, explicit study banner | screenshots are design evidence only; default app remains real-account-only |
| C03.2 | audio | ACTIVE | packages/PlaybackKit/, apps/ios/Audio/ | existing single playback authority; notify root before public API changes | persistent custom EQ presets and route profiles; measured transition implementation where feasible; never label sequential completion gapless |
| R01.2 | ui_research | ACTIVE | docs/evidence/IOS_UI_RESEARCH_2026-09-27.md, research/ui/ | user's explicit deeper UI/GUI research request; existing HIG dossier and rendered app | current primary-source findings, skill coverage/gaps, concrete ranked design decisions; distinguish documented workflows from inspected competitor screens |
| C02.2 | plex_research | ACTIVE | packages/PlexKit/ | urgent Mac live-authorization mailbox; existing auth authority | canonical sections compatibility, account/server rejection distinction, cancellation guard, fixture regressions; no credentials in diagnostics |
| U03.2 | artwork | ACTIVE | packages/ArtworkKit/ | user artwork-reactive app-wide color request; existing bounded image pipeline | deterministic contrast-aware extracted palette, cache identity/account isolation, native image tests; root/experience integrate palette |
| C02.3 | collection_ui (current Plex owner) | ACTIVE | packages/PlexKit/, research/plex-home/ | user clarification: home logins; preserve current JWT/device/account authority | source-backed Home profile discovery/switch and PIN semantics, account/cache separation; clarify managed vs full account before dependent UI |
| V01.1 | experience with reserved renderer child | ACTIVE | packages/DesignSystem/ visualizer Swift/shader sources and manifest; apps/ios/Features/ visualizer UI | Domain palette; real PlaybackVisualization envelope; new explicit user amendment | actual1080p/2160p drawable dimensions, functional off/quality choices, energy/accessibility suspension, explicit unsupported status; no hardware performance claim |
| U07.1 | ui_research | ACTIVE | apps/ios/Authentication/ | root AppModel facade; shared PlexKit Home session API | native profile choice and secure in-app PIN entry, cancellable pending unlock, no old-profile content exposure; no source of truth outside shared PlexClient |

### User-directed visual correction and protected Home integration — 2026-09-27

The user explicitly rejected the appearance (“so this looks quite ugly ?”). U01.2 remains active with a substantive artwork-led composition correction; previous renders are evidence of defects, not design acceptance. Root owns native recaptures and integrated tests. Native bottom navigation remains a confirmed requirement.

| ID | Owner | Status | Exclusive paths | Dependencies / contract | Proof required |
|---|---|---|---|---|---|
| U03.3 | palette_refinement | ACTIVE | packages/ArtworkKit/ | stable ArtworkPalette API; U03.2 handoff complete | reproduce smooth-gradient palette collapse; bounded deterministic clustering; retain monochrome/alpha/account behavior; native tests |
| C02.3 | collection_ui | IMPLEMENTED SUBSET | packages/PlexKit/, research/plex-home/ | Home APIs now stable | 48 fixture tests PASS; live body-PIN interoperability and protected offline unlock remain OPEN |
| U07.1 | ui_research, root integrates | IMPLEMENTED SUBSET | apps/ios/Authentication/; root owns composition/project | Home backend | 13 synthetic PIN cases + isolated strict typecheck PASS; first integrated build PASS; native/live profile flow NOT RUN |
| Q07.1 | ui_research (read only), root/experience fix owned paths | ACTIVE | Home facade/UI/account lifetime | C02.3/U07.1 | reset retained navigation details across profiles; migrate existing authorization to explicit profile gate; guard all late results |

## Production polish handover — 2026-09-30

Resume from [the consolidated handover](PRODUCTION_POLISH_HANDOVER.md) and [the sole active polish queue](POLISH_WORK_QUEUE.md). This registry retains prior contracts/ownership for reconciliation; new production-polish leases belong in the active queue, written by its orchestrator. Preserve all existing work and resolve old ACTIVE owners before transfer. Both [orchestrator](../prompts/PRODUCTION_POLISH_ORCHESTRATOR.md) and [worker](../prompts/PRODUCTION_POLISH_WORKER.md) briefs use Terry's **GPT-6.1 Sol / Ultra / Fast** preference. Sidebar chats were not created by configuration or delegation.
