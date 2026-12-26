<p align="center">
  <img src="apps/ios/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png" width="132" alt="RevAMPed original app icon">
</p>

<h1 align="center">RevAMPed</h1>
<p align="center"><strong>Rediscover your own music library.</strong></p>
<p align="center">Expressive colour · Liquid Glass · Personal Plex libraries · Native-first</p>
<p align="center"><a href="#overview">Overview</a> · <a href="#architecture">Architecture</a> · <a href="#build--test">Build</a> · <a href="#verification--recovery-status">Status</a></p>

> **Historical source recovery — December 26, 2026.** This repository starts from the original iPhone/iPad and macOS Swift workspace in Drive. The later cloud continuation paused mid-validation; its December code has not been exported or imported. No public release, live-account qualification or first-release claim is made.

## Overview

RevAMPed is an expressive, native-first Plex music player for authorized personal music libraries. The product puts artwork, navigation and playback front and center; connection management belongs in Settings. The recovered workspace has separate native Apple hosts and shared Swift packages.

| Experience | Intent / status |
| --- | --- |
| Music browsing | Beautiful artist, album and track workflows; quality and artwork reflect actual provider evidence. |
| Playback | Native Now Playing, progress and controls; faithful playback, EQ and transitions are qualification goals. |
| Playlists and downloads | Direct playlist editing, duplicate occurrence identity, offline downloads and recovery are core product priorities. |
| Native presentation | iPhone/iPad and Apple Silicon Mac are the historical Drive implementation. |
| First-release scope | iOS, iPadOS, macOS, CarPlay, Windows and Android are the current desired scope; later platform code is not in this imported snapshot. |

## Architecture

<picture>
  <source media="(max-width: 600px)" srcset="docs/readme-assets/rev-flow-narrow.svg">
  <img width="820" alt="Conceptual RevAMPed architecture: Plex library, shared core, native hosts and playback" src="docs/readme-assets/rev-flow-wide.svg">
</picture>

Conceptual architecture; the diagram is explanatory, not a product screenshot.

```mermaid
flowchart TD
    Plex[Authorized Plex source] --> PlexKit
    PlexKit --> Domain[RevAMPedDomain]
    Domain --> LibraryStore
    Domain --> PlaybackKit
    Domain --> ArtworkKit
    Domain --> DesignSystem
    LibraryStore --> Apple[Apple hosts in recovered source]
    PlaybackKit --> Apple
    ArtworkKit --> Apple
    DesignSystem --> Apple
```

The historical Swift packages are Domain, PlexKit, LibraryStore, PlaybackKit, ArtworkKit and DesignSystem. Provider capabilities remain separate: authorized local/Plex files and official service controls are not interchangeable. No protected-music ripping, DRM bypass, service-account credentials or personal media is included or required by this repository.

## Build & test

The recovered source specifies provisional iOS/macOS 27.0 schemes and a 27.2 eventual release target. SDK and entitlement availability must be independently checked on the current Mac.

```sh
git clone https://github.com/T-J-X/RevAMPed.git
cd RevAMPed
# Choose an installed simulator ID first.
REVAMPED_SIMULATOR_ID=YOUR_SIMULATOR_ID scripts/build-ios.sh build
scripts/build_macos.sh Provisional27
```

Use an isolated fixture or explicitly labelled design study for evaluation. Real library authentication, syncing or changes must be requested separately; a simulator build is not account validation.

## Verification & recovery status

- The original Drive workspace includes checked-in Xcode projects, Swift code, fixtures, docs and the genuine icon assets.
- The subsequent December cloud continuation reported portable Swift and domain tests, cross-platform studies and iOS queue fixes; the final clean rerun did not complete before the usage pause. Those changes are not claimed to be present here.
- CarPlay approval/provisioning, native hardware audio and real Plex-account testing remain separate release gates.
- See [import status](docs/IMPORT_STATUS_2026-12-26.md) for what was recovered and intentionally omitted. [Recovered original README](README.recovered.md) retains the longer historical product instruction pack.

## Under the hood

- [Shared architecture](docs/ARCHITECTURE.md)
- [Design direction](docs/DESIGN_DIRECTION.md)
- [Feature contract](docs/FEATURES_AND_OPTIONS.md)
- [Acceptance criteria](docs/ACCEPTANCE.md)
- [iOS progress](docs/evidence/IOS_PROGRESS.md)
- [Audio research](docs/PLEX_AND_AUDIO_RESEARCH.md)

Use existing verified source assets for future visuals. Marketing screenshots must be captured from a real build with synthetic, authorized fixture data; generic mockups are not evidence.
