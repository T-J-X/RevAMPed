# RevAMPed macOS skill routing

This file is a platform index, not a second copy of the skills. Both applications consume the repository's pinned project-local skill set at [`.agents/skills/`](../../.agents/skills/) and [`.agents/skills.lock.json`](../../.agents/skills.lock.json).

Follow the [active queue](../../docs/POLISH_WORK_QUEUE.md) for assignments and the [shared contract](../../AGENTS.md) for current model and workflow guidance. Preserve [the production polish handover](../../docs/PRODUCTION_POLISH_HANDOVER.md) and [shared polish skill routing](../../skills.md#production-polish-routing--2026-09-30) as historical context.

Verify the shared bundle from the repository root. See [root skills.md](../../skills.md) for provenance.

```sh
python3 -B scripts/bootstrap_skills.py --check-project
```

This offline check covers eleven project guides. Use the [active catalog](../../skills.md#active-cloud-inventory) for FFmpeg, codec coverage, spatial audio, Prism materials, motion and local discovery. The curated import intentionally omits 26 third-party trees. Treat their entries below as historical reference topics. Do not install them automatically. Verify APIs against official documentation and the active SDK. Check the [toolchain baseline](../../docs/TOOLCHAIN_BASELINE.md) before claiming native tools or test results.

## Project skills and original domain references

Read each available project skill and its references before implementing changes in that domain. Coordinate edits with its owner.

| Skill | Apply to |
|---|---|
| `swift-development` | All Swift implementation, API design, Swift 6 isolation, and compiler remediation. The upstream source directory may be named `swift-best-practices`; resolve the canonical installed path through the lockfile. |
| `swiftui-specialist` | SwiftUI structure, observation, environment, stable list/table identities, localized text, and efficient invalidation; load the topic reference before generating that code. |
| `swiftui-whats-new-27` | SDK 27 `@State`/builder changes, drag-to-reorder, AsyncImage, item-bound alerts, and applicable toolbar APIs; verify macOS availability in the active SDK. |
| `swiftui-ui-patterns` | Native split-view navigation, composition, data flow, and adaptive Mac layouts. |
| `liquid-glass` | Native/custom material, Mac chrome, accessibility, availability; always read `references/availability-and-sdk27.md` first. |
| `apple-swiftui-custom-liquid-glass` | Every custom glass implementation/review; read `references/official-article.md` and required companion skills. |
| `liquid-glass-motion` | Glass transitions, morphing, custom motion, Reduce Motion branches, and motion performance evidence. |
| `apple-motion-feel` | Choosing motion tokens, springs, gesture handoff, interruption, and input-responsive feedback. |
| `app-intents-specialist` | Required macOS Siri/App Intents and widget intent integration: stable entities, bounded queries, retry-safe execution, dependencies, configuration intents, localization, and useful errors. |
| `app-intents-whats-new-27` | Required Mac intent execution-mode/version correctness and SDK 27 integration; verify per-platform availability and do not copy iOS-only APIs/tests. |
| `revamped-plex-integration` | Auth, discovery, endpoint evidence, token handling, server capabilities, schema normalization, and sanitized fixtures. |
| `revamped-audio-fidelity` | Broad codec/container coverage, stable Swift-facing C/C++ adapters, streaming/offline paths, true gapless, smart/fixed fades, full EQ/ramped DSP, independent rendition policy, quality provenance, route evidence, and license audit. |
| `revamped-playlist-sync` | Occurrence identity, durable intent, ambiguous retries, conflict resolution, ratings, and cross-client synchronization. |

## Conditional engineering and verification skills

| Skill | Trigger / limitation |
|---|---|
| `orchestrate-batch-refactor` | Substantial multi-agent implementation/refactor planning with precise ownership and dependencies; do not use as an excuse to stop at a plan. |
| `swift-concurrency-expert` | Concurrency review, data race diagnostics, actor/task lifetime, and isolation fixes. |
| `swiftui-view-refactor` | Large view cleanup, stable view trees, Observation flow, and explicit composition. |
| `swiftui-performance-audit` | Jank, high CPU/memory, excessive invalidation, scrolling, and Instruments-oriented investigation. |
| `audit-xcode-security-settings` | Security-focused compiler/analyzer/build setting evaluation for the actual Xcode project. |
| `review-swarm` | Independent read-only regression/security/reliability review of a bounded diff or feature. |
| `bug-hunt-swarm` | Read-only parallel root-cause investigation when a failure needs diagnosis rather than speculative edits. |
| `review-and-simplify-changes` | Targeted quality/reuse review and safe simplification after substantive work. |
| `modernize-tests` | Modernizing a real existing Swift test suite; not mandatory for writing a first meaningful test. |
| `xcode-mcp-research` | Research through Xcode MCP only when available; fall back to CLI/SDK evidence otherwise. |
| `screenshot` | Actual desktop/window screenshots when verification needs them and more specific capture is unavailable. |
| `frontend-design` | Optional aesthetic direction and composition guidance adapted to native Mac conventions, not web UI code. |
| [`revamped-player-experience`](../../.agents/skills/revamped-player-experience/SKILL.md) | Player, utilities, music import and native task review. |
| [`revamped-native-typography`](../../.agents/skills/revamped-native-typography/SKILL.md) | Font family/width/weight and readable hierarchy, deliberate Mac sizes, compact window/task reachability and native localized render comparison. |
| `imagegen` | Original raster fixture/brand/illustration assets when useful; never fabricated evidence of a running app. |
| `github` | Only when an authorized task requires GitHub PR/issues/CI operations. |

## Topic-specific reference routing

- SwiftUI data flow: `swiftui-specialist/references/dataflow.md`; view decomposition: `structure.md`; tables/lists: `foreach.md`.
- SDK 27 reorder: `swiftui-whats-new-27/references/reorderable.md`; state migration: `state-macro.md`; toolbar: `toolbar.md`.
- Mac glass: `liquid-glass/references/appkit-and-mac-windows.md`, following the availability firewall.
- Custom glass: `apple-swiftui-custom-liquid-glass/references/official-article.md` plus material/container references in `liquid-glass`.
- Glass motion: `liquid-glass-motion/references/morphing.md`, `reduce-motion.md`, and `performance-and-instrumentation.md` as needed.
- App Intents: `app-intents-specialist/references/execution-model.md`, `entities-and-queries.md`, `dependencies.md`, and `configuration-intents.md`; SDK execution modes: `app-intents-whats-new-27/references/execution-modes.md`.
- Cross-check every exact new API signature against Apple documentation and the active SDK; skill prose is not proof that a symbol exists in this installed seed.

## Downloads and compatibility application

- Apply SwiftUI layout/data-flow, glass/motion, and performance guidance to Downloads as a first-class offline music library with art grids, artist/album/playlist navigation, track tables, local search, sort, Ready/Partial/quality filters, and separate transfer-job chrome.
- Apply Plex integration to direct authenticated server streaming, and audio fidelity to independently verified HTTP and local-file paths; never infer streaming support from a file decoder's existence.
- Apply playlist synchronization to saved snapshot versus live membership, duplicate occurrence order, offline edits, and shared downloaded-asset references; bulk local removal must preserve remote music and other retained copies.
- Use the audio research matrix to pursue broad non-DRM coverage, not only the current inventory. Established open-source C/C++ wrappers are compatible with a Swift app; source downloads and decoder rewrites are not evidence of working support.
- Qualify disconnected cold-launch artwork browsing, local search, partial album detail, truthful saved quality/storage, and safe bulk removal as product behavior, not merely background-download infrastructure.
- Read [Settings and playback specification](../../docs/SETTINGS_AND_PLAYBACK_SPEC.md) before engine/settings/cache work. True gapless and smart fades are v1 requirements; automatic album preservation, user overrides, measured transitions, and truthful DSP labels must agree across windows and platforms.
- Full 10-band EQ is also v1: preamp, factory/custom presets, per-output profiles, response curve, bypass, live smooth ramps, headroom/clipping safety, one shared stream/download DSP path, and measured output. Apply audio/concurrency and accessible native UI guidance together.
- Read [Features and options](../../docs/FEATURES_AND_OPTIONS.md) as mandatory v1 scope. Smart playlists, sleep timer, queue history/undo/restore/save, lyrics/credits, private statistics/bookmarks, import/export, cleanup suggestions, command/search, Siri/App Intents, and widgets all require owned implementation and `FE-*` release evidence.
- Apply Plex/playlist/domain skills to smart rules and interchange, Swift concurrency to timer/queue recovery, and artwork/provider provenance discipline to permitted lyrics/credits with embedded/local and unavailable paths.
- Apply App Intents skills to actual Mac app/extension targets and public supported system surfaces, sharing stable commands/entities without launching a separate widget audio engine; previews and shared stubs are not release proof.
- Apply audio/Plex guidance to independent streaming, automatic-cache, and download profiles: byte-preserving Original plus actually verified lower server renditions, with no silent replacement when defaults change.
- Apply concurrency, storage, and quality guidance to bounded eligible-Wi-Fi cache. Expensive/constrained paths, low disk, eviction, and shared-file references must not jeopardize current playback or protected Downloads.

## Avoid irrelevant setup

Do not install or activate PXEase/PXE, Windows game-porting, Metal 4, menubar-only, Tuist, or SPM-app-packaging skills solely because they appear in the global catalog. Add a new skill only when an actual RevAMPed work packet needs its subject. A future optional shader/visualizer may justify a narrow graphics skill then; basic animated backgrounds do not justify an entire renderer stack now.
