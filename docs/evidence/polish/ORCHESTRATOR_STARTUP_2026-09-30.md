# Production-polish delegated orchestration startup

Prepared 2026-09-30 in `/Users/terry/Documents/ChatGPT/RevAMPed`.

This is the bounded PP00 startup sub-packet of P00 in the [active work queue](../../POLISH_WORK_QUEUE.md). It starts real delegated orchestration/working collaboration and verifies the handover. It does not close P00's runtime matrix or production polish.

## Actual roles and ownership

| Role | Actual delegated identity | Startup ownership | State |
| --- | --- | --- | --- |
| Integration parent | `/root` | Project model/role defaults and its unique audit/evidence paths; coordinates the concurrent Mac handover owner | ACTIVE |
| Startup orchestrator | `/root/polish_orchestrator` | This report only | INTEGRATED; bounded startup evidence reviewed |
| PP00 worker | `/root/polish_orchestrator/polish_worker_pp00` | `WORKER_BASELINE_2026-09-30.md`, the two current build logs and isolated derived-data paths listed below | INTEGRATED; owned baseline saved and reviewed |
| Concurrent Mac handover owner | Parent-coordinated existing chat; identity is not visible in this delegated tree | Main handover, AGENTS/skills guidance and assignment queue | Ownership retained; no transfer inferred |

The orchestrator and worker were spawned with `gpt-6.1-sol` and `ultra` reasoning. The user requested Fast; the host exposes the priority service tier. These are actual delegated agent threads, not newly created user-owned sidebar chats. No native sidebar-chat creation is claimed. Configuration cannot change an already-open chat's composer selection.

The worker was explicitly instructed to preserve the unborn/untracked checkout, avoid source fixes/project regeneration, use isolated build products, and perform no app launch, simulator boot, UI focus, playback, screenshots, credentials or live Plex. There is no runtime driver in this startup wave.

Owned worker output:

- [Worker baseline](WORKER_BASELINE_2026-09-30.md)
- [iOS build log](../../../artifacts/handover-current-ios-build.log)
- [Mac build log](../../../artifacts/macos/handover-current-build.log)
- `artifacts/handover-current-ios-derived-data/`
- `artifacts/macos/handover-current-derived-data/`

## Handover reconciliation

Read root AGENTS and skill routing, [production handover](../../PRODUCTION_POLISH_HANDOVER.md), [queue](../../POLISH_WORK_QUEUE.md), [iOS/shared addendum](../IOS_POLISH_HANDOVER_AUDIT_2026-09-30.md), current launch prompts and the tail of `docs/MACOS_COORDINATION.md`. Applied project-local Swift development guidance; consulted SwiftUI specialist, SDK 27 and Plex integration entrypoints for the source findings. The worker loads the platform routing and build baseline.

`git status --short --branch` confirms `codex/ios-foundation` has no commits and the implementation trees remain untracked. A new worktree would omit this implementation until an intentional source checkpoint/transfer. No checkout operation was performed.

Legacy ACTIVE rows in `docs/WORK_PACKETS.md` are historical claims requiring reconciliation; their dates do not prove the owners are idle. The visible delegated tree proves only this parent/orchestrator/worker relationship and completed read-only auditors. It cannot prove the concurrent Mac chat or prior product writers inactive. This report proposes future exact leases; it does not grant shared-package ownership or change the board.

## Fresh environment and build evidence

The worker reports skill integrity **PASS**: 29 locked trees, `python3 scripts/bootstrap_skills.py --check`, exit 0. No vendored skill changes or installs.

Fresh environment: host macOS 27.2 (`26B5091g`), selected Xcode-beta 2 / Xcode 27.0 (`27A5252f`), Swift 6.4, installed iOS/simulator/macOS SDKs 27.0. The required 27.2 release target remains unchanged. A Provisional27 build cannot qualify it.

| Check | Current result | Scope |
| --- | --- | --- |
| Current iOS Provisional27 build | PASS; exit 0 | Existing Xcode project, isolated derived data; finished 05:49:17 UTC in 20.009s |
| Current Mac Provisional27 build | PASS; exit 0 | Existing native Xcode project, isolated derived data; finished 05:49:18 UTC in 21.310s |
| ArtworkKit fixture suite | Existing fresh PASS retained | 27 tests / two suites at `artifacts/handover-artwork-tests.log`; intentionally not rerun |
| Native UI, simulator execution, live Plex, physical audio/Lock Screen/CarPlay | NOT RUN | Outside this startup packet |
| Required 27.2 SDK release qualification | BLOCKED | Selected installed SDKs are 27.0; no release build is newly claimed |

Both compile-only builds started at 05:48:57 UTC. The orchestrator independently inspected log headers, completion markers, exit-code footers and diagnostic searches. There are no source errors in either log. iOS has two asset-catalog warnings: `Prism.xcassets` and `Assets.xcassets` could not get the trait set for `iPhone19,2` with version 27.0; no source line was supplied. Mac has no `warning:`/`error:` diagnostic. Its explicit note disables hardened runtime for ad-hoc signing. Both use Sign to Run Locally; this is not distribution/signing/security qualification.

Exact build commands, from the repository root:

```sh
xcodebuild -project RevAMPed.xcodeproj -scheme RevAMPed-Provisional27 -configuration Provisional27 -destination 'platform=iOS Simulator,id=523617F4-0F62-4ABD-9A85-7D67D024E2B3' -derivedDataPath artifacts/handover-current-ios-derived-data CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- build
xcodebuild -project /Users/terry/Documents/ChatGPT/RevAMPed/apps/macos/RevAMPed.xcodeproj -scheme RevAMPedMac -configuration Provisional27 -destination platform=macOS,arch=arm64 -derivedDataPath /Users/terry/Documents/ChatGPT/RevAMPed/artifacts/macos/handover-current-derived-data build
```

The worker fingerprinted 116 selected Swift/build input files before and after compilation: both aggregate SHA-256 values equal `053349e2a5e36f2c17b7b853287f76a33803d3fad9c85e91a4b25aad0698b863`. This bounded fingerprint is not a committed repository identity or a complete asset manifest. The saved [worker handoff](WORKER_BASELINE_2026-09-30.md) records its selection/method, retained product hashes and shutdown destination state; the orchestrator reviewed that report against both logs. No extra suites were run.

## Independently confirmed source findings

1. **Protected Home verification error conflation remains.** `packages/PlexKit/Sources/PlexKit/PlexClient.swift:118` sends the returned selected-profile token through `accountRequest`, whose base is `https://clients.plex.tv`. Authentication/forbidden follow-up failures become `homeUnlockRejected` at lines 120/122; `WireModels.swift:33` instructs the user to check the PIN. `ProtocolTests.swift:595` still expects `clients.plex.tv`. The pinned helper's different verification host and historical inferred switch201→401 sequence make host compatibility a hypothesis requiring evidence, not a verified root cause. Switch denial, verification failure and subsequent PMS denial must be separate stages before requesting another native PIN attempt.
2. **Mac legacy-profile migration remains incomplete.** `apps/macos/Sources/App/MacAppModel.swift:131` restores `restoredAccountID()` directly before the explicit Home gate. With an older credential lacking the Home flag, shared `restoredAccountID()` returns the bootstrap account. iOS `apps/ios/Composition/AppModel.swift:150` explicitly enters selection when authorization exists without an in-memory verified profile. Mac requires the equivalent deliberate migration and account/window isolation checks.
3. **Mac visualizer remains unreachable.** A search of `apps/macos/Sources` finds `MacVisualizerView` only at its declaration. `RevAMPedMacApp.swift` declares library/mini/EQ/command/profile scenes, with no visualizer scene or menu. Native renderer probe evidence does not close integrated app reachability/lifecycle.

The full [addendum](../IOS_POLISH_HANDOVER_AUDIT_2026-09-30.md) retains protected offline cold-start, persisted path ingress, zero/unset rating, equal-count playlist pagination, range arithmetic/entity continuity, playback lease and multi-consumer visualization findings. Those are not discarded or marked fixed by this startup.

## Next proposed leases

These are proposals for the parent and queue owner, pending actual owner reconciliation. They are not ACTIVE file grants.

| Packet | Exact candidate paths | Inputs/invariants | Required close evidence |
| --- | --- | --- | --- |
| P01.a / immediate shared auth | `packages/PlexKit/Sources/PlexKit/PlexClient.swift`, `WireModels.swift`, `packages/PlexKit/Tests/PlexKitTests/ProtocolTests.swift`, bounded auth research/evidence path | Reconcile existing PlexKit owner; preserve bootstrap/profile/server separation, body-only secure PIN, cancellation and no secret-query fallback | Host/stage-sensitive synthetic fixtures, expected identity/cancellation tests; sanitized native live selection later under one driver |
| P01.b / Mac integration | `apps/macos/Sources/App/MacAppModel.swift` and a separately agreed bounded fixture/check path | Stable P01.a public error contract, shared Home session API, Mac facade owner reconciliation | Old record migration, no bootstrap library restoration, cancel/reopen/late result and retained window/navigation isolation |
| P02 / independent Mac composition | `apps/macos/Sources/Views/MacBrowseDestinations.swift`, `MacVisuals.swift`, `MacCollectionViews.swift` | Reconcile Mac view owner; freeze model/DesignSystem APIs; retain actions, semantic contrast, artwork pixels and scope facts | Provisional build, bounded independent review and active/inactive native light/dark/minimum/wide/accessibility task captures under one reserved driver |

P02 can proceed independently of auth once its lease is recorded. The locked/error and fixture compositions remain useful review targets even before live music succeeds. Shared audio/sync/store work begins only under one reconciled owner per package and stable inputs.

## Integration boundary

No product source, project, main queue, guidance or other agent's report was modified by this orchestrator. All first-release gates remain open at their existing status, including FE01–FE18, offline, real remote playlist/rating recovery, codec/gapless/fades/EQ qualification, actual Mac parity, iOS physical Lock Screen/CarPlay and required target-runtime/signing evidence. The obtained passing compilation establishes only the stated provisional build boundary.

PP00's bounded startup is complete: real delegated roles ran current source/toolchain checks and both provisional native builds, preserved the checkout and returned reviewable evidence. The parent independently reviewed the worker report and confirmed both success markers/diagnostics; it retains integration authority. Broader P00 runtime/ownership work and every production packet continue through the acknowledged main queue owner.
