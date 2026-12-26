# RevAMPed macOS — agent instructions

These instructions govern `apps/macos/`. Read the root `AGENTS.md` as well. The latest user requirement takes precedence over older planning text.

## Mission and current deliverable

Build a native Swift/SwiftUI macOS 27.2 personal Plex music application, coordinated with the iOS application through shared packages. Native source and provisional build evidence now exist; neither is a completed production release. Resume from [the production polish handover](../../docs/PRODUCTION_POLISH_HANDOVER.md) and [active queue](../../docs/POLISH_WORK_QUEUE.md), preserving existing work.

When implementation is invoked, use [the macOS orchestrator prompt](../../prompts/MACOS_ORCHESTRATOR.md), [platform skill routing](skills.md), and the shared architecture/design/acceptance documents under `docs/`.
Read [Settings and playback specification](../../docs/SETTINGS_AND_PLAYBACK_SPEC.md) for authoritative shared defaults, transition policies, quality choices, and caching semantics.
Read [Features and options](../../docs/FEATURES_AND_OPTIONS.md) as a required v1 specification with `FE-*` acceptance gates; the owner explicitly made the announced features essentials, not a separate optional backlog.

## Confirmed product requirements

- Expressive, energetic, vivid colour, dynamic backgrounds, playful motion, and full appropriate Liquid Glass support.
- Equally complete System/Light/Dark appearances, accessible controls, and intentional low-motion/high-contrast behavior.
- Real Plex music, accurate quality provenance, half-star personal ratings, fresh provider-backed artist artwork, and excellent playlists.
- Stream directly from the owner's authorized Plex server; support both online playback and local downloaded playback through verified capability-aware paths.
- **Offline downloads in the first release.** Shared contracts must also support the iOS application's first-release CarPlay requirements; no Mac CarPlay imitation.
- Downloads is a first-class sidebar **offline library** with beautiful album/artist/playlist artwork browsing, track tables, local search, sort, Ready/Partial and quality filters, and cached artwork on disconnected cold launch.
- Keep transfers in a separate tray/job inspector. A progress list is not the Downloads music experience; downloaded album detail must show rendition quality, local availability, and clear storage usage.
- Aim for broad mainstream and long-tail non-DRM codec/container coverage beyond the current library, without pretending every format works or rewriting established codecs in Swift.
- **True gapless, smart fades/crossfades, a full 10-band EQ, automatic Wi-Fi caching, selectable download quality, and useful settings are first-release essentials.** Smart transition mode preserves consecutive album boundaries and fades unrelated transitions, with gapless-only and manual overrides.
- Required v1 includes smart playlists (ratings/genre/year/quality/history), sleep timer (including track/album end), queue undo/history/restore/save, lyrics/credits, private local statistics/bookmarks, playlist import/export, cleanup suggestions, Mac keyboard command/search, Siri/App Intents, and widgets.
- A desktop-native sidebar/split-view, resizing, multi-selection, drag/drop, keyboard commands, context menus, settings, and mini-player.

## Environment and implementation defaults

- Requested release target is macOS 27.2. Initial observed toolchain was Xcode 27.0 build 27A5252f with macOS SDK 27.0 and Swift 6.4, on arm64 macOS 27.2 build 26B5091g; re-verify before implementation.
- Mac runtime testing on 27.2 is available now. Distinguish that from unavailable/unverified 27.2-specific SDK declarations; do not postpone Mac runtime checks unnecessarily.
- Never claim 27.2 API/runtime verification without an actual SDK/runtime and evidence. Record temporary local development targets separately.
- Prefer Xcode-native application targets and local Swift packages. Do not require Tuist, a menubar-only product, or an SPM-only .app packaging framework.
- Use SwiftUI first and narrow AppKit/Core Audio seams where justified. Verify current signatures against the active SDK.
- Do not assume Xcode MCP is installed; use CLI tooling when needed.

## Shared ownership and state

- Shared packages live under `packages/`: `RevAMPedDomain`, `PlexKit`, `PlaybackKit`, `LibraryStore`, `ArtworkKit`, and `DesignSystem`.
- For production polish, the orchestrator records exact writable paths in `docs/POLISH_WORK_QUEUE.md`; `docs/WORK_PACKETS.md` retains legacy contracts/ownership to reconcile. Coordinate with the iOS/shared owner before shared-contract edits. Follow the assigned production role; the older platform orchestrator prompt supplies product context, not a second assignment authority.
- Never allow simultaneous uncoordinated edits to a shared package or project configuration. Do not overwrite another agent's work.
- Keep Mac window/navigation state local; share account, library, mutation, download, and playback state through explicit services.
- Exactly **one playback engine and authoritative queue per process** serve every window and mini-player.
- Use actor isolation for mutable services, `@MainActor` observable presentation state, cancellation, bounded work, and stable identities.

## Correctness rules

- Treat a track, queue entry, playlist, and playlist occurrence as distinct identities. Duplicate songs are valid.
- Persist playlist/rating intent in a durable outbox; reconcile ambiguous failures and external edits before replaying non-idempotent mutations.
- Smart playlists, import/export, and queue history/restoration preserve occurrence identity/order and do not silently overwrite remote content. Cleanup produces reviewable suggestions, not automatic destructive server edits.
- Lyrics/credits require permitted embedded/local support, provider/server evidence where available, offline behavior, and a polished unavailable state; provider limits are not permission to defer the complete feature.
- Required Mac Siri/App Intents and widgets need actual app/extension integration and installed-system proof. Keep widget commands routed to the app playback authority, intents retry-safe, entities stable, and public API availability verified on Mac.
- Never overwrite a whole server playlist to resolve a conflict silently. Preserve recoverability and distinguish pending/synced/attention states.
- Ratings use half-star presentation with unset distinct from zero; verify Plex mapping and clearing semantics before writing.
- Model source, delivered stream, engine/DSP, and output separately. A `.flac` extension is not proof of lossless output or bit-perfect playback.
- Use native audio first; prove gaps before adding open-source decoders, and retain license/provenance evidence.
- Reuse native support, then add stable Swift-facing wrappers over maintained open-source C/C++ decoding/demuxing where the broad compatibility matrix justifies it; avoid redundant backends.
- Verify both HTTP direct-server streaming and downloaded-file behavior. File-only decoding, a source checkout, or a successful link does not prove streaming, seeking, gapless playback, or complete codec coverage.
- Prove actual gapless boundaries using known continuous audio; do not replace intentional album gaps with overlap or call a micro-crossfade gapless. Measure smart/fixed fade gain, timing, clipping, and interruption behavior.
- Keep decoder overlap inside the single process-wide engine, with safe cancellation for skip/seek/queue changes. Crossfade and other DSP must be disclosed separately from source/delivered quality and any bit-perfect claim.
- Full EQ includes preamp, factory/custom presets, per-output profiles, response curve, bypass, safe headroom/clipping behavior, and smooth live parameter ramps without zipper noise. Apply it identically to stream/cache/download playback through the one engine; measure response, bypass, transitions, and combined fade headroom.
- Read `docs/CODEC_DEPENDENCY_AUDIT.md`; acquire needed source at pinned public revisions and run measurable decode/seek/offline probes before adopting runtime dependencies.
- Do not clone proprietary Plexamp code, circumvent protected media, or assume its internal codecs are known.
- Public-source research and bounded black-box observation of the owner's authorized server are in scope to resolve undocumented interoperability behavior; record evidence and confidence.
- Do not change system sample rate or enable hog/exclusive mode by default; such advanced behavior requires evidence and safe restoration.
- Complete downloads atomically, keep pinned assets distinct from caches, and prove network-disabled playback after relaunch.
- Keep streaming, automatic-cache, and download quality independently configurable. Original/Maximum Quality preserves source media bytes; lower codec/bitrate choices must be negotiated and verified on the selected server.
- A default quality change affects future requests, not already downloaded files. Explicit replacement stages/verifies a new rendition before atomically replacing a playable old copy.
- Automatic Wi-Fi cache is bounded and evictable, never a protected Download. Respect expensive/constrained paths, distinguish Ethernet policy, prioritize current/next-track playback, and preserve shared pinned files during eviction.
- Persist the offline browse/search index, metadata, artwork, quality facts, and ordered playlist snapshots so downloaded music stays fully discoverable after disconnected cold launch.
- Distinguish saved offline playlist snapshots from live server membership. Show partial availability truthfully and keep transfer-job controls separate from music browsing.
- Model shared asset references; bulk removing local downloads/pins must not delete remote music, remote playlists, unrelated files, or a physical asset still pinned by another collection.
- Never delete remote media when removing a download or playlist occurrence.

## Design and platform behavior

- Keep the confirmed vivid direction. Artwork and readable content form the content layer; glass belongs to functional chrome and intentional custom controls.
- Substantial UI/GUI research is required: read and extend `docs/UI_GUI_RESEARCH.md`, compare real task flows and Mac interactions, and validate prototypes rather than relying only on mood boards.
- Prefer native glass-enabled components. Read required glass availability references before writing custom glass.
- Keep animations semantic, interruptible, input-responsive, and centrally tokenized. Respect accessibility and energy/visibility constraints.
- Use real artwork provenance/freshness and graceful fallbacks; do not promise current artist photography or official animation for every album.
- Ensure keyboard shortcuts respect focused text fields; native selection, menus, focus rings, and inactive-window states are not polish extras.
- Use native Mac control sizing and a deliberate app text-scale/density policy, not iOS-style Dynamic Type assumptions or blanket 44-point mobile sizing.
- Closing or opening a window must not duplicate playback or accidentally tear down application-scoped services.
- Settings must expose real playback-mode/fade, full EQ, independent quality, cache network/budget, download/storage, sleep timer, private statistics/bookmarks, appearance, and artwork controls with clear consequences and persisted values. All announced features in the shared spec are v1 essentials.

## Skills, authorization, and evidence

- Run `python3 scripts/bootstrap_skills.py --check` from the repository root and read the relevant local skills before domain work.
- Routine reversible local implementation, builds, tests, skill installation, and fixes are authorized; avoid repeated permission prompts.
- Keep Plex tokens in Keychain, redact diagnostics, and never search another app's private credential storage.
- Use a versioned Plex authentication adapter informed by current JWT PIN documentation, secure device key storage, refresh behavior, and explicitly verified legacy compatibility.
- Use sanitized fixtures and a disposable live test playlist; do not run destructive tests against the owner's music or established playlists.
- Run meaningful targeted tests, record evidence, and mark unavailable credentials/hardware/SDK-only capabilities as OPEN rather than PASS. Use the available macOS 27.2 host for runtime checks.
- Finish packets with touched paths, contract changes, exact checks, results, and unresolved limitations.
- Assign owners and evidence to every applicable `FE-*` gate; Siri/App Intents/widgets must be exercised through real Mac system surfaces, not counted complete from shared stubs or previews.
