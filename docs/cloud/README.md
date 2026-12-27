# RevAMPed · Cloud continuation

Start with the music. On an empty library, choose **Add music** to import DRM-free purchases, or open **Settings → Connected Services** to manage Plex. Once there is music, Listen and Search prioritise artwork and the active library. The queue belongs to the existing playback controller. CarPlay shares the phone's session.

This private review branch resumes the December cloud checkpoint against the [curated historical import](../IMPORT_STATUS_2026-12-26.md). The original Apple hosts remain the integration priority. Windows and Android studies share the repository and first-release gates. Each platform needs its own build and installed-app evidence. The branch has no signing material, account setup requirement, new remote, live library or deployment step.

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

The root manifest is for portable testing only. The original Apple Xcode projects and package manifests remain the native entry points. Use Swift 6.4.4, Python 3, Clang, GCC, Git, plutil, FFmpeg and ffprobe. The Swift dependencies are pinned. Use the existing external SwiftPM cache with `--swift-cache` when available. Only public package sources may be needed on a cold build. All fixtures are synthetic.

```sh
python3 -B scripts/bootstrap_skills.py --check-project
python3 -B scripts/verify-cloud.py --mode full --work-root "$(mktemp -d)" --jobs 2
```

A run creates an isolated private directory with aggregate `receipt.json` and `codecs.json` files. Use modes `static`, `swift` or `codecs` for focused repeats. The private recovery archive is optional. Supply `--archive` only to check the four original handover documents as well as the source manifest. The source scan includes every host, shared code and fixture runner. The aggregate does not launch Android or Windows. Run their independent checks and match the three input inventories. Do not upload raw device logs, listening records, paths, account details or media.

Exit 0 means the chosen checks passed. Exit 1 requires investigation. Exit 2 reports partial evidence. The unmodified historical pack checks report 26 omitted third-party skill trees and 98 total references or inputs missing from the curated import. The runner retains the failure exits and accepts only the exact original diagnostic set as partial. Reference codec gates can separately report partial results. Neither diagnostic is a native readiness claim.

The Apple adapter pass replays the iOS activation, command and queue paths with inert session, player and UI doubles. A separate build enables the controller’s Mac route guards and injects acceptance or suspension. They validate command order and ownership only. Diagnostic output stays outside the checkout. Keep one evidence directory per run.

## Native gates

Run the original app schemes with a suitable Apple cloud SDK before claiming native compilation. For iPhone and iPad use the signed-out and design-study UI test launch arguments. Verify both window sizes, voice and touch controls, permission changes, motion and transparency preferences, and physical audio transitions. For macOS check simultaneous windows, keyboard and VoiceOver, routing and restore. Exercise the parked CarPlay transition through entitlement-approved templates. Native builds, output, hardware, live authorized Plex qualification, signing and distribution remain open.
