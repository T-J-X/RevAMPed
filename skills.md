# RevAMPed skill catalog and provisioning

Both applications use one versioned, project-local bundle at [`.agents/skills`](.agents/skills). Each platform has its own routing guide: [iOS](apps/ios/skills.md) and [macOS](apps/macos/skills.md). Read the root [AGENTS.md](AGENTS.md), the platform's `AGENTS.md`, and only the skill entrypoints/references relevant to the current work packet. Do not load every reference into every agent.

Native implementation now exists alongside this instruction pack. Skill examples and old evidence do not establish current runtime support or production readiness. Use [the toolchain baseline](docs/TOOLCHAIN_BASELINE.md), actual SDK declarations, and the [production polish handover](docs/PRODUCTION_POLISH_HANDOVER.md).

## Active cloud inventory

`python3 -B scripts/bootstrap_skills.py --check-project` verifies five original project-authored trees against the [historical lock](.agents/skills.lock.json) and three codec plus three experience skills against [separate SHA-256 pins](scripts/bootstrap_skills.py). Read the relevant entries below. Start with `revamped-player-experience` and `revamped-native-typography` for interface work, `revamped-audio-fidelity` for playback, `revamped-plex-integration` for provider calls and `revamped-playlist-sync` for ordered updates. Use each platform guide for host details.

| Use this project skill | For |
| --- | --- |
| [FFmpeg transport](.agents/skills/revamped-ffmpeg-transport/SKILL.md) | Exact seeks, pipes, explicit recovery and stock versus patched decoder evidence |
| [Codec qualification](.agents/skills/revamped-codec-qualification/SKILL.md) | PCM, lossless, lossy, multichannel and long-tail format controls, presentation timing and licensing |
| [Spatial audio](.agents/skills/revamped-spatial-audio/SKILL.md) | Dolby Atmos and head-tracking evidence, native rendering, Basic and Full EQ, output profiles and sample-level comparisons |
| [Prism materials](.agents/skills/revamped-prism-materials/SKILL.md) | Cover-derived colour, native glass hierarchy, semantic tints, contrast and focus |
| [Playback motion](.agents/skills/revamped-playback-motion/SKILL.md) | Interruptible transitions, visualizer lifetimes, meter freshness and accessible energy limits |
| [Library intelligence](.agents/skills/revamped-library-intelligence/SKILL.md) | Explainable local discovery, private listening and exact preview identity at dispatch |

These are original, repository-scoped Markdown guides. They contain no plug-in, decoder, media or install script. Review changes against official references, run `python3 -B tests/verify-guidance.py` and verify the source inventory before accepting new pins. Keep the historical archive unchanged.

The curated import omits 26 third-party trees, including the previous SwiftUI and screenshot helpers. Their paths below document the original bundle. No global skill or external account is assumed. Keep the full checks and their diagnostics intact. Skip automatic installation and lock refresh. Consult available official SDK documents and [verified tools](docs/TOOLCHAIN_BASELINE.md) where necessary.

## Offline verification with the recovery archive

Use the original private ZIP if available. Keep it outside the checkout. With `recovery_zip` set to its location, run

```sh
python3 -B scripts/bootstrap_skills.py --check --archive "$recovery_zip"
python3 -B scripts/validate_pack.py --archive "$recovery_zip"
python3 -B tests/verify-guidance.py
```

The checks verify the pinned archive and lock, 31 skill trees and 206 files. Five historical project trees must be present locally. The three current audio guides and three experience guides are checked separately. The curated checkout uses the archive to account for the remaining 26 trees, 51 references to their files and 20 handoff links. Validation does not extract, install or execute archived tools. The default checks still report missing local material. An archive match supplies provenance only and grants no new tool access.

## What was provisioned in September

| Provenance | Count | Meaning |
| --- | ---: | --- |
| `local-installed` | 25 | Complete trees reused from this machine's existing skill installation, including available references, scripts, assets, and license files; **not described as downloads**. |
| `upstream-download` | 1 | `screenshot` really downloaded from `openai/skills` using the official skill installer, pinned to commit `49f948faa9258a0c61caceaf225e179651397431`. |
| `project-authored` | 5 | RevAMPed-specific Plex integration, audio fidelity, playlist synchronization, native player experience and native typography guidance. |
| **Total** | **31** | Shared physically once; independently routed by both application prompt packs. |

The [machine-readable lock](.agents/skills.lock.json) records each source type, original source path or immutable upstream commit, frontmatter name, SHA-256 per-file checksums, and a deterministic path-and-content tree checksum. Local snapshots are not assigned invented upstream versions. Supplied licensing and attribution files are retained; absence of a license in an installed source is not permission to relicense it. This personal project bundle does not make a third-party redistribution claim.

Upstream screenshot source: [openai/skills at the pinned commit](https://github.com/openai/skills/tree/49f948faa9258a0c61caceaf225e179651397431/skills/.curated/screenshot). The initial installation used the existing official `skill-installer/scripts/install-skill-from-github.py` with `--ref`, `--dest`, and `--method download`. No global skills were overwritten, and no `sudo` or account changes were performed.

## Original bundle integrity and recovery

Historical commands follow. During cloud work use only the read-only checks. Restoring dependencies or rewriting the lock requires a separately scoped dependency change.

```sh
# Read-only and offline; verifies all expected file contents and paths.
python3 scripts/bootstrap_skills.py --check

# With a complete bundle this is also offline and changes nothing.
# Otherwise restores only whole missing trees; never overwrites an existing tree.
python3 scripts/bootstrap_skills.py

# Checks required authored documents, local Markdown links, skill frontmatter,
# custom skill registration, and every locked skill checksum.
python3 scripts/validate_pack.py

# After intentionally editing registered project-authored skills only:
python3 scripts/bootstrap_skills.py --refresh-lock
```

The bootstrap stages a recovery, validates its recorded hash, then installs it. A missing downloaded skill is recovered from its immutable GitHub archive using a standard-library downloader; a missing locally reused skill is recovered only if its recorded original installation still exists and matches the lock. A missing custom skill or unavailable original local source must be recovered from the repository/version control. Existing edited or incomplete trees are reported, not overwritten. `--refresh-lock` refuses vendor changes and updates only registered project-authored skills. New third-party versions require deliberate provenance review and a new pin, not a hash refresh that silently accepts drift.

The five authored guides are available at their project paths. Checking the archive does not install additional trees. Host discovery can differ from the historical inventory. These scripts do not install MCP servers, grant macOS permissions, enable CarPlay entitlements, or make unavailable tools appear.

## Shared Swift, UI, and motion skills

| Entrypoint | Use in RevAMPed |
| --- | --- |
| [swift-best-practices](.agents/skills/swift-best-practices/SKILL.md) | Historical Swift guide named **`swift-development`**. It is absent from the portable checkout. Use it only when its locked contents are available. |
| [swiftui-specialist](.agents/skills/swiftui-specialist/SKILL.md) | Apple-oriented SwiftUI correctness, Observation, collection identity, invalidation, and relevant API references. |
| [swiftui-whats-new-27](.agents/skills/swiftui-whats-new-27/SKILL.md) | Candidate OS 27 migrations/API changes, always checked against the installed SDK. |
| [swift-concurrency-expert](.agents/skills/swift-concurrency-expert/SKILL.md) | Actor ownership, `Sendable`, cancellation, playback/download tasks, and Swift concurrency errors. |
| [swiftui-ui-patterns](.agents/skills/swiftui-ui-patterns/SKILL.md) | Native navigation, view composition, state ownership, and responsive layouts. |
| [swiftui-view-refactor](.agents/skills/swiftui-view-refactor/SKILL.md) | Focused view decomposition, dependency injection, stable view trees, and Observation. |
| [swiftui-performance-audit](.agents/skills/swiftui-performance-audit/SKILL.md) | Library scrolling, artwork decode/cache churn, animation cost, and measured rendering problems. |
| [liquid-glass](.agents/skills/liquid-glass/SKILL.md) | Full native Liquid Glass support, material hierarchy, platform differences, and accessibility fallbacks. |
| [apple-swiftui-custom-liquid-glass](.agents/skills/apple-swiftui-custom-liquid-glass/SKILL.md) | Custom glass surfaces and groups; load together with `liquid-glass` and `liquid-glass-motion`. |
| [liquid-glass-motion](.agents/skills/liquid-glass-motion/SKILL.md) | Glass continuity/morphing, motion composition, and SwiftUI animation implementation. |
| [apple-motion-feel](.agents/skills/apple-motion-feel/SKILL.md) | Intentional Apple-platform spring/easing choices, gestures, interruptions, and Reduce Motion. |
| [frontend-design](.agents/skills/frontend-design/SKILL.md) | Visual direction, expressive hierarchy, artwork-led layouts, typography; adapt design guidance to native SwiftUI, not a web stack. |
| [revamped-native-typography](.agents/skills/revamped-native-typography/SKILL.md) | Font family/weight/width choices, SF optical sizing, accessible reading hierarchy and distinct phone/Mac sizing; compare actual native text before bundling a custom font. |
| [imagegen](.agents/skills/imagegen/SKILL.md) | Optional original bitmap assets or visual explorations when an available image-generation tool is suitable; never invent artist metadata or substitute a UI screenshot for working controls. |

## Platform integration and verification skills

| Entrypoint | Routing |
| --- | --- |
| [app-intents-specialist](.agents/skills/app-intents-specialist/SKILL.md) | Both: playback/library App Intents, execution semantics, and confirmation/data handling when relevant. |
| [app-intents-whats-new-27](.agents/skills/app-intents-whats-new-27/SKILL.md) | Both: candidate OS 27 App Intents additions, backed by SDK evidence. |
| [modernize-tests](.agents/skills/modernize-tests/SKILL.md) | Both: meaningful Swift Testing suites, async state transitions, protocol fakes, and regression coverage. |
| [device-interaction](.agents/skills/device-interaction/SKILL.md) | iOS device/simulator proof and supported platform UI inspection; verify tool availability first. |
| [ios-debugger-agent](.agents/skills/ios-debugger-agent/SKILL.md) | iOS only: build/run/debug through XcodeBuildMCP if installed; otherwise document the tool gap and use available Xcode tooling. |
| [xcode-mcp-research](.agents/skills/xcode-mcp-research/SKILL.md) | Both: research-only Xcode-native context via the Apple bridge when available; respect this skill's read-only scope. |
| [screenshot](.agents/skills/screenshot/SKILL.md) | Both: actual desktop/app evidence when needed and permitted. iOS simulator capture should prefer simulator-specific tooling. |
| [audit-xcode-security-settings](.agents/skills/audit-xcode-security-settings/SKILL.md) | Both: an explicit build-setting/security review when that work packet calls for it, not arbitrary changes during UI work. |

## Domain and coordination skills

| Entrypoint | Use in RevAMPed |
| --- | --- |
| [revamped-plex-integration](.agents/skills/revamped-plex-integration/SKILL.md) | Plex auth, server discovery, library contracts, metadata provenance, capability evidence, and authorized interoperability. |
| [revamped-audio-fidelity](.agents/skills/revamped-audio-fidelity/SKILL.md) | Source/stream/output quality facts, codec research, direct playback/transcode fallback, and honest quality badges. |
| [revamped-playlist-sync](.agents/skills/revamped-playlist-sync/SKILL.md) | Durable ordered playlist editing, offline operations, conflicts, reconciliation, duplicates, ratings, and user-data integrity. |
| [orchestrate-batch-refactor](.agents/skills/orchestrate-batch-refactor/SKILL.md) | Architect/orchestrator: dependency-aware work packets, disjoint ownership, shared contracts, and integration checkpoints. |
| [review-swarm](.agents/skills/review-swarm/SKILL.md) | Independent, read-only review at substantial milestones; report evidenced issues and a prioritized fix path. |
| [review-and-simplify-changes](.agents/skills/review-and-simplify-changes/SKILL.md) | Focused code-quality/reuse review and authorized safe fixes after implementation. |
| [bug-hunt-swarm](.agents/skills/bug-hunt-swarm/SKILL.md) | Read-only parallel root-cause investigation when regressions or unexplained failures justify it. |
| [github](.agents/skills/github/SKILL.md) | Only when GitHub issues, PRs, or CI are part of an authorized work packet; copying this skill does not authorize publishing the repository. |

Offline downloads and **CarPlay are first-release requirements**. They are not deferred because no narrowly named CarPlay/download skill exists in the bundle. Implement them from verified Apple APIs, the [architecture](docs/ARCHITECTURE.md), [acceptance criteria](docs/ACCEPTANCE.md), and the platform prompt. CarPlay uses Apple's allowed template/model and requires real entitlement/provisioning evidence; full custom Liquid Glass belongs to the phone/desktop interface, not invented in-car templates.

## Per-agent loading discipline

1. Read the domain skill governing the behavior being changed. Use `swift-development` only if present.
2. For native UI, load the player and typography skills. Consult `swiftui-specialist` and UI/motion helpers when present. Full glass support includes legibility, light/dark parity, Increase Contrast, Reduce Transparency, and Reduce Motion—not glass on every content surface.
3. For Plex/playlist/audio work, load that domain's skill and verify the corresponding upstream source/evidence. Do not copy licensed source into the app merely because it is useful for research.
4. For platform-only work, read that application's guide and keep shared package ownership with the assigned owner. iOS and macOS orchestrators must not concurrently invent incompatible copies of shared contracts.
5. Use research/review skills within their actual scope and tool availability. Explicit user authorization takes precedence over skill suggestions; do not create redundant approval pauses for already authorized reversible implementation.

The [iOS orchestrator](prompts/IOS_ORCHESTRATOR.md), [macOS orchestrator](prompts/MACOS_ORCHESTRATOR.md), and [work packets](docs/WORK_PACKETS.md) retain platform briefs and legacy ownership. The active production-polish queue below governs new assignments after reconciliation; older briefs do not replace an assigned worker role.

## Production polish routing — 2026-09-30

Start with [the handover](docs/PRODUCTION_POLISH_HANDOVER.md), [the active queue](docs/POLISH_WORK_QUEUE.md), and the role's [orchestrator](prompts/PRODUCTION_POLISH_ORCHESTRATOR.md) or [worker](prompts/PRODUCTION_POLISH_WORKER.md) launch brief. The recovered checkout omits the old `.codex/` role files. The current [agent contract](AGENTS.md) describes which roles are active and who owns shared files.

The table preserves the original routing by topic. Apply the active cloud inventory above and the [current role instructions](AGENTS.md) for available skills, model preference and tool access.

| Work packet | Required skill reads and practical use |
| --- | --- |
| Integration/parallel delivery | `orchestrate-batch-refactor`: reconcile existing shared ownership, freeze inputs, assign disjoint packets and integrate evidence. `review-swarm` at substantial boundaries. |
| Plex account/Home/PMS blocker | `swift-development`, `revamped-plex-integration`, `swift-concurrency-expert`; `bug-hunt-swarm` for bounded read-only diagnosis. Separate switch rejection, identity verification and server rejection; no speculative credential fallback. |
| Visual/interaction polish | [revamped-player-experience](.agents/skills/revamped-player-experience/SKILL.md), `frontend-design`, `swift-development`, `swiftui-specialist`, `swiftui-whats-new-27`, `swiftui-ui-patterns`; relevant structure/dataflow/identity references. Use actual native screenshots and task completion to judge progress. |
| Native typography and hierarchy | [revamped-native-typography](.agents/skills/revamped-native-typography/SKILL.md), `swiftui-specialist` localization/modifier references; real content, native SF/default-rounded/width comparisons, iOS Dynamic Type, deliberate Mac sizing and actual legibility. |
| Glass, equalizer titlebar/backdrop and motion | `liquid-glass` availability + platform references, `apple-swiftui-custom-liquid-glass` official article, `liquid-glass-motion`, `apple-motion-feel`; verify backdrop sampling, accessibility, hit regions and active/inactive windows. |
| Playlist/add/queue/import correctness | `revamped-playlist-sync`, SwiftUI collection identity, Swift concurrency. Distinguish local playlists, writable remote playlists and saved offline snapshots; preserve duplicate occurrences and ambiguous-write intent. |
| Audio/EQ/routes/visualizer signal | `revamped-audio-fidelity`, Swift concurrency; shared DSP and renderer owners retain authority. Source, processing, render buffers and physical output need separate proof. |
| Large-library/performance | `swiftui-performance-audit`; measured frame/memory/CPU/energy evidence, bounded image/search work, narrow playhead observation. Use performance instrumentation rather than visual guesses. |
| Offline/quality/cache/storage | Audio/Plex/playlist domain skills + concurrency; verify disconnected cold launch, protected references, partial collections, resumability and unique-byte accounting. |
| Intents/widgets/CarPlay/system media | `app-intents-specialist` and SDK27 companion where relevant; verified native APIs for other surfaces. Actual installed invocation and platform entitlement/device evidence remain separate. |
| Qualification | `screenshot`, `device-interaction` and available Xcode tooling; simulator studies label fixture scope. `audit-xcode-security-settings` for the release-hardening packet, not arbitrary UI edits. |

The original29 locked trees are preserved. The user-authorized September30 native-player guidance adds one registered project-authored skill and closer view instructions; its lock refresh preserves every vendor pin/checksum. Do not assume instructions alone enable an unavailable MCP/thread tool. The orchestrator should discover capabilities at startup and use the documented file mailbox when needed.

The focused native typography guidance adds the 31st tree. Its authored registration preserves all 30 prior entries, including every vendor pin and checksum; it adds no font assets or product-wide font replacement.
