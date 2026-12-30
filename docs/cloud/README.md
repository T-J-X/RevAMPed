# RevAMPed · Cloud continuation

Start with the music. On an empty library, choose **Add music** to import DRM-free purchases, or open **Settings → Connected Services** to manage Plex. Once there is music, Listen and Search prioritise artwork and the active library. The queue belongs to the existing playback controller. CarPlay shares the phone's session.

This private development source includes the integrated C81 source and the separate README-only refresh, built from the [curated historical import](../IMPORT_STATUS_2026-12-26.md). Check the exact signed base and original review history in the [release review](RELEASE_REVIEW.md) before preparing any new delta; do not replay older cumulative packages. The original Apple hosts remain the integration priority. Windows and Android studies share the repository and first-release gates. Each platform needs its own build and installed-app evidence. The repository has no signing material, account setup requirement, new remote, live library or deployment step. The C81 synthetic evidence remains partial because strict codec and native gates are open.

Start from the [active board](../POLISH_WORK_QUEUE.md) and [toolchain](../TOOLCHAIN_BASELINE.md). Historical leases and provisional 27.0 runs retain their original dates.

## Inspect the work

- [Listening, storage and playlists](LIBRARY.md) describes source identity, local recommendations and confirmation boundaries.
- [Connected Services](CONNECTED_SERVICES.md) covers Plex, owned purchases and restrictions on other providers. Playback access alone cannot authorize a download.
- [Mac](MACOS.md) and [CarPlay](CARPLAY.md) document the native journeys. The [Mac review](MACOS_REVIEW.md) and [discovery review](DISCOVERY_REVIEW.md) record earlier test waves.
- [PCM and codecs](CODECS.md) and the [boundary review](BOUNDARY_REVIEW.md) distinguish controlled synthetic measurements from hardware playback.
- [Windows](WINDOWS_REVIEW.md) and [Android](ANDROID_REVIEW.md) have independent build and synthetic playback checks. Follow those instructions for each platform.
- [Design](DESIGN_REVIEW.md) covers dynamic colour and installed-app checks. [Release review](RELEASE_REVIEW.md) covers source identity, evidence and owner signing.
- [Shared contracts](../../contracts/README.md) retain the Prism palette, source and queue rules, search grammar and ranking fixtures.

## Reproduce in a private Linux workspace

Verify [toolchain selection](../TOOLCHAIN_BASELINE.md#current-cloud-checks--2830-december-2026) in the shell used for the run. The approved Swift executables may be outside the default `PATH`. The root manifest is for portable testing only. The original Apple Xcode projects and package manifests remain the native entry points. Use Swift 6.4.4, Python 3, Clang, GCC, Git, plutil, FFmpeg and ffprobe. The Swift dependencies are pinned. Use the existing external SwiftPM cache with `--swift-cache` when available. Only public package sources may be needed on a cold build. All fixtures are synthetic.

```sh
python3 -B scripts/bootstrap_skills.py --check-project
python3 -B tests/verify-native-launchers.py
python3 -B scripts/verify-cloud.py --mode full --work-root "$(mktemp -d)" --jobs 2
```

A run creates an isolated private directory with aggregate `receipt.json` and `codecs.json` files. Use modes `static`, `swift` or `codecs` for focused repeats. The private recovery ZIP is optional. Supply `--archive "$recovery_zip"` to verify the four original audio handoffs, locked guidance and historical document references. See [offline verification](../../skills.md#offline-verification-with-the-recovery-archive) for the exact scope. The source scan includes every host, shared code and fixture runner. The aggregate does not launch Android or Windows. Run their independent checks and match the three input inventories. Do not upload raw device logs, listening records, paths, account details or media.

Exit 0 means the chosen checks passed. Exit 1 requires investigation. Exit 2 reports partial evidence. Without that archive the skill check reports 26 omitted third-party trees. The full pack check reports those 26, 51 missing vendor links and 20 missing handoff links. The original 98th finding was an unavailable September artwork log. The [audit](../evidence/IOS_POLISH_HANDOVER_AUDIT_2026-09-30.md) records its status. The runner keeps the failed exits and treats only the exact remaining set as partial. An invalid archive or unexpected omission fails the check. Reference codec gates can separately report partial results. Neither diagnostic is a native readiness claim.

The Apple adapter pass replays the iOS activation, command and queue paths with inert session, player and UI doubles. A separate build enables the controller’s Mac route guards and injects acceptance or suspension. Both builds deliver end and seek callbacks around [stop, scrub, Undo and restore](LIBRARY.md#reopening-a-finished-song). They validate command order, stored state and ownership. The output spy cannot qualify audible playback or native notification timing. Diagnostic output stays outside the checkout. Keep one evidence directory per run.

### Preparing the iOS model fixtures

The [launcher](../../apps/ios/Composition/Tests/run-app-model-checks.sh) stages one entry point at a time. From a frozen checkout, prepare the standard model, one Home profile case or one [saved playlist case](../../apps/ios/Composition/Tests/DownloadedPlaylistModelChecks.swift.fixture).

```sh
driver=apps/ios/Composition/Tests/run-app-model-checks.sh
"$driver" --dependency-snapshot packages --native-snapshot apps/ios --prepare-only
"$driver" --dependency-snapshot packages --native-snapshot apps/ios --prepare-only --home-case pageRetry
"$driver" --dependency-snapshot packages --native-snapshot apps/ios --prepare-only --downloaded-playlist-case publication
python3 -B tests/verify-ios-model-driver.py
```

Preparation records eleven Swift inputs and six local package dependencies per entry. It does not compile or run the app. The Linux verifier parses all three sets and checks 21 Home cases and ten saved playlist cases. It rejects missing inputs, case mismatches, false success messages and unintended execution flags. Only the temporary playlist model copy receives the [artwork hook](../../apps/ios/Composition/Tests/DownloadedPlaylistArtworkHook.swift.fixture). Its runtime guard allows `transactionCancellation` only. On a qualified Apple cloud host, omitting `--prepare-only` defaults to a compile. Execution requires `--run --simulator "$simulator_uuid"` with the assigned simulator already running. Only an explicit `--pause-media-fixture` with the standard model enables the two temporary silent-item checks. Keep its private build and execution logs outside Git.

## Native gates

Run the original app schemes with a suitable Apple cloud SDK before claiming native compilation. For iPhone and iPad use the signed-out and design-study UI test launch arguments. Verify both window sizes, voice and touch controls, permission changes, motion and transparency preferences, and physical audio transitions. For macOS check simultaneous windows, keyboard and VoiceOver, routing and restore. Exercise the parked CarPlay transition through entitlement-approved templates. Native builds, output, hardware, live authorized Plex qualification, signing and distribution remain open.
