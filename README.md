<p align="center">
  <img src="apps/ios/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png" width="148" alt="Prism Pulse, the original RevAMPed app icon">
</p>

<h1 align="center">RevAMPed</h1>

<p align="center"><strong>Rediscover your own music library.</strong><br>
A native player for your personal Plex collection and music files.</p>

<p align="center">
  <a href="#listen">Listen</a> &nbsp;·&nbsp;
  <a href="#the-player">The player</a> &nbsp;·&nbsp;
  <a href="#platforms">Platforms</a> &nbsp;·&nbsp;
  <a href="#build-and-test">Build and test</a> &nbsp;·&nbsp;
  <a href="#roadmap">Roadmap</a>
</p>

Pick an album and its colours carry into Now Playing. Build a mix around a favourite track, move a song up the queue, or take a saved album offline.

**Private development source.** There is no release to install yet. This checkout brings the [recovered Swift apps](docs/IMPORT_STATUS_2026-12-26.md) together with the portable core and native Android and Windows studies. [Check qualification status](docs/cloud/README.md) before using a build with a real library.

## Listen

**Bring your own records.** When signed out on iPhone or iPad, choose **Open device library**. Use **Library → Add Music** to import unprotected files, including DRM-free purchases from Qobuz. RevAMPed keeps the originals you selected intact. Local playback needs no streaming subscription.

**Connect on your terms.** Open **Settings → Connected Services** to manage Plex, select a profile and choose a music library. Account controls stay out of Listen. Existing verified files can play offline. New Plex downloads require separate permission and remain gated.

**Follow a song.** Search by title, artist, album, year or genre. Start a Song Mix and review the picks before playing. Recommendations use eligible music from the active library. Favourites, ratings and optional listening history help explain each choice.

[Library and playlists](docs/cloud/LIBRARY.md) · [How recommendations work](docs/cloud/DISCOVERY_REVIEW.md) · [Connected Services](docs/cloud/CONNECTED_SERVICES.md)

## The player

- **Now Playing** keeps the cover sharp. Liquid Glass groups the controls on Apple platforms, with quieter surfaces for reduced motion, reduced transparency and higher contrast.
- **Up Next** keeps each play separate. In a playlist that goes A, B, A, moving the last A leaves the first one in place. The app, system controls and CarPlay share the phone’s player.
- **Audio Details** separates the source file, delivery, processing and output. A lossless file alone cannot establish what reached your headphones. The ten-band equalizer and transition engine have [measured synthetic checks](docs/cloud/CODECS.md). Continuous device output still needs testing.

<p align="center">
  <img src="apps/macos/Resources/IconChoices/icon-midnight-preview.png" width="15%" alt="Midnight">
  <img src="apps/macos/Resources/IconChoices/icon-aurora-preview.png" width="15%" alt="Aurora">
  <img src="apps/macos/Resources/IconChoices/icon-electric-preview.png" width="15%" alt="Electric">
  <img src="apps/macos/Resources/IconChoices/icon-ember-preview.png" width="15%" alt="Ember">
  <img src="apps/macos/Resources/IconChoices/icon-pearl-preview.png" width="15%" alt="Pearl">
</p>
<p align="center"><sub>Five original icon choices alongside Prism Pulse</sub></p>

## Platforms

- **[iPhone and iPad](apps/ios/)** · Adaptive SwiftUI navigation, file import, Plex, widgets and App Intents. Next up are device audio, Lock Screen, multitasking and VoiceOver.
- **[Mac](docs/cloud/MACOS.md)** · SwiftUI and AppKit windows, keyboard controls and per-player output selection. Verify the native build, output changes, sleep and restore.
- **[CarPlay](docs/cloud/CARPLAY.md)** · System templates use the iPhone queue. Entitlement, simulator and physical vehicle testing remain open.
- **[Android](apps/android/README.md)** · Native Java activity, playback service and JNI ranking. The offline and connected studies need device installation, Keystore, TalkBack and audio tests.
- **[Windows](apps/windows/README.md)** · WPF desktop study, portable listening library and x64 cross-build. Check Windows startup, protected storage, keyboard navigation and audio on the native runtime.

## Build and test

Use a private checkout of the revision you want to test. The [toolchain guide](docs/TOOLCHAIN_BASELINE.md) lists dependencies and available checks. Start with synthetic data.

### Linux cloud

Use Swift 6.4.4 with the pinned dependencies, Python 3, Clang, GCC, Git, plutil, FFmpeg and ffprobe. Run from the repository root.

```sh
python3 -B scripts/bootstrap_skills.py --check-project
python3 -B scripts/verify-cloud.py --mode full --work-root "$(mktemp -d)" --jobs 2
```

Read the new run’s `receipt.json`. Exit 2 means partial evidence. The [cloud guide](docs/cloud/README.md) explains the omitted historical skill bundle and remaining codec failures. Use the separate [Android](docs/cloud/ANDROID_REVIEW.md) and [Windows](docs/cloud/WINDOWS_REVIEW.md) checks for those builds.

### Apple development builds

On an authorized Apple cloud host with compatible Xcode, select an exact simulator ID from `xcrun simctl list devices available`. The 27.0 schemes are provisional. The requested release target is 27.2.

```sh
export REVAMPED_SIMULATOR_ID="replace-with-the-installed-device-UUID"
scripts/build-ios.sh build
scripts/build-ios.sh test
scripts/build_macos.sh Provisional27
```

On iPhone or iPad, use **one DEBUG argument per launch**. Choose `--signed-out-study` for an empty library or `--design-study` for a populated one. On a fresh, disconnected Mac DEBUG build, choose **Explore Sample Library**. See [iOS test journeys](apps/ios/Tests/NavigationTests.swift) and [Mac verification](docs/cloud/MACOS_REVIEW.md).

## Roadmap

1. **Finish playback qualification.** Confirm sample counts and authored silence across transitions, then measure actual routes, interruption, skip and resume on each platform.
2. **Verify access and recovery.** Qualify protected Plex Home, authorized original-quality downloads, a cold offline launch and playlist conflict recovery.
3. **Qualify every surface.** Check small phones, split iPad windows, desktop resizing, keyboard and screen readers, physical Android and Windows playback, and CarPlay.

Apple Music and Spotify are candidates for separate, officially permitted capabilities. Current source makes no promise of streaming access, mixed queues or exported subscription downloads. See the [provider policy review](docs/cloud/CONNECTED_SERVICES.md).

## Under the hood

<picture>
  <source media="(max-width: 600px)" srcset="docs/readme-assets/rev-flow-narrow.svg">
  <img src="docs/readme-assets/rev-flow-wide.svg" width="100%" alt="Apple architecture diagram. An authorized Plex library connects through the shared core to the native phone, tablet and Mac players.">
</picture>

[View the Apple architecture diagram at full size](docs/readme-assets/rev-flow-wide.svg)

The Apple hosts share [RevAMPedDomain](packages/RevAMPedDomain/), [PlexKit](packages/PlexKit/), [LibraryStore](packages/LibraryStore/), [PlaybackKit](packages/PlaybackKit/), [ArtworkKit](packages/ArtworkKit/) and [DesignSystem](packages/DesignSystem/). The native studies share [PrismCore](packages/RevAMPedDomain/Sources/PrismCore/) ranking and the [portable contracts](contracts/README.md).

<details>
<summary><strong>Engineering notes and recovery history</strong></summary>

- [Architecture](docs/ARCHITECTURE.md) · [Design direction](docs/DESIGN_DIRECTION.md) · [Design review](docs/cloud/DESIGN_REVIEW.md)
- [Feature contract](docs/FEATURES_AND_OPTIONS.md) · [Acceptance criteria](docs/ACCEPTANCE.md) · [Audio research](docs/PLEX_AND_AUDIO_RESEARCH.md)
- [Active work queue](docs/POLISH_WORK_QUEUE.md) · [Source verification and signing](docs/cloud/RELEASE_REVIEW.md)
- [Original import](docs/IMPORT_STATUS_2026-12-26.md) · [Recovered README](README.recovered.md) · [Historical iOS progress](docs/evidence/IOS_PROGRESS.md)

</details>
