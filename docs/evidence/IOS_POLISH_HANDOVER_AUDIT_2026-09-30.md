# Production-polish handover — iOS/shared source addendum

Prepared **2026-09-30** from two independent read-only source audits. This supplements [the consolidated handover](../PRODUCTION_POLISH_HANDOVER.md); [POLISH_WORK_QUEUE.md](../POLISH_WORK_QUEUE.md) is the sole active assignment board. No product source was edited in this handover session.

## Source and evidence boundary

- Workspace `/Users/terry/Documents/ChatGPT/RevAMPed`, branch `codex/ios-foundation`: **no commits**, implementation/document trees untracked. Preserve this checkout; new worktrees/clones would omit source until an intentional checkpoint. Do not clean/reset work or stage private/artifact trees indiscriminately.
- The retained iOS integration build PASS ended2026-09-27 around07:05:10. AppModel migration/lifetime, account-keyed navigation, ListeningViews/PlayerViews redesign and palette clustering came afterward. Retained Mac profile build also predates the clustering change.
- `artifacts/screenshots/before-redesign-current-light.png` is the rejected normal iPhone render. No later screenshot qualifies the redesign. New hero/player use `PrismArtworkField`; the player forces dark and needs review against Light/Dark/System semantics. Preserve these changes and earlier largest-text fixes, then build/render current light/dark/iPhone/iPad/AX source.
- **Fresh PASS:** `swift test --package-path packages/ArtworkKit`: **27 tests in two suites**, including continuous gradient beside flat dark background, tiny-speck rejection, monochrome/alpha and account/cache/refresh fences. The original log (`artifacts/handover-artwork-tests.log`) is absent from the December recovery. The result above is the historical report. This qualifies the fixture algorithm, not app contrast/energy or live artwork.
- Skill integrity **PASS:29 locked trees**. No vendored skills changed. Xcode version still reports27.0 `27A5252f`; rebaseline SDK/runtime/signing/device availability before dependent qualification.
- **Fresh integrated compilation PASS:** delegated PP00 built current iOS and Mac Provisional27 source on September 30 with isolated derived data. Both exit 0; iOS has two asset-catalog trait warnings. [Exact startup evidence](polish/ORCHESTRATOR_STARTUP_2026-09-30.md). This closes the earlier source-after-build uncertainty only for provisional compilation; accepted appearance, runtime, live Plex and required 27.2 release qualification remain open.

## Current findings to retain

| Finding | Scope and next evidence |
|---|---|
| Home-issued credential host | `selectHomeMember` still verifies at clients.plex.tv/api/v2/user, and its fixture expects that host. Pinned helper uses plex.tv/api/v2/user. Switch201→verification401 is inferred timing evidence, not a solved PIN failure. Separate switch denial from verification-stage failure before asking for retry. |
| Protected offline cold start | Effective credentials are memory-only; cold Home launch requires online selection. This cannot yet satisfy the offline journey. Establish an explicit secure policy without bootstrap bypass or plaintext PIN persistence. |
| Mac old-authorisation migration | Mac startup can restore bootstrap identity when an older record lacks the Home flag. iOS now gates before restore. Verify both platforms including protected owner, cancel/expiry, retained details/windows and late responses. |
| Persisted path ingress | Plex wire mapping still length/control-validates Part.key and copies thumb directly. LibraryStore has rejection defenses; review adapter normalisation and failure handling without claiming a reproduced current credential leak. Authorised origin and secret-free exports remain separate invariants. |
| Rating zero/unset | Domain permits1…10 and mapper drops explicit0. Establish raw0/clear semantics before writes; preserve absence distinctly and prove half-star round trip. |
| Playlist pagination | Equal-count external reorder can mix snapshots. Bound coherent-read/reconciliation without invented server transactions. |
| Range arithmetic/representation | Media loader adds offset+length before all-to-end handling and lacks entity-validator continuity across chunks. Add overflow/all-to-end and changed-representation fault proof. |
| Playback leases | iOS uses localURL without acquiring store leases. Protect current/prepared/overlapping assets before removal, replacement or cache eviction. |
| Multiple visualisers | Process-global setVisualizationEnabled(Bool) allows one window to disable another. Add requester aggregation and a two-consumer lifecycle regression. |
| Mac visualiser reachability | MacVisualizerView has no scene/menu/view caller. Wire and qualify real Off/default, both dimensions and window lifecycle. |

These are source findings requiring scoped implementation/checks. Audit agents performed no credential access, live requests, remote mutations or UI driving.

## Mandatory continuation

Retain one auth/player/queue/EQ/store/artwork authority. Complete remote playlist/rating outbox/reconciliation/conflicts; actual queue-integrated gapless/encoded trim, Smart/manual render-clock fades, loudness and broad codecs; durable transfers/resume/lower renditions/Wi-Fi cache/leases/snapshots/storage; smart mixes, permitted lyrics/credits, qualifying history/stats, version-aware bookmarks, bounded M3U/unmatched imports and health suggestions. Local editing/JSON or a tested PreparedPCMSequence are foundations, not completed Plex sync/gapless.

Mac shared EQ/output observation and native JSON import/export already exist despite older parity rows. Mac media keys/Now Playing and WidgetKit target remain missing. Actual installed intents/widgets, physical locked iPhone, CarPlay/signing, vivid accepted screens and full accessibility/performance/energy evidence remain open. Keep every **FE01–FE18**, **S01–S19**, Acceptance gate including **LS01–LS03**, and the visualiser amendment visible with scope/owner/proof; never sum package tests into release readiness.

## Reusable verification

Use the exact current developer directory/runtime under one runtime driver; choose checks appropriate to the packet. No need to repeat expensive suites for documentation changes.

```sh
python3 scripts/bootstrap_skills.py --check
python3 scripts/validate_pack.py
scripts/build-ios.sh build
scripts/build-ios.sh test
scripts/build_macos.sh Provisional27
swift test --package-path packages/RevAMPedDomain
swift test --package-path packages/PlexKit
swift test --package-path packages/LibraryStore
swift test --package-path packages/ArtworkKit
REVAMPED_RUN_PLAYER_TAP_TEST=1 swift test --package-path packages/PlaybackKit
zsh apps/ios/Collection/Tests/run-collection-checks.sh
zsh apps/ios/Integrations/Tests/run-bridge-checks.sh
bash packages/PlaybackKit/Research/Meter/run_probe.sh
REVAMPED_METER_TSAN=1 bash packages/PlaybackKit/Research/Meter/run_probe.sh
```

Run xcodegen only for project membership/spec changes. iOS build defaults to Provisional27, ad-hoc signing and iPhone UUID523617F4-0F62-4ABD-9A85-7D67D024E2B3; override REVAMPED_SIMULATOR_ID. Historical iPad UUID8692586D-A27F-42EB-A568-9FDEDA79B9A5. Runtime names alone cannot distinguish the two observed27.0 builds. Historical Mac Release27_2 **FAILED** on the installed27.0 SDK.

Retained UI: `ios-design-tests-01.xcresult` two tests PASS; `ios-accessibility-tests-02.xcresult` largest-text test PASS, both before latest rewrite. Visualiser-resolution/Off test exists without retained execution. Native Mac GPU probes prove actual1920×1080/3840×2160 drawables; preserve cited temporary harness/images if available. Meter optimized/TSan proof is separate from physical/nonzero playback fidelity.

## Model and thread setup

User: **“all chats sol6.1 ultra fast”**. Project and roles use `gpt-6.1-sol`, `model_reasoning_effort="ultra"`, `service_tier="fast"`; Fast maps to priority. Do not substitute Astra Ultrafast or reduce reasoning. Official sources: [configuration](https://developers.openai.com/codex/config-reference/), [speed](https://developers.openai.com/codex/speed/), [subagents](https://developers.openai.com/codex/multi-agent/).

This session has no native create_thread/send_message/model-update tool. Available collaboration creates delegated agent threads; files and config do not create independent sidebar chats or change an already-open composer's selection. Both complete starter prompts and the two consolidated reusable roles are ready. Keep one work queue and one writer per file across the simultaneous platform handovers.
