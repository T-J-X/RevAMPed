# RevAMPed — production polish and feature handover
> **Historical handover.** Keep the product requirements and recorded evidence. The [current work queue](POLISH_WORK_QUEUE.md) supersedes earlier assignments, runtime access and environment assumptions. See the [cloud entry points](cloud/README.md).

Prepared for Terry on **2026-09-30**. Workspace: `/Users/terry/Documents/ChatGPT/RevAMPed`.

## 1. Outcome and authority

Deliver a distinctive, beautiful, competent native Plex music application on Mac and iOS/iPad. Production quality means the complete required feature contract, reliable everyday journeys, exceptional native interaction, accessibility, measured performance, protected user data and supported release delivery. It is not a cosmetic pass over an unfinished player.

The current user's instructions and [AGENTS.md](../AGENTS.md) govern. Preserve [architecture](ARCHITECTURE.md), [design direction](DESIGN_DIRECTION.md), [acceptance](ACCEPTANCE.md), [settings/playback](SETTINGS_AND_PLAYBACK_SPEC.md), and **all FE01–FE18** in [the feature contract](FEATURES_AND_OPTIONS.md), including its later visualizer amendment. The target remains iOS/macOS **27.2**; provisional 27.0 builds do not silently change it.

Terry's explicit priorities:

- Deep sustained UI/GUI work: unique, cool, expressive, energetic, vividly coloured and fully appropriate native Liquid Glass.
- Refreshed playlists with useful explainable suggestions, a better Up Next workspace, and easy addition of songs, albums and playlists.
- Every applicable iOS feature on Mac, with additional desktop capabilities rather than a stretched phone layout.
- Equalizer material continuing into native title/navigation chrome and reflecting the actual backdrop.
- Own Plex Home profile, including protected PIN entry inside the app. Repeated sign-in/PIN loops are unacceptable.
- Selected artwork influences the atmosphere. Optional Off/Full HD/4K visualization uses actual render dimensions, truthful measured levels and energy/accessibility controls.
- Direct streaming and a premium, top-level offline music library are equally essential. Preserve queue/order/edits/downloads under failures.

The user rejected the existing appearance. Existing screenshots are starting evidence, not acceptance. Avoid generic promotional headings, repetitive gradients competing with artwork, oversized empty panels, weak typography and default-blue actions everywhere. Maintain vivid character with intentional composition; do not reinterpret the brief as muted editorial minimalism.

## 2. Restart procedure

1. Read root/platform instructions, skills routing, this handover, [active work queue](POLISH_WORK_QUEUE.md), and the tail of [cross-platform coordination](MACOS_COORDINATION.md).
2. Inspect current Git/source state and live writers. Reconcile legacy iOS/shared ownership before assigning package edits. Preserve all existing work. At handover, repository content is largely **untracked**, so no frozen commit identifies the app.
3. Run skill integrity and document validation. Recheck toolchain/runtime/signing/device availability. September 27 environment and test logs are historical.
4. Discover native thread and runtime tools. Use two user-owned chats only when native tools are exposed. Otherwise use the two launch prompts and file mailbox; never type into the user's Codex composer or edit private chat storage.
5. The orchestrator records exact packet leases. The worker takes a ready independent packet and implements it. One driver owns app/simulator/audio/UI interaction. Review and integrate bounded changes frequently.
6. First wave: diagnose auth with the shared owner while independently correcting Mac composition and playlist/queue task flows. Unavailable live music is not a reason to stop clearly labelled fixture-based visual work.

The ready launch prompts are [orchestrator](../prompts/PRODUCTION_POLISH_ORCHESTRATOR.md) and [working chat](../prompts/PRODUCTION_POLISH_WORKER.md). Project configuration explicitly enables multi-agent mode and provides matching reusable agent roles. Configuration and subagents do **not** create sidebar chats. This handover session exposes no native `create_thread`/`send_message_to_thread` tools; no new sidebar chats are claimed.

Terry's final setup preference is **GPT-6.1 Sol / Ultra reasoning / Fast mode for all RevAMPed chats and agents**. Project defaults use `gpt-6.1-sol`, `model_reasoning_effort = "ultra"`, `service_tier = "fast"` and the Fast feature flag; reusable roles specify the same model/effort and inherit Fast from the project. The installed CLI accepts these settings. Verify the actual selection in each existing/new chat; no tool here has switched existing chats. Official references: [models](https://developers.openai.com/codex/models), [configuration](https://developers.openai.com/codex/config-reference), [multi-agent setup](https://developers.openai.com/codex/multi-agent), [Fast mode](https://developers.openai.com/codex/speed).

The orchestrator alone writes the active queue. Workers send native messages or individually owned files under `docs/polish/handoffs/`. On restart resume reconciled active work; P02 is the initial recommendation only while ready and unassigned. Legacy platform briefs preserve product context without changing assigned roles.

## 3. Current native implementation

This inventory was checked against source on September 30. This Mac document handover did not run apps or audio. Evidence remains dated September 27 except for the explicit September 30 fixture/build checks below; live and physical qualification has not been repeated.

The simultaneous iOS/shared handover supplied [a current-source addendum](evidence/IOS_POLISH_HANDOVER_AUDIT_2026-09-30.md), [setup validation](evidence/HANDOVER_VALIDATION_2026-09-30.md), and [delegated startup evidence](evidence/polish/ORCHESTRATOR_STARTUP_2026-09-30.md). Its fresh ArtworkKit fixture run passed **27 tests in two suites**, including gradient/tiny-speck regressions. Its Sol 6.1 / Ultra orchestrator/worker baseline records **both current iOS and Mac Provisional27 builds PASS**, with isolated build products and logs ending exit 0 on September 30. No app/UI/audio was launched. These establish fixture/compilation boundaries, not accepted appearance, live Plex, release 27.2 or physical qualification. No sidebar chat is implied.

| Area | Preserve existing implementation | Outstanding production work |
| --- | --- | --- |
| Mac shell | Native Xcode target; split workspace, sidebar, artwork collections, sortable multi-selection table, main/mini/EQ/command/profile windows and Settings | Full desktop continuity, keyboard/VoiceOver tasks, light/dark/contrast/transparency, narrow/wide windows, density/text sizing and polished complete states |
| iOS/iPad shell | Native five destinations, persistent player, hierarchical navigation, offline browsing, explicit DEBUG study | Refined actual compositions, iPad/window/keyboard/RTL matrix, user acceptance and physical glass evidence |
| Plex | JWT browser auth, Keychain, secure verified origins, resource tokens, paginated catalogs/read-only playlists, account/server error distinction, Home member/PIN flow | Protected-profile failure and PMS401 unresolved; full live browsing/playback, safe mutation APIs, ratings and progress/reporting qualification |
| Playback | One controller per process, authenticated range loader, local assets, queue/seek, sleep, EQ, history/undo subsets | Production gapless/fades, broad codec/use-case proof, recovery/endurance and physical routes; isolated transition research is not wired production continuity |
| EQ/routes | Shared 10-band DSP/preamp/bypass/headroom, factory/custom persistence, response curve, both apps' reachable profile controls; Mac real Core Audio output observer | Physical route/reconnect, streamed/downloaded measurements, extreme combined processing, parameter smoothness and full native interaction/layout qualification |
| Local playlists | Durable occurrence-aware local journal/editor/undo, collage gallery, Mac metadata suggestions, local queue save, native JSON import/export | Remote Plex editing/sync/conflicts, destination search/recent/pinned choices, explicit queue-save inclusion, ordered matched import preview, M3U/reconciliation |
| Offline | Foreground Original download, integrity/retention/leases, retained artwork; top-level music destinations | Artist/playlist completeness, snapshots, Ready/Partial/quality filters, actionable Transfers, durable scheduler/background/resume, lower renditions/cache/bulk storage |
| Artwork/atmosphere | Account-scoped bounded artwork cache and shared palette extraction; intentional navigation/current-track palette facade | Freshness/provider/override evidence, clear browse-vs-playback precedence, all-scene semantic application, complete persistent settings |
| Visualizer | Shared renderer with native measured 1080p/2160p GPU probe evidence; iOS entry; Mac `MacVisualizerView` source | **Mac has no scene/command/caller** at handover. Wire it; validate actual window lifecycle/dimensions/energy. No fake spectrum or physical4K claim |
| System surfaces | iOS MediaPlayer, remote commands, intents/entities, static widget, CarPlay templates; Mac three transport intents | Mac Now Playing/media keys, track/playlist entities and widget extension; richer widgets and actual installed invocation; physical iOS Lock Screen/CarPlay/signing |

Do not repeat obsolete claims in [the older Mac parity audit](evidence/MACOS_FEATURE_PARITY.md): shared EQ migration/output observation, reachable EQ profile sheets, native Mac JSON transfer and local queue-save presentation now exist. Conversely, file membership does not establish a reachable feature. The new Mac visualizer is a concrete example.

## 4. Immediate blocker: own protected Plex Home profile

Last recorded live observations on Mac:

- Plex Web showed **218 albums** on PLEX_ATLAS. Empty content is disproved.
- Retained account `/api/v2/user` returned **200**, identity matched; resources returned **200** with selected server and grant; Home discovery returned **200** and the native picker showed five real members.
- The documented token/client headers matched the retained resource/device internally; server HTTP Date was within 60 seconds of device time.
- Both `/library/sections/all` and canonical `/library/sections` returned **401** at the identity-verified secure local origin. Resource token was JWT-shaped and equal to the account token in this observed owned-server case. Changing the path alone did not fix it.
- Unauthenticated PMS identity reported `1.43.4.10903-e5521bd8c`. Version alone does not prove JWT verification works.
- User reported **“pin isn't working”** and **“It showed an error”** for their protected profile. System logs contained **201→401** sequences around selection. Endpoint assignment is inferred from timing; these are not explicit per-endpoint adapter results.

Highest-priority hypothesis: Home switch may succeed, then follow-up identity verification fails. Pinned python-plexapi verifies the returned credential at `https://plex.tv/api/v2/user`; current source calls the JWT account host `https://clients.plex.tv/api/v2/user`. Credential/host compatibility needs bounded evidence and host-sensitive fixtures; it is **not a verified root cause**. The latest mailbox says the shared Plex owner received the finding and is investigating. Current source still maps follow-up verification401 to `homeUnlockRejected`, so messaging can incorrectly suggest a bad PIN.

Required corrective work:

1. Shared owner distinguishes directory, explicit switch, returned identity verification, resource discovery and PMS access stages using sanitized status/category evidence.
2. Verify official/pinned host and credential semantics; add cancellation/identity/host fixtures. No speculative key rotation, new PIN loop, secret query fallback or silent owner-token bypass.
3. Mac/iOS show a safe stage-specific error. The picker now prefers sanitized service text and has a generic fallback; backend error separation remains necessary.
4. Migrate retained browser authorization into explicit profile selection before prior-profile catalog/queue/navigation restoration. iOS has source for this change; Mac needs reconciliation of its legacy-restoration path.
5. Check cancel/reopen, successful close, stale queued commands/download callbacks and deep-navigation isolation. Verify the selected identity before loading scoped content.
6. Once the correction is concrete and reviewable, ask the user to select their profile and enter the PIN **only in the native app**. No PIN/token in chat, logs or screenshots. Reuse authorization; do not ask for repeated retries before correction.
7. Prove library browsing and first real audio separately. Establish secure protected-profile offline cold-launch behavior: the current in-memory profile token/cold-lock policy cannot yet satisfy the complete offline journey.

Evidence: [connection/profile record](evidence/MACOS_CONNECTION_AND_PROFILE.md), [mailbox](MACOS_COORDINATION.md), [PlexKit source contract](../packages/PlexKit/README.md). The isolated diagnostic copy under ignored `.build/macos-auth-probe` is historical tooling, not a production alternative or a guaranteed available handoff asset.

## 5. UI/GUI work that must actually ship

### Composition and identity

- Create a consistent family of native listening/library/playlist/offline/player screens with artwork as primary content and one deliberate atmosphere. Define typography, spacing, content widths, density, functional glass and motion tokens.
- Recovery states should lead with the person's current account/profile/server, concise explanation and the useful next action. Remove the persistent 205-point promotional hero from locked/error states; retain a compact vivid first-run welcome.
- Compact the empty-playlist starter, put Create/Import beside the explanation, and reveal collection content sooner. A useful starting direction is a roughly760-point maximum content width,96-point art and20-point heading; validate rather than treating these as universal constants.
- Let album artwork dominate Home. Reduce competing ribbon decoration, overly large headers and excess padding. Use actual artwork palette; keep covers unchanged and text/status semantic.
- Capture active and inactive Mac windows separately. Prior dim captures do not establish poor active contrast. Light/dark and accessibility are full designs, not afterthoughts.

### Playlists and easy addition

- One native reusable destination picker: search, recent/pinned destinations, in-context creation, selected count, ownership, local/Plex/smart distinction and explicit repeated-song choices.
- Songs, selected songs, whole albums and playlists should expose Play Now/Next/Later, Add to Playlist and Download where supported. iOS track actions currently lack several of these shortcuts.
- Preserve duplicate occurrence identity and saved manual order through filter/sort/reorder/undo. Drag is an accelerator with keyboard/VoiceOver alternatives.
- Suggestions explain artist/genre/history/rule reasons, respect indexed scope and missing facts, and add only on an explicit action. Mac currently uses metadata reasons; iOS has no equivalent suggestion flow. Do not label alphabetical/prefix shelves as personalized recommendations.
- Remote edits require immediate durable local intent, pending/failed/conflict presentation and bounded reconciliation. The current local editor is not Plex synchronization.

### Up Next, player and native continuity

- Preserve Mac Current/Next/Later structure; add genuine completed history, shuffle/repeat, selected-range movement and native drag insertion. “Earlier in Queue” is not listening history.
- Saving a queue previews exact order/repeats and offers current/upcoming/history inclusion and chosen destination semantics. Replacement/clear consequences must be clear and undoable.
- Bring iOS grouping/action parity through native touch/keyboard layouts. Preserve queue and browse selection across windows, tab changes, background, errors and relaunch; no surprise autoplay.
- Complete system media, mini-player, focus/menu/command-search parity using the single controller and one command registry.

### EQ, atmosphere and visualizer

- Preserve the actual native EQ backdrop: `NSVisualEffectView(.hudWindow, .behindWindow)` with transparent/full-size native chrome exists. Verify colour continuity/titlebar, focus, inactive states, numeric control readability and reduced transparency over actual bright/dark desktop/content backdrops.
- Keep shared EQ profiles as the only persistence/DSP authority. Mac's legacy preferences are migration input, not competing ongoing storage. Output identity does not establish physical sample rate or endpoint fidelity.
- Wire the Mac visualizer singleton scene/menu/command/player affordance. Off defaults to no renderer; explicit Full HD/4K uses requested versus completed-buffer dimensions; paused/Reduce Motion can show a still; failures require explicit retry, no hidden downgrade.
- Define selected-album versus playing-track palette precedence. Stop stale account/selection completions. Inspect mini-player/auxiliary scenes, not only Home.

### Offline, settings and required intelligence

- Downloads must browse Albums/Artists/Playlists/Tracks with artwork/search/filter/details and saved snapshot freshness. Transfer jobs belong in a supporting actionable surface.
- Full settings expose real playback modes/fades/loudness/EQ, independent stream/cache/download quality, network/cache budgets, storage, privacy/history, bookmarks, sleep, atmosphere/motion and Mac text/density. Controls need actual behavior and persisted state.
- Finish smart collections, lyrics/credits with local/provider provenance and useful absent states, private statistics/bookmarks, advisory library health, storage suggestions and native automation. Do not replace missing behavior with disabled buttons.

## 6. Complete feature ledger

Every row below is an essential v1 gate. Source subsets are not gate closure.

| Gate | Current subset | Finish and qualify |
| --- | --- | --- |
| FE01 loudness | No gain/provenance pipeline found | Off/Track/Album/Automatic, precedence, missing analysis, peak/EQ/fade interactions |
| FE02 sleep | Both duration/boundary/cancel paths | Stream/download, seek/pause/queue changes, background/overlap stop |
| FE03 queue | Undo/restore subsets; iOS shuffle/repeat/history | Snapshot full state, true Mac history, named sessions, crash recovery |
| FE04 save queue | Both local save flows | Exact inclusion/order preview, update destination, durable remote publication |
| FE05 smart collections | iOS cached-rule subset; Mac suggestions | Mac rule workspace, quality/history rules, unknown values and truthful scope |
| FE06 lyrics | No integrated parser/domain/UI found | Embedded/local permitted plain/timed data, identity/provenance, offline/absent/error |
| FE07 credits/editions/discs | Stable groups and disc/track sort | Contributor/edition models, attribution and deliberate disc presentation |
| FE08 private stats | Shared storage, no qualifying-play producer | Deduplicated listened-time events, seek/retry, pause/retention/reset/export/UI |
| FE09 bookmarks | Shared exact-part store; reachable app flow absent | Add/edit/list/remove, explicit validated resume, rendition/version identity |
| FE10 import/export | Both native JSON; Mac preview counts/unresolved | Complete ordered matched preview, M3U, unresolved reconciliation, remote recovery |
| FE11 health | No reachable report | Read-only scoped findings, uncertainty and deliberate repair; no auto-delete |
| FE12 Mac commands | Menus/Cmd-K/focused playback, eight fixed palette actions | Authoritative registry, playlist/view/search actions, focus/keyboard/drag tasks |
| FE13 intents | iOS entities/six actions; Mac three transport actions | Mac entities/Downloads; installed voice/Shortcuts execution and fault states |
| FE14 widgets | iOS static launch widget; Mac absent | Real bounded snapshots/actions, account/redaction/stale states, both targets |
| FE15 Lock Screen | iOS native metadata/artwork/commands source | Physical locked streaming/offline, interruption/seek/skip/artwork correctness |
| FE16 route profiles | Both reachable; Mac actual observer/shared migration | Reconnect/exact/category/default/session restoration and physical route tests |
| FE17 storage | Accounting/manual removal subsets | Unique reclaimable-byte preview, shared pins/leases/cache safety, suggestions |
| FE18 appearance | Appearance/palette/motion subsets | Complete options, cross-window persistence, text/density, full legibility/energy |

Also release-essential: protected Home auth, remote playlist/rating correctness, broad non-DRM coverage, true gapless/fades, premium offline library, lower supported renditions/cache, full EQ, CarPlay and the explicit visualizer amendment.

## 7. Engineering risks and production qualification

- `Rating` currently accepts 1–10 only: present zero versus absent is unresolved. Define source/server write-clear semantics deliberately.
- `QueueSnapshot` stores entries/currentID/position, omitting repeat/shuffle/history/sessions.
- `AuthorizedMediaLoader.fill` computes requested-end before handling all-to-end. Retained total length is not an ETag/Last-Modified entity validator; same-size replacement can threaten range consistency. Reproduce/fix with meaningful fault fixtures.
- Equal-count concurrent playlist edits can evade count checks during pagination; ordered remote snapshot/reconciliation needs evidence.
- LibraryStore is atomic versioned JSON, not a demonstrated production-scale indexed database. Profile representative catalogs/playlists before redesigning storage. Mac index regroup/sort on query change is a candidate, not an observed hitch.
- Earlier resource-path persistence warning must be qualified: LibraryStore now rejects unsafe paths before persistence. Review ingress and errors without claiming a reproduced current credential leak.
- Offline protected-profile startup is unresolved. Preserve account isolation while designing an explicit secure offline authorization policy; don't bypass protection to pass a test.
- iOS playback currently uses local URLs without acquiring store leases. Protect current/prepared/overlapping media before removal, replacement or cache eviction; qualify download and streaming handoffs.
- The visualizer enable flag is process-global: one consumer can disable another. Introduce requester aggregation through the single authority and qualify two-window lifecycle/meter shutdown.
- Source tree is not a release identity. Preserve/reconcile untracked files, establish an authorized recoverable baseline and bind evidence to actual source/build hashes or a commit.

The orchestration chat maintains a complete gate ledger referencing ACCEPTANCE/SETTINGS/FE contracts. Every result states source/build identity, OS/SDK/device/runtime, dataset, commands/interactions, expected/actual result, fixture/live scope and physical limitations. Never sum package test counts into a release claim.

Qualification waves:

1. Current baseline and auth fault/isolation checks; no destructive live mutations.
2. Native full task matrix: populated/empty/loading/error/offline/partial; bright/dark/monochrome/missing art; light/dark/system/contrast/transparency/motion; long text/RTL; Mac keyboard/VoiceOver/minimum/wide/multiwindow; iOS Dynamic Type/iPad/rotation/keyboard.
3. Playlist/outbox faults on fixtures and an explicitly designated disposable live playlist. Verify repeats/order/external edits/ambiguous completion/restart; never use valuable playlists destructively.
4. Actual streaming/local/offline cold start, corrupt/low-disk/removed media, range/drop/retry/seek, route/interruption, transitions/loudness/EQ measurement and two-hour endurance.
5. Representative large-catalog/playlist scrolling, search, memory/CPU/energy/Instruments traces. Set and record budgets before judging improvements; use bounded representative datasets.
6. Installed intents/widgets, native Mac media keys, physical iOS Lock Screen, CarPlay entitlement/simulator/head-unit, personal signing and intended27.2 runtime. External missing inputs block only dependent proof; implementation continues.
7. Security/dependency/license/signing/distribution review, data migrations/recovery, user acceptance and final required-gate adjudication. Production status remains OPEN until all required outcomes are supported.

## 8. Entrypoints, commands and evidence

Native projects: [Mac](../apps/macos/RevAMPed.xcodeproj/project.pbxproj), [iOS](../RevAMPed.xcodeproj/project.pbxproj). Shared packages: Domain, PlexKit, PlaybackKit, LibraryStore, ArtworkKit and DesignSystem. Mac `.xcodeproj` uses synchronized Sources membership; iOS explicit target membership must be checked for new files.

```sh
python3 scripts/bootstrap_skills.py --check
python3 scripts/validate_pack.py
xcode-select -p
xcodebuild -version
xcodebuild -showsdks
xcrun swift --version
sw_vers
xcrun simctl list runtimes
xcrun simctl list devices available

scripts/build_macos.sh Provisional27
scripts/run_macos.sh Provisional27
scripts/build-ios.sh build

swift test --package-path packages/RevAMPedDomain
swift test --package-path packages/PlexKit
swift test --package-path packages/LibraryStore
swift test --package-path packages/ArtworkKit
swift test --package-path packages/PlaybackKit
```

Run only relevant checks for each packet, then integration checks. Coordinate package build paths/processes with other writers. Opt-in native audio tests can exercise audio infrastructure; review their documented environment and coordinate the runtime driver first. Do not copy an old simulator UUID without rechecking availability.

Historical Mac `artifacts/macos/build-profiles.log` records **Provisional27 PASS**. The user interacted with the real profile picker, but own protected unlock failed. `build-release.log` records the installed SDK's deployment-range failure for Release27_2; do not lower the release requirement. September 27 toolchain: Xcode 27.0, Swift 6.4, SDK 27.0, Mac host 27.2; recheck it now.

Useful records: [iOS progress](evidence/IOS_PROGRESS.md), [Mac parity](evidence/MACOS_FEATURE_PARITY.md), [Mac Plex review](evidence/MACOS_PLEX_REVIEW.md), [Mac audio review](evidence/MACOS_AUDIO_REVIEW.md), [Playback validation](../packages/PlaybackKit/VALIDATION.md), [visualizer probes](../packages/DesignSystem/VISUALIZER_VALIDATION.md), [codec audit](CODEC_DEPENDENCY_AUDIT.md), [UI research](UI_GUI_RESEARCH.md).

The iOS DEBUG study uses 18 invented tracks sharing a 12-second mono WAV, nine retained copies and synthetic playlist/queue data. Real downloads are refused there. Mac fictional sample browsing has no real sample playback. Keep fixtures clearly labelled, separate from the user's store, and out of production defaults. These prove layout/interaction only.

## 9. Session delivery and next owner

The September 30 handover updates root/platform guidance and skill routing, adds explicit project multi-agent configuration/reusable roles, and supplies two launch briefs plus a dependency-aware queue. The separate delegated provisional builds above are the only fresh app-build evidence cited. No sidebar-chat creation tool is exposed in this session. No new sidebar chats, live unlock, feature completion or production release is claimed. [Mac handover verification](evidence/MACOS_POLISH_HANDOVER_CHECKS_2026-09-30.md) records the documentation/configuration checks and independent review.

The next orchestrator should reconcile any active evidence/implementation work first, then begin P00 if still pending, reconcile shared auth ownership and assign P02 only if ready and unassigned. The working chat should resume its reconciled active lease or implement P02 after assignment, then continue ready packets and return reviewable evidence. Neither role should repeatedly ask Terry to confirm authorized local work.
