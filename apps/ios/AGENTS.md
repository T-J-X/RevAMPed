# RevAMPed iOS agent instructions

## Scope and authority

These instructions apply to `apps/ios/` and its descendants.
Follow the root `AGENTS.md` precedence and shared ownership rules; current user instructions take priority.
Application implementation has started. Native source, fixture studies and provisional builds remain distinct from a production-qualified app. Resume from [the production polish handover](../../docs/PRODUCTION_POLISH_HANDOVER.md) and [active queue](../../docs/POLISH_WORK_QUEUE.md), preserving existing work.
Use [the iOS orchestrator prompt](../../prompts/IOS_ORCHESTRATOR.md) for product context. Follow the active queue for assignments and the [toolchain baseline](../../docs/TOOLCHAIN_BASELINE.md) for available cloud checks.
Read [`skills.md`](skills.md) and the root architecture/design/acceptance/research documents before implementation.
Read `docs/SETTINGS_AND_PLAYBACK_SPEC.md` for the shared playback, automatic-cache, and quality-settings contract.
Read `docs/FEATURES_AND_OPTIONS.md` as the **required first-release feature contract** and satisfy its FE gates; the filename does not make the contents optional.

## Product commitments

- Native Swift/SwiftUI iPhone application with first-class adaptive iPad support.
- Intended release target: **iOS 27.2**, with SDK/runtime claims verified from the active environment.
- Prompt-pack baseline: Xcode **27.0 (27A5252f)**; 27.2 availability and qualification are not established.
- On an authorized Apple cloud host, use a named provisional configuration for 27.0 simulator checks. Keep final 27.2 qualification separate.
- Select an exact simulator device/runtime UUID: two iOS 27.0 runtime builds were observed, so names alone are ambiguous.
- Expressive, energetic, vivid artwork-led design with playful purposeful motion and **full Liquid Glass support**.
- Intentional light, dark, and follow-system appearance; correct Reduce Motion/Transparency and contrast behavior.
- **Offline downloads and CarPlay are both first-release requirements. Do not defer them silently.**
- Support direct Plex playback and a dedicated **Offline Library**. Verify download rights independently of playback authorization.
- Pursue widest practical non-DRM codec/container/use-case coverage beyond formats already present in the owner's library.
- **True gapless and intelligent smart fades/crossfades are mandatory v1 features**, with Smart album preservation and user-controlled gapless/smart/manual overrides.
- **Full 10-band EQ is mandatory v1**: preamp, factory/custom presets, per-output profiles, response curve, bypass, and headroom/clipping behavior as defined in the settings spec.
- **Beautiful native Lock Screen/Control Center Now Playing is mandatory v1**, with current high-quality artwork, accurate metadata/progress, and working system commands during locked streaming/offline playback.
- Required v1 also includes smart playlists, sleep timer/end-track/end-album, queue undo/history/restore/save, lawful lyrics/credits, local private stats/bookmarks, import/export, nondestructive cleanup suggestions, native command equivalents, Siri/App Intents, and widgets.
- Automatic eligible-Wi-Fi caching and distinct streaming/cache/download quality settings are required, including Original downloads and verified lower supported profiles.
- Beautiful playlists must also preserve intent through duplicate entries, offline edits, conflicts, and failures.
- Real Plex media, verified ratings, and honest source/playback/output quality are mandatory; no fake success states.

## Skills and tools

- Run `python3 -B scripts/bootstrap_skills.py --check-project` from the repository root.
- The curated checkout includes eleven project skills in `.agents/skills/`. Use [the iOS routing guide](skills.md) to distinguish them from historical references.
- Read the relevant skill and referenced topic material before code generation or review.
- Check Swift 6 isolation and concurrency with the compiler. Use Apple documentation and verified SDK declarations for SwiftUI and glass availability.
- Apply the project player and typography guidance to glass and motion work. Record native checks that still need an Apple host.
- New SDK 27 APIs require exact reference and active-SDK verification; do not copy stale names blindly.
- Discover Xcode/MCP/device tools before using them. A mentioned tool is not necessarily installed or connected.
- Use appropriate available CLI alternatives, and record what cannot be validated rather than inventing tool success.

## Ownership and architecture

- For production polish, the orchestrator reserves implementation paths and contracts in `docs/POLISH_WORK_QUEUE.md`; reconcile legacy ownership in `docs/WORK_PACKETS.md` before parallel changes. Follow the assigned production role; the older platform orchestrator prompt supplies product context, not a second assignment authority.
- Only one owner may change a shared package at a time across the iOS and macOS orchestrators.
- Request shared contract changes through the shared-core owner; do not fork a second Plex/audio/sync implementation.
- Keep app composition, scenes, navigation, AVAudioSession adaptation, CarPlay, and platform tests in the iOS scope.
- Share `RevAMPedDomain`, `PlexKit`, `PlaybackKit`, `LibraryStore`, `ArtworkKit`, and appropriate `DesignSystem` foundations.
- Inject services. View bodies must not perform networking, decoding, database writes, or expensive library transformations.
- Use stable domain and playlist/queue occurrence IDs; never identify duplicate rows by track ID or array position.
- Use appropriate actor isolation and structured concurrency; fix ownership instead of suppressing safety diagnostics.
- Keep audio lifecycle independent of view lifecycle, scene replacement, and CarPlay connection changes.
- Coordinate [App Intents](Integrations/AppIntents/) and [WidgetKit](Extensions/Widgets/) with the integration owner, who verifies extension embedding, registration and capabilities for `RevAMPedWidgets`.
- Require actual registered Siri/Shortcuts actions and installed widget configuration/actions, using minimal account-safe snapshots and supported command routing—not unbuilt files, previews, or another audio engine.
- Keep high-frequency playhead observation local; do not invalidate the entire library every tick.

## Design and platform behavior

- Use native adaptive navigation, generous targets, readable typography, and complete keyboard/VoiceOver alternatives.
- Use five native tabs: **Listen · Library · Playlists · Downloads · Search**, adapted coherently to the iPad sidebar.
- Downloads is a music library with Albums/Artists/Playlists/Tracks, grid/list modes, local search, quality/ready/partial filters, and cached artwork—not a job list or Settings screen.
- Place transfers in a separately expandable tray; keep music browsing usable while downloads are queued or failed.
- Provide storage management and reference-safe bulk removal of local copies, never remote/source deletion; show downloaded playlist snapshot freshness.
- Read `docs/UI_GUI_RESEARCH.md`; complete source-backed interaction/design research before freezing the GUI.
- Apply glass to functional chrome and controls; full support does not mean glass on every content row or artwork card.
- Prefer native glass components before custom effects; do not stack glass or fade its ancestor opacity.
- Use named motion tokens, responsive gesture tracking, interruption-safe transitions, and Reduce Motion substitutions.
- Stop decorative artwork motion offscreen/backgrounded, under Low Power Mode, or under thermal pressure.
- Use only authorized animated artwork with a polished static fallback.
- iPad must work in narrow/wide windows, orientation changes, split layouts, and keyboard/pointer use.
- CarPlay uses approved native templates, not the phone's animated backgrounds or custom glass overlays.
- Do not introduce driving-time playlist editors, ratings dialogs, or other distracting custom CarPlay interactions.

## Playback, playlists, and downloads

- Native AVFoundation/Core Audio first; prove codec/container/streaming gaps before adding licensed open-source decoders.
- Direct server streaming must not require a completed download; model streaming, remux/transcode, and verified local playback separately.
- Smart transition mode protects authored consecutive album/live/classical gapless continuity; appropriate non-album listening uses smart transitions with bounded verified fallback behavior.
- Provide manual transition overrides, handle skips/seeks/mode changes during overlap, and measure gapless boundaries and fade envelopes rather than inferring them from API names.
- Phone, CarPlay, remote controls, queue, transition state, and DSP all share the same playback authority; expose processing honestly in Audio Details.
- Native MediaPlayer/`MPNowPlayingInfoCenter` metadata must use correct current title/artist/album/duration/elapsed/rate and enabled command state, with generation-guarded cached artwork and no credential URLs beyond the app pipeline.
- Let the system present supported expanded album art and interpolate progress; do not force custom/animated Lock Screen glass, substitute a competing Live Activity, retain stale covers, or spam per-second progress announcements.
- EQ works for streamed, cached, and downloaded music through that engine, including CarPlay playback; do not expose a driving-time EQ editor.
- Smoothly ramp live EQ/preamp/preset/bypass changes without zipper noise or real-time callback blocking; measure clipping/headroom protection and disclose any gain/limiting.
- Restore output profiles using verified route identity with a safe fallback, preserve custom presets, support accessible controls, and never call active processed output bit-perfect.
- Use the current library to prioritize, not cap, codec coverage. Include justified uncommon non-DRM formats and broad streaming/offline/seek/gapless use cases in the qualification matrix.
- Bridge proven C/C++ decoder/demuxer libraries through focused Swift wrappers where needed; do not rewrite codec algorithms or claim universal support without tests.
- Read `docs/CODEC_DEPENDENCY_AUDIT.md`. Evaluate only approved, pinned dependencies, preserve licenses and test complete playback paths.
- Use public specifications and permitted open-source references. Use synthetic fixtures for cloud interoperability checks.
- Never assume Plexamp's private implementation is open-source or needs to be reproduced.
- Spike current official Plex authentication documentation behind a versioned auth boundary; do not freeze a legacy-only flow.
- Separate original source, selected stream, decoded format, processing, and output-route evidence.
- A lossless source does not prove Bluetooth/AirPlay/wired output is lossless or bit-perfect.
- Half-star ratings use a canonical local model; map to Plex only after proving its scale and clear-rating semantics.
- Persist playlist mutations in an outbox and reconcile ambiguous results; do not invent server transactions or exactly-once guarantees.
- Preserve duplicate occurrence IDs, canonical order, pending edits, and recoverable conflict state.
- Download music as verified persistent artifacts with manifests, storage controls, interruption recovery, and offline metadata.
- Original downloads preserve exact available authorized source bytes; lower codec/bitrate profiles require verified server support and truthful delivered-quality labels.
- Keep streaming, automatic-cache, and download defaults separate; changed defaults must not silently re-encode or replace existing downloads.
- Bound automatic Wi-Fi prefetch and eviction; honour metered/constrained/cellular and power/storage policy. Evictable cache must never erase pinned/explicit downloads.
- Cache promotion into a retained download requires matching identity/version/quality/integrity and independent retention accounting.
- Implement every required FE feature path and honest unavailable-content states; missing lyrics/credits or server smart-rule support does not authorize fake data or silent feature deferral.
- Siri/App Intents and widgets share playback semantics with native Lock Screen and CarPlay, with correct isolation, stable entities, retry-safe actions, and no extension-owned player.
- Prove offline cold launch, local collection navigation/search, ready/partial state, stored quality/artwork, and reference-safe deletion without contacting Plex.
- Exercise background playback and offline audio on hardware; simulator success is not sufficient.
- CarPlay entitlement/provisioning and actual vehicle/head-unit behavior are explicit first-release qualification gates.

## Privacy and delivery

- Keep the current work cloud-only. Use synthetic metadata and non-musical audio fixtures. Do not sign in, contact a personal library, use private media or publish changes.
- Store Plex tokens in Keychain, never in source, logs, URLs shared externally, fixtures, or screenshots.
- Keep account/server identities separate and credentials confined to verified authorized origins.
- No global TLS/ATS bypass, unsupported media access, unlicensed asset scraping, or automatic external telemetry.
- Do not publish, submit to Apple, modify Developer-account administration, or purchase memberships without authorization.
- Continue reversible work autonomously; request only genuinely missing external inputs after dependent work is concrete.
- Add meaningful tests for state/sync/playback/download risks, not tests that merely mirror trivial UI code.
- Keep exact build/runtime/device evidence and distinguish implementation complete from release qualified.
- Physically verify Lock Screen/Control Center lock/unlock, rapid tracks/slow artwork, long names, VoiceOver, seeking, route/interruption changes, and streamed/downloaded background audio.
- If 27.2, entitlements, credentials, or hardware are absent, finish independent work and report the precise qualification gap.
