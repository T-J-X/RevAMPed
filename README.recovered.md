# RevAMPed

**Two native music apps. One personal Plex library. Expressive colour, full Liquid Glass, and playlists that earn your trust.**

This repository contains the product instruction pack and an **in-progress native implementation**. The iOS app builds on the explicitly provisional iOS 27.0 configuration; the intended release remains **iOS 27.2**. Shared packages also serve the independently owned macOS workstream. This is not a release-qualified build.

## Start here

| Deliverable | Purpose |
|---|---|
| [Production polish handover](docs/PRODUCTION_POLISH_HANDOVER.md) / [active queue](docs/POLISH_WORK_QUEUE.md) | Current feature gaps, UI priorities, ownership and production qualification |
| [Polish orchestrator](prompts/PRODUCTION_POLISH_ORCHESTRATOR.md) / [working chat](prompts/PRODUCTION_POLISH_WORKER.md) | Two-chat launch briefs; GPT-6.1 Sol / Ultra / Fast project defaults and parallel agents |
| [iOS orchestrator prompt](prompts/IOS_ORCHESTRATOR.md) | Full build brief for iPhone, adaptive iPad, offline listening, and first-release CarPlay |
| [macOS orchestrator prompt](prompts/MACOS_ORCHESTRATOR.md) | Full build brief for a desktop-native player, offline listening, keyboard workflows, and mini-player |
| [Root agent contract](AGENTS.md) | Shared product rules, ownership, execution, and evidence standards |
| [iOS agent contract](apps/ios/AGENTS.md) / [skills](apps/ios/skills.md) | iOS-specific instructions and skill routing |
| [macOS agent contract](apps/macos/AGENTS.md) / [skills](apps/macos/skills.md) | Mac-specific instructions and skill routing |
| [Skill catalog](skills.md) | Bundled skills, provenance, activation, and restoration |
| [Shared architecture](docs/ARCHITECTURE.md) | Core modules, audio, data, synchronization, and platform boundaries |
| [Design direction](docs/DESIGN_DIRECTION.md) | Expressive visual identity, motion, and light/dark behaviour |
| [Acceptance criteria](docs/ACCEPTANCE.md) | What must be demonstrated before a feature is called complete |
| [Plex and codec research](docs/PLEX_AND_AUDIO_RESEARCH.md) | Sources, API evidence, uncertainty, codec strategy, and licensing |
| [UI and GUI research](docs/UI_GUI_RESEARCH.md) | Primary-source interface research, comparative workflows, and design experiments |
| [Codec dependency audit](docs/CODEC_DEPENDENCY_AUDIT.md) | Downloaded open-source candidates, native capabilities, licences, and qualification plan |
| [Playback and settings specification](docs/SETTINGS_AND_PLAYBACK_SPEC.md) | Essential gapless/smart fades, Wi-Fi caching, Original-quality downloads, and useful options |
| [Complete feature and options contract](docs/FEATURES_AND_OPTIONS.md) | All additional ideas promoted by you to first-release essentials, with acceptance gates |
| [Toolchain baseline](docs/TOOLCHAIN_BASELINE.md) | Verified environment versus the requested target |
| [Work packets](docs/WORK_PACKETS.md) | Dependency-aware orchestration and shared ownership |

## How to use the two prompts

1. Open this repository in your coding agent and read [AGENTS.md](AGENTS.md).
2. Run `python3 scripts/bootstrap_skills.py --check` and `python3 scripts/validate_pack.py`.
3. Start a build session with the entire relevant platform prompt. It instructs the orchestrator to load the shared documents and applicable skills before implementation.
4. If running both orchestrators, designate **one shared-core owner** before either edits shared packages. Use separate platform ownership and shared integration checkpoints; two competing implementations of authentication, queues, or playlist sync are not acceptable.
5. Implement by vertical slices, preserving evidence and unresolved external gates. Do not stop after a visual mockup and call the app finished.

The prompts authorize local implementation when invoked; creating this pack has not signed into Plex, edited a real music library, registered an app, or submitted anything to Apple.

## Your confirmed requirements

- Native Swift apps for iOS 27.2 and macOS 27.2, sharing robust domain and service code.
- **Expressive and energetic**: vivid colour, dynamic backgrounds, playful but purposeful animation, and **full platform-correct Liquid Glass**.
- Light and dark appearances designed equally; accessibility and reduced-motion alternatives remain first-class.
- Plex music access, excellent browsing/search, beautiful album and artist pages, ratings, and truthful media-quality information.
- Exceptionally reliable playlists: direct editing, duplicates, multi-selection, reorder, offline changes, recovery, and conflict handling.
- **Offline downloads and CarPlay in the first release.** CarPlay is an iOS capability, not a Mac interface.
- Direct streaming from your Plex server and a dedicated, artwork-rich **Downloads library**, with album/artist/playlist/track browsing—not just a transfer list.
- Broad mainstream and long-tail codec coverage through Swift-facing native/open-source backends, with separate streaming, local playback, seeking and fidelity verification.
- Essential **gapless playback and smart/manual fades**, automatic **Wi-Fi caching**, and selectable download quality with **Original** as the highest option.
- Full **10-band EQ**, preamp, factory/custom presets, per-output profiles, response curve, bypass and clipping/headroom controls for streaming and downloads.
- Smart playlists, sleep timer, queue history/undo/restore/save, lyrics and credits where available, private stats, bookmarks, playlist import/export, non-destructive library-cleanup suggestions, Mac command search, Siri/App Intents and widgets are **also first-release essentials**, not a separate optional backlog.
- Beautiful native **iOS Lock Screen Now Playing**, with high-resolution current artwork, accurate metadata/progress and responsive system controls, including expanded artwork where iOS and the user's presentation allow it.
- Fresh artist artwork where the server or an authorized provider can supply it; animated artwork when genuinely available and permitted.

## Important verified facts

The machine is running **macOS 27.2**, but the selected development tools are **Xcode 27.0 beta**, Swift 6.4, and 27.0 SDKs. **iOS 27.0 simulators are installed and are the immediate development/testing baseline**; installed runtimes do not include 27.2. The prompts preserve the requested release target without inventing unavailable SDK APIs or claiming unperformed validation.

Plexamp's complete internal implementation and codec inventory are not established by this research. The architecture uses public Plex interfaces, interoperable behaviour, native Apple audio APIs, and independently evaluated open-source codecs where needed. It does not require copying Plexamp's proprietary implementation or importing every decoder dependency.

**Ten codec/library source archives were actually downloaded and hash-verified** (28,956,284 bytes), including FLAC, Opus, Vorbis, WavPack and FFmpeg. Exact URLs and hashes are in the [source manifest](research/codecs/manifest.json); archives live in an ignored cache and must be checked or restored separately in this checkout. They are research candidates, not installed or compiled app dependencies.

```sh
# Offline integrity check of the downloaded sources.
python3 scripts/fetch_codec_sources.py --check

# Restore missing pinned archives; never extract, build, or overwrite changed archives.
python3 scripts/fetch_codec_sources.py

# Optional read-only native capability enumeration on this Mac; not a playback test.
python3 research/codecs/probe_native_formats.py
```

CarPlay deployment and physical-device testing depend on the appropriate Apple capability, provisioning, and hardware. The prompts require a working implementation and honest evidence for that gate, not a renamed phone screen.

## Build and run iOS

Open `RevAMPed.xcodeproj` and select **RevAMPed-Provisional27** for the installed iOS 27.0 simulator. The generated project is checked in; XcodeGen is needed only when changing `project.yml`.

```sh
# Uses the recorded iPhone simulator; override with REVAMPED_SIMULATOR_ID.
scripts/build-ios.sh build

# Rebuild project membership after adding source files (installed XcodeGen 2.46.0).
xcodegen generate

# Explicit visual study with invented metadata and generated PCM in isolated storage.
# Launch the RevAMPed-DesignStudy scheme in Xcode.
```

The default application connects to a real Plex account. Credentials stay in Keychain. The DEBUG design study is explicitly labelled, uses a separate local store, and does not represent live Plex validation.

## Current status

Native iPhone/iPad navigation, authenticated Plex protocol integration, a shared player, ten-band DSP, verified local-artifact storage, artwork caching, native Now Playing, App Intents, CarPlay templates and an embedded widget target now have source implementations. Tests and provisional simulator evidence cover specific subsets only. See the package validation records and [iOS progress](docs/evidence/IOS_PROGRESS.md) for the precise boundary.

The complete feature contract remains mandatory. True gapless and smart transitions, the full synchronization/download/cache contract, and several collection capabilities are still in progress. Real Plex-account, iOS 27.2, signed physical-device, output-route and CarPlay qualification remain open. No personal-install release is claimed.
