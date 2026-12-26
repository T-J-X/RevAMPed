# RevAMPed — shared agent contract

## Scope and precedence

RevAMPed is a personal Plex music client with native Swift applications targeting iOS 27.2 and macOS 27.2. The repository now contains native app and shared-package implementations with provisional build/fixture evidence. Do not describe documents, mock data, source presence or a passing build as production readiness or live Plex success.

Follow the current user's instructions first, then this shared contract and the closest platform `AGENTS.md`. The two platform prompts are complementary build briefs, not competing owners of shared code. Skills are focused technical guidance, not permission to change the brief or introduce unrelated workflows. If guidance disagrees with actual SDK declarations, inspect and record the discrepancy before implementation.

Read before implementation:

- [Architecture](docs/ARCHITECTURE.md)
- [Design direction](docs/DESIGN_DIRECTION.md)
- [Acceptance](docs/ACCEPTANCE.md)
- [Research](docs/PLEX_AND_AUDIO_RESEARCH.md)
- [UI and GUI research](docs/UI_GUI_RESEARCH.md)
- [Codec source and dependency audit](docs/CODEC_DEPENDENCY_AUDIT.md)
- [Playback transitions, caching and settings](docs/SETTINGS_AND_PLAYBACK_SPEC.md)
- [Required full feature contract](docs/FEATURES_AND_OPTIONS.md)
- [Toolchain baseline](docs/TOOLCHAIN_BASELINE.md)
- [Work packets](docs/WORK_PACKETS.md)
- [Skill routing](skills.md) and the relevant platform's `skills.md`
- [Production polish handover](docs/PRODUCTION_POLISH_HANDOVER.md) and [active polish work queue](docs/POLISH_WORK_QUEUE.md)

## Non-negotiable product brief

1. Swift and SwiftUI first; narrowly scoped UIKit/AppKit integration where platform behaviour requires it. No web shell or stretched phone interface on Mac.
2. The visual direction is **expressive, energetic, vividly coloured, and fully Liquid Glass**. Use native glass on functional surfaces and native chrome; rich content stays legible. Do not reinterpret this as a muted editorial redesign.
3. Light, dark, increased contrast, reduced transparency, reduced motion, VoiceOver, keyboard access, iOS Dynamic Type and deliberate Mac text sizing are design inputs rather than end-of-project fixes.
4. First release includes online playback, robust playlist management, offline downloads, ratings, honest quality inspection, and **iOS CarPlay**. A missing entitlement is an explicit incomplete release gate, not permission to silently defer CarPlay.
5. Artist/artwork freshness is best-effort and provenance-aware. Never promise current photos or moving artwork that the available providers cannot supply.
6. No source-format badge may imply unverified endpoint fidelity. Source, transport, processing, and output are separate facts.
7. Reliability is part of beauty: preserve the user's queue, playlist order, selection, downloads, and edits under failures.
8. Direct Plex streaming and a premium dedicated Downloads library are equally essential. Downloads has a top-level destination, artwork-rich collection browsing and offline search; transfer jobs live separately from the music view.
9. Codec coverage must go beyond the current library: pursue broad mainstream and long-tail non-DRM support with verified Swift-facing native/open-source backends. Do not hand-rewrite mature decoders in Swift, claim untested perfection, or quietly narrow coverage to a few convenient file types.
10. True gapless playback, smart/manual fades, Wi-Fi caching and selectable download quality are first-release requirements. Automatic transitions preserve contiguous album intent; Original is the maximum download quality. Keep protected downloads separate from evictable cache, and disclose processing instead of claiming crossfaded audio is bit-perfect.
11. Full 10-band EQ, preamp, built-in/custom presets, per-output profiles, response curve, bypass and clipping/headroom controls are first-release requirements for streamed and downloaded playback. Use smooth parameter changes and a single shared DSP authority; the feature contract must not silently demote this confirmed requirement.
12. The user promoted all proposed features to **v1 essentials**: smart playlists, sleep timer, queue history/undo/restore/save, lyrics/credits where reliable data exists, private stats/bookmarks, playlist import/export, non-destructive cleanup suggestions, Mac command search, Siri/App Intents and widgets. The full feature document is a release contract, not an optional roadmap; provider uncertainty requires honest data/fallback states, not silent feature deletion.
13. Beautiful iOS Lock Screen Now Playing is essential. Supply current high-resolution artwork, metadata, time/rate and real controls through the native system presentation; test actual locked-device behaviour. Do not promise arbitrary custom lock-screen layouts, forced expanded artwork or animated artwork unsupported by the installed OS.
14. Plex Home profile selection is required: show the active person, accept protected profile PINs only in native secure fields, preserve bootstrap authorization separately, and clear previous-profile playback/navigation/data before switching. A successful switch followed by failed verification must not be presented as proof of a wrong PIN. The outstanding protected-profile failure is a release blocker until verified live.
15. The user's artwork-atmosphere/visualizer amendment in FEATURES_AND_OPTIONS.md is authoritative: intentional album selection changes decorative colour using the shared extracted palette. Optional Off/Full HD/4K visualization uses actual render dimensions and actual available playback levels, with explicit artwork-only fallback and accessibility/energy gating.

## Production polish mandate — 2026-09-30

The user requests sustained, complete production polish and feature delivery. Playlists, suggestions, Up Next, easy song/album/playlist addition, Mac parity, and equalizer backdrop/titlebar continuity are explicit priorities. Distinctive composition, typography, interaction and reliability matter more than repeated decorative gradients. Retain the vivid brief; do not replace it with a muted redesign.

Polish actual flows in populated, empty, loading, offline, partial and failure states. Fix auth/usability blockers alongside independent visual work. Implement every applicable iOS feature on Mac with native desktop interactions; retain phone-specific CarPlay/Lock Screen gates and provide Mac system-media equivalents. No fake controls, permanently disabled unfinished features, fabricated suggestions or silent scope deletion.

Use the handover and work queue as the current restart point. Older evidence remains historical; recheck source and environment before relying on it. This mandate does not reset or discard work from either platform chat.

## Skills

Use project-local skills in `.agents/skills/`; do not rely on a `skills.md` file automatically activating them. Read the actual relevant `SKILL.md` entrypoints and routed references. Start with Swift development, SwiftUI specialist, and SDK 27 guidance when working on SwiftUI code. Read the glass material, custom glass, glass motion, and Apple motion guidance for glass/motion work.

Run `python3 scripts/bootstrap_skills.py --check` before the first implementation packet. Skills are vendored once for both apps. Do not download unrelated skills or override local/global skill installations. Record an intentional dependency update instead of silently replacing a locked skill.

Use the three RevAMPed domain skills for Plex integration, audio fidelity, and playlist synchronization. Their instructions prevent plausible-looking but incorrect implementations; they are not substitute API documentation.

## Collaboration and ownership

- One lead owns integration and shared contracts. One owner per file per execution wave.
- Independent research, visual explorations, platform-specific implementation, and read-only reviews can run concurrently.
- Assign shared packages to one shared-core owner. Both platform orchestrators consume their stable public interfaces and submit change requests through the packet registry.
- Every packet records scope, owned paths, dependencies, invariants, validation, and integration notes. Do not assign work whose inputs are still being redesigned by another writer.
- Inspect current files before editing. Preserve unrelated work and never discard another agent's changes.
- Use a separate worktree if isolation materially helps; worktrees do not remove API ownership or integration obligations.
- Avoid a ceremonial swarm: delegate useful bounded work, integrate it, and check it.

### Orchestrator and working chat protocol

- Terry's model preference for every RevAMPed chat and delegated agent is **GPT-6.1 Sol, Ultra reasoning, Fast mode**. Project defaults and both reusable roles record it. Preserve this selection when launching or delegating; do not silently substitute a cheaper model. Existing chat selections must be checked separately because saved project defaults do not retroactively switch them.
- Proactively delegate independent analysis, implementation and read-only review. Project `.codex/config.toml` explicitly enables multi-agent tools; `.codex/agents/` supplies reusable roles. These settings do not create sidebar chats or override host capabilities.
- The orchestration role owns assignments, contract coordination, integration and release evidence. The working role implements exact ready packets. Use the two production-polish launch prompts under `prompts/`.
- Record active chat/agent identity, exact owned paths, dependencies, state and handoff in `docs/POLISH_WORK_QUEUE.md`. Never assume an old owner is idle merely because a timestamp is old; reconcile ownership with available tools/mailbox, then record any transfer.
- The orchestrator alone writes the active queue. Workers submit findings through native chat tools or their own uniquely named file under `docs/polish/handoffs/`; the orchestrator integrates those notices. Legacy platform prompts retain product context but do not replace an assigned worker role or establish competing leases.
- Discover native thread tools before creating or messaging user-owned chats. When unavailable, deliver the ready launch prompts and use the queue plus `docs/MACOS_COORDINATION.md`; never type coordination messages into the user's Codex composer or edit private chat databases.
- Only one agent drives the app, simulator, playback or screenshots per execution wave. Other workers use isolated builds/checks and read-only evidence; they do not compete for UI focus or enter credentials.
- Every integration wave has a bounded independent review. Implementations close packets only after their stated checks; production release requires the complete product gates.

## Implementation defaults

- Native Xcode app targets and shared Swift packages; avoid adding a project generator or framework unless a concrete need justifies it.
- Swift 6 language mode with verified concurrency settings. UI state uses modern Observation and small dedicated views. Service isolation is explicit; async does not mean background.
- One playback coordinator per process. Multiple windows, phone scenes, remote commands, and CarPlay issue commands to the same authority.
- A durable local store is the source of truth for immediate UI and pending edits; Plex remains the authoritative remote library/playlist source where supported.
- Stable server/account-scoped identifiers; queue entry and playlist occurrence identities are not track identities.
- Actual media decoding support is discovered through probes, not inferred from filename extensions or generic platform lists.
- Cancellation, retry limits, account changes, low disk, unavailable servers, revoked access, and unsupported formats are designed states.
- No secrets in source, fixtures, logs, screenshot URLs, exported diagnostics, or CI output. Credentials and signing material use Keychain.
- Do not add telemetry or a cloud backend by default to this personal project.

## Research, verification, and honesty

Prefer current official Apple/Plex documentation and actual SDK interfaces. Public open-source client implementations are useful interoperability evidence, not promises that Plex supports every private endpoint forever. Keep versioned capability probes and fixtures.

Native audio first; evaluate open-source libraries when a supported format or playback requirement genuinely needs them. Record exact dependency versions, build configuration, selected decoder licences, notices, and binary impact. Do not reverse engineer closed-source internals merely to imitate a branding claim.

Do not invent iOS/macOS 27.2 APIs, CarPlay entitlements, Plex Pass availability, native codec guarantees, server transactions, background execution guarantees, artist image licences, sample-rate guarantees, or test results.

Start with reversible fixture-based development and non-mutating server inspection. Real playback naturally reports progress; make such behaviour explicit in integration evidence. Playlist/rating mutations used for tests must use a designated disposable library/playlist or explicit user-approved scope; never use the user's valuable playlists as a destructive test fixture.

## Delivery and communication

Proceed with authorized local, reversible implementation without repeatedly asking for confirmation. Ask only for a material missing credential, external entitlement, preference, or action outside authorization; continue independent work meanwhile. Never ask the user to paste tokens into the repository or conversation.

Report meaningful progress and concrete blockers. A milestone update includes changed files, runnable entrypoints, commands actually run, test evidence, physical versus simulator scope, unresolved risks, and the next independent step.

Use `NOT RUN`, `BLOCKED`, `FAILED`, and `PASS` precisely. A mock-backed preview is not live Plex verification. A simulator screenshot is not physical glass/audio/CarPlay proof. A successful build is not playlist correctness.

The complete first-release brief remains the objective. Do not declare completion while offline, CarPlay, conflict recovery, or a required target-runtime gate is silently absent.
