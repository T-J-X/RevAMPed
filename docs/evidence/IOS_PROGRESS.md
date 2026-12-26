# iOS implementation evidence — 2026-09-27

This is an in-progress implementation record. The complete first-release contract in ACCEPTANCE.md, SETTINGS_AND_PLAYBACK_SPEC.md and FEATURES_AND_OPTIONS.md remains required. No whole gate is closed merely because its package has tests.

## Exact environment

- Selected Xcode: `/Applications/Xcode-beta 2.app/Contents/Developer`, Xcode 27.0, build `27A5252f`; Swift 6.4 `swiftlang-6.4.0.33.1`.
- Host: macOS 27.2 `26B5091g`, arm64. Host OS is not an iOS SDK.
- iOS SDK: 27.0 `24A5422a`. Requested 27.2 SDK/runtime unavailable.
- iPhone 18 Pro simulator: `523617F4-0F62-4ABD-9A85-7D67D024E2B3`, actual iOS 27.0 runtime `24A434` (read from SIMULATOR_ROOT). Another installed 27.0 runtime has a different build and is not interchangeable evidence.
- iPad Pro 13-inch (M5): `8692586D-A27F-42EB-A568-9FDEDA79B9A5`, actual runtime to be captured separately with its visual run.
- No attached physical device or usable signing identity/provisioning profile was found. Simulator ad-hoc signing uses simulator-only Keychain entitlements; it is not a distributable personal-install identity.
- Native project separates `Provisional27` (deployment 27.0) from intended `Release27_2` (deployment 27.2).
- No MCP capabilities are callable in this session. Xcode CLI, simctl and XCUITest provide actual build/runtime evidence.

## Implemented subsets

| Area | Implementation / evidence | Mandatory remainder |
|---|---|---|
| Domain | Account/server/library/media identities, duplicate-safe occurrences, separate source quality and bounded shared artwork colours; 4 host tests passed | Complete missing/unavailable occurrence presentation |
| Plex | Current public JWT PIN auth, atomic Keychain, bounded HTTPS, verified server identity, paginated catalog/playlists, Original direct-play decision, explicit Home profiles and transient PIN unlock; current fixture evidence is recorded in PlexKit/README.md | Live account/server qualification, writes/ratings/timeline, transcode capability negotiation |
| Playback | Single native player, secure range loader, local files, queue/repeat/shuffle/undo/history/restore, sleep timer, ten-band native tap DSP, persistent EQ/output profiles and opt-in actual PCM levels; 44 host tests passed before requester-lifetime follow-up | Measured true gapless and smart/manual fades; broader codec and streaming matrix; endurance and physical output |
| Offline | Atomic catalogs/manifests, verified bytes/hash/playability, retention accounting, corruption recovery, real foreground Original download; 14 host tests passed | Background transfer/resumption, durable multi-job scheduler, lower profiles, automatic evictable Wi-Fi cache, downloaded collection snapshots and bulk management |
| Artwork | Account-scoped bounded memory/disk decode pipeline, retained downloaded covers, shared extracted palettes; 25 host cases passed before gradient refinement | Live freshness/provider checks, artist imagery and user overrides; gradient refinement needs its own evidence |
| Collection | Local-only playlist journal/edit/undo, JSON export/import preview, smart-rule evaluation, bookmarks; native editor/UI integrated with strict model harness PASS | Full Plex mutation outbox/reconciliation/conflict flow; remaining FE features and native task validation |
| System | Native MediaPlayer metadata/commands, one authority, actual App Intents and stable entities, embedded static launch widget, native CarPlay templates | Live Siri/Shortcuts/widget activation, richer widget snapshots; CarPlay entitlement/signing, simulator/head-unit and locked-phone runs |
| UI | Five native Liquid Glass destinations, shared bottom accessory, responsive player, library and dedicated offline browsing, explicit local/remote facts | Current screenshot critique/fixes, full light/dark/accessibility/keyboard/RTL/physical glass matrix |

Counts refer to recorded package runs and are not summed into a release claim. Newly changed code requires its own relevant verification.

## Actual integration evidence

- `python3 scripts/bootstrap_skills.py --check`: PASS, 29 locked project skill trees.
- `scripts/build-ios.sh build`: native provisional app plus embedded widget built successfully. Ongoing changes invalidate any assumption that an earlier log qualifies a later source state; final run details will be recorded here.
- Initial `NavigationTests.testUnauthenticatedDestinationsRemainReachable`: PASS on the named iPhone runtime, native tab navigation. A subsequent screenshot exposed simulator Keychain signing failure that this narrow test did not cover; ad-hoc signing and simulator entitlements were added. The earlier test is not account-restoration evidence.
- Integration bridge strict typecheck/harness: PASS. This does not prove Siri, widgets or CarPlay system activation.
- Native codec probe: generated rights-free reference PCM, exact reference equality for WAV/AIFF/ALAC/FLAC host decode; AAC lossy; MP3 raw trim and Opus seek differences; WavPack/WMA native failure; Vorbis fixture unavailable from installed encoder. See `artifacts/audio-probe/results.json`. These are host decode probes, not iOS or streaming coverage.

## Rendered design studies

`RevAMPed-DesignStudy` is DEBUG-only and explicitly labelled. It creates invented metadata and a generated 12-second low-level PCM fixture; nine retained entries are actual verified local files. The app uses separate study storage/preferences and does not authenticate or access real Plex from study actions. The default app has no demo collection. Screenshots are UI evidence, not live Plex evidence.

First actual iPhone/iPad renders exposed: the temporary study banner covering navigation, pale small captions (~3.3:1 sampled contrast), centered grid items staggering with long titles, and severe largest-accessibility-text overlap in the nested offline grid. These are being fixed and recaptured, not accepted. Original captures remain for comparison in `artifacts/screenshots/`.

## External qualification gaps

Real Plex account and server, final iOS 27.2 infrastructure, personal signing identity/provisioning, physical iPhone/DAC/Bluetooth/AirPlay routes, and approved CarPlay entitlement/hardware are absent. Only dependent qualification is blocked by those inputs. Unimplemented transitions, synchronization and download/cache features remain implementation work; they are not disguised as external blockers or optional backlog.

## Subsequent native integration and user design feedback

- `artifacts/ios-design-tests-01.xcresult`: two native navigation tests PASS on the named iPhone; signed-out and explicitly synthetic populated library/player/queue/EQ/offline paths. The current signed-out check includes absence of the earlier Keychain-storage error.
- `artifacts/ios-accessibility-tests-02.xcresult`: largest Dynamic Type offline/player reachability test PASS, 20.260 seconds. Actual screenshots show repaired multiline offline rows and reachable vertically stacked player utilities. Earlier failed/overlapping captures remain evidence of defects.
- `artifacts/ios-profile-integration-build.log`: integrated Home facade, secure native profile/PIN views and shared Home APIs build PASS. Subsequent migration/navigation-boundary fixes still need the next build; live protected unlock has not run on iOS. Retained browser authorization is separate from selected profile identity.
- Shared visualizer native GPU probes completed real 1920×1080 and 3840×2160 drawables on Mac, with nonuniform image readback. iOS integrated resolution/lifecycle UI test has been added but has not yet run. See DesignSystem/VISUALIZER_VALIDATION.md.
- Audio meter concurrent probe: 500,000 publications in optimized and Thread Sanitizer runs, two readers, zero mixed snapshots or sanitizer diagnostics. This is concurrency evidence, not physical audio fidelity.
- Primary-source UI research now includes 25 substantive official documents with provenance in research/ui/. No claim that competitor applications were installed or visually tested.

The user rejected the current appearance. The populated native screenshot `artifacts/screenshots/before-redesign-current-light.png` records the actual starting point: oversized/weak hierarchy, repetitive ribbon decoration and a palette defect that can discard smooth-gradient colours. U01.2 and U03.3 are correcting actual composition and extraction together. Build success and accessibility fixes do not constitute visual acceptance.

The separate Mac app has live account/resource HTTP200 with identity/header checks but PMS sections HTTP401. Home discovery also returns200. This narrows investigation but does not prove profile unlock fixes server access; no iOS live-account success is claimed.
