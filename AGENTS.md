# RevAMPed — shared agent contract

## Scope and precedence

Use the [task index](TASKS.md) to find the relevant acceptance checks. The [current board](docs/POLISH_WORK_QUEUE.md) governs this cloud continuation. Resume the signed private `T-J-X/RevAMPed` source and its reviewed checkpoints. Preserve interrupted edits and useful test receipts before reconciling. Check GitHub heads, open reviews, local changes and the closest guidance before editing. Compare the signed tree with the last review tree. A merge commit can already contain the complete candidate. The original iOS/iPadOS and Mac hosts share Swift packages. CarPlay runs through the phone. Windows WPF and Android studies share portable code and remain first-release qualification targets.

Keep Listen, Library, Search and Now Playing focused on music. Account management belongs in **Settings → Connected Services**. Support authorized personal Plex libraries and local DRM-free purchases. An approved play decision does not grant download rights. Follow the [service boundaries](docs/cloud/CONNECTED_SERVICES.md). Keep provider-managed content out of personal transitions, EQ, ranking and storage.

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

Read [skills.md](skills.md) and the applicable `SKILL.md` files under `.agents/skills/`. Run `python3 -B scripts/bootstrap_skills.py --check-project` offline. The original lock covers five project trees for Plex, playlist sync, audio fidelity, native player experience and typography. Six additional project skills have separate reviewed hashes. The full historical check also expects 26 external trees. Preserve the original lock and report those omissions. With an authorized archive, follow [offline verification](skills.md#offline-verification-with-the-recovery-archive). Checking the historical bundle confers no tool access. Use installed SDK declarations and current official documentation for missing guidance. Do not fetch or substitute missing skills automatically.

Use [FFmpeg transport](.agents/skills/revamped-ffmpeg-transport/SKILL.md) for strict seeks and pipe replay, [codec qualification](.agents/skills/revamped-codec-qualification/SKILL.md) for format and container coverage and [spatial audio](.agents/skills/revamped-spatial-audio/SKILL.md) for EQ, output profiles and system rendering. For the Apple interface use [Prism materials](.agents/skills/revamped-prism-materials/SKILL.md) and [playback motion](.agents/skills/revamped-playback-motion/SKILL.md). For Daily Listening and Song Mix use [library intelligence](.agents/skills/revamped-library-intelligence/SKILL.md). Keep these six Markdown-only guides separate from the historical archive.

For a playback change, follow [audio fidelity](.agents/skills/revamped-audio-fidelity/SKILL.md) and the [transport checks](docs/cloud/CODECS.md#exact-transport-comparison). Compare both fixture lengths with their own sequential decode. Report signal quality, sample equality and [reference route recovery](docs/cloud/CODECS.md#reference-routes-for-exact-seeking-and-delivery) separately. Keep the strict raw result visible. A Linux replay cannot qualify an Apple route.

## Collaboration and ownership

- One lead owns integration and shared contracts. One owner per file per execution wave.
- Independent research, visual explorations, platform-specific implementation, and read-only reviews can run concurrently.
- Assign shared packages to one shared-core owner. Both platform orchestrators consume their stable public interfaces and submit change requests through the packet registry.
- Every packet records scope, owned paths, dependencies, invariants, validation, and integration notes. Do not assign work whose inputs are still being redesigned by another writer.
- Inspect current files before editing. Preserve unrelated work and never discard another agent's changes.
- Use a separate worktree if isolation materially helps; worktrees do not remove API ownership or integration obligations.
- Avoid a ceremonial swarm: delegate useful bounded work, integrate it, and check it.

### Current cloud roles and delivery

- The lead owns integration, the single active board and signing handoffs. Designate one shared-core writer for the packages, schema, PCM ownership, tests and build membership. Freeze shared interfaces before parallel host work. A worker owns only its assigned paths. Use the current [lead](prompts/PRODUCTION_POLISH_ORCHESTRATOR.md) and [worker](prompts/PRODUCTION_POLISH_WORKER.md) briefs.
- Use independent platform work and bounded read-only review where supported. One driver per native run. Record the real scope and evidence. Historical chat IDs, role files and ACTIVE rows confer no current assignment. No project `.codex` role files are included here.
- Terry requests **GPT-6.3 Astra Fast Persistent** on his normal account allowance. Report the actual exposed controls honestly. No paid fallback or invented agent capacity.
- Cloud only. Use synthetic catalogues, local non-musical fixtures and isolated scratch outputs. No personal device or account access, live sign-in, real media, private key handling, publication, push, merge or deployment.
- Follow [source verification and signing](docs/cloud/RELEASE_REVIEW.md). Export each verified source checkpoint privately for Dot and owner-local GPG signing. Keep the candidate in a separate review worktree while continuing independent changes. Record the exact base, candidate tree, patch checksum and evidence. Continue independent work while waiting for signing or native hardware. Reconcile moved heads before handing off.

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

Keep the [isolated FFmpeg study](docs/cloud/CODECS.md#isolated-ffmpeg-transport-study) opt-in. Run both system checks first. Retain all four receipts separately. Measure raw output, declared timing and the actual source count independently. A successful exit with no decoded audio remains an unsupported delivery path. A patched decoder result cannot clear a stock failure or qualify a native route.

Native audio first; evaluate open-source libraries when a supported format or playback requirement genuinely needs them. Record exact dependency versions, build configuration, selected decoder licences, notices, and binary impact. Do not reverse engineer closed-source internals merely to imitate a branding claim.

Do not invent iOS/macOS 27.2 APIs, CarPlay entitlements, Plex Pass availability, native codec guarantees, server transactions, background execution guarantees, artist image licences, sample-rate guarantees, or test results.

Run the [portable checks](docs/cloud/README.md) and exercise the affected entry points. Keep generated outputs outside the candidate tree. Preserve original test failures. Future authorized live playback can report progress to a server. Scope those tests separately and never use valuable playlists as disposable fixtures.

## Delivery and communication

Proceed with authorized cloud-only, reversible implementation without repeatedly asking for confirmation. Ask only for a material missing credential, external entitlement, preference, or action outside authorization; continue independent work meanwhile. Never ask the user to paste tokens into the repository or conversation.

Report meaningful progress and concrete blockers. A milestone update includes changed files, runnable entrypoints, commands actually run, test evidence, physical versus simulator scope, unresolved risks, and the next independent step.

Use `NOT RUN`, `BLOCKED`, `FAILED`, and `PASS` precisely. A mock-backed preview is not live Plex verification. A simulator screenshot is not physical glass/audio/CarPlay proof. A successful build is not playlist correctness.

The complete first-release brief remains the objective. Do not declare completion while offline, CarPlay, conflict recovery, or a required target-runtime gate is silently absent.
