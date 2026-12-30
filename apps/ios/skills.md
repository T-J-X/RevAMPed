# RevAMPed iOS skill manifest

This is the iOS routing manifest, not a second installation of the skills.
The authoritative installation/provenance records are [`../../skills.md`](../../skills.md) and `.agents/skills.lock.json`.
The historical lock supplies five project-authored trees. Six current project guides have separate pins.
Read the available `SKILL.md` and its relevant references before starting work in that domain.

Follow the [active queue](../../docs/POLISH_WORK_QUEUE.md) for assignments and the [shared contract](../../AGENTS.md) for current model and workflow guidance. Preserve [the production polish handover](../../docs/PRODUCTION_POLISH_HANDOVER.md) and [shared polish skill routing](../../skills.md#production-polish-routing--2026-09-30) as historical context.

## Verify offline from the repository root

```sh
python3 -B scripts/bootstrap_skills.py --check-project
```

This offline check covers eleven project guides. Use the [active catalog](../../skills.md#active-cloud-inventory) for FFmpeg, codec coverage, spatial audio, Prism materials, motion and local discovery. The curated import intentionally omits 26 third-party trees. Treat their entries below as historical reference topics. Do not install them automatically. Verify APIs against official documentation and the active SDK. Check the [toolchain baseline](../../docs/TOOLCHAIN_BASELINE.md) before claiming native tools or test results.
Changed or incomplete existing trees are reported, not overwritten; investigate intentional changes rather than silently refreshing vendor hashes.
Preserve provenance and licenses; do not replace pinned skills with arbitrary downloads or copy untrusted installation commands.
Do not claim a skill was downloaded or tools were activated unless actual bootstrap/tool evidence supports that statement.
Current user instructions and root instruction precedence apply when a skill's workflow differs from the authorized task.

## Swift and iOS references in the original pack

| Skill directory | Activation / purpose |
|---|---|
| `swift-best-practices` | Skill name `swift-development`; mandatory Swift architecture, API design, safety, and concurrency baseline. |
| `swiftui-specialist` | Apple guidance for structure, Observation, environment, identity, localization, and current APIs. |
| `swiftui-whats-new-27` | Read topic references before SDK 27 reorder, toolbar, image, state-macro, or builder work. |
| `swift-concurrency-expert` | Actors, isolation, Sendable, cancellation, and strict-concurrency remediation. |
| `swiftui-ui-patterns` | Native navigation, adaptive layouts, state flow, and reusable interface patterns. |
| `swiftui-view-refactor` | Focused view structure, dependency injection, stable view trees, and Observation. |

## Expressive native design and performance

| Skill directory | Activation / purpose |
|---|---|
| `apple-swiftui-custom-liquid-glass` | Custom glass workflow; read the official-article reference before changing glass source. |
| `liquid-glass` | Material/platform correctness; always read `references/availability-and-sdk27.md` before glass work. |
| `liquid-glass-motion` | Glass transitions, namespaces, morphing, Reduce Motion, shaders, and measured motion performance. |
| `apple-motion-feel` | Named animation values, interaction-driven damping, velocity, continuity, and interruption. |
| `swiftui-performance-audit` | Populated-library rendering, invalidation, memory, hitches, and Instruments-guided analysis. |
| `frontend-design` | Substantial visual-direction and hierarchy research, adapted to native SwiftUI instead of introducing a web stack. |
| [`revamped-player-experience`](../../.agents/skills/revamped-player-experience/SKILL.md) | Player, utilities, music import and native task review. |
| [`revamped-native-typography`](../../.agents/skills/revamped-native-typography/SKILL.md) | Font family/width/weight and reading hierarchy; native SF, Dynamic Type/Bold Text, multilingual wrapping and actual iPhone/iPad text comparisons. |
| `imagegen` | Optional original bitmap explorations/assets through actually available image tools; not fabricated artist imagery or a substitute for native UI. |

Full Liquid Glass support remains a product requirement. These skills constrain correct usage; they do not authorize replacing native CarPlay templates with custom glass UI.
Expressive colour and playful motion must remain readable in both themes and degrade correctly under accessibility and energy constraints.
The confirmed five-tab structure is **Listen · Library · Playlists · Downloads · Search**. Design the Downloads destination as an outstanding Offline Library with album/artist/playlist/track browsing, grid/list, local search/filters, cached art, separate transfer tray, and storage management.

## Platform integration and verification

| Skill directory | Activation / purpose |
|---|---|
| `app-intents-specialist` | Required v1 Siri/Shortcuts and widget-action work: execution, stable entities/queries, dependencies, configuration, and retry-safe side effects. |
| `app-intents-whats-new-27` | Required current SDK reference for verified execution modes and relevant App Intents behavior; do not infer availability from a future target version. |
| `modernize-tests` | Modern Swift Testing for meaningful domain, playback, sync, and persistence verification. |
| `device-interaction` | Real simulator/device interaction, UI state, screenshots, and observed behavior. |
| `xcode-mcp-research` | Research-only Xcode-native context; discover tools and respect the skill's read-only scope. |
| `ios-debugger-agent` | Build/run/debug through XcodeBuildMCP when actually available; use honest alternatives otherwise. |
| `audit-xcode-security-settings` | Project compiler diagnostics and security-oriented build configuration review. |
| `review-and-simplify-changes` | Scoped quality, reuse, maintainability, and efficient implementation review. |
| `review-swarm` | Parallel read-only regression, security, reliability, and contract review. |
| `screenshot` | Explicit requested desktop/system capture or when appropriate tool-specific capture is unavailable. |
| `orchestrate-batch-refactor` | Bounded multi-agent work packets, disjoint ownership, dependency scheduling, and integration discipline. |
| `bug-hunt-swarm` | Read-only parallel diagnosis when an actual regression or unexplained failure warrants it. |
| `github` | GitHub issues/PRs/CI only when an authorized work packet requires them; installation does not authorize publication. |

CarPlay has no assumed installed specialist skill. Use authoritative Apple documentation, active SDK interfaces, and real entitlement/runtime evidence.
Record simulator and hardware verification separately; CarPlay and offline downloads remain mandatory first-release acceptance work.

## Project-specific interoperability skills

| Skill directory | Activation / purpose |
|---|---|
| `revamped-plex-integration` | Auth, server capabilities, verified endpoints, credential handling, and authorized interoperability. |
| `revamped-audio-fidelity` | Broad non-DRM codec/container coverage beyond the current library; native capability, justified Swift-to-C/C++ decoder adapters, direct server streams, offline paths, and truthful route evidence. |
| `revamped-playlist-sync` | Duplicate-entry identities, durable outbox, ambiguous writes, rebase, conflicts, and truthful sync UX. |

Read the relevant project skill before implementing its subsystem and refresh its evidence through its assigned owner when server/SDK behavior changes.
Read `docs/SETTINGS_AND_PLAYBACK_SPEC.md` with `revamped-audio-fidelity`: true gapless plus Smart/manual Crossfade are required v1, not deferred enhancements. CarPlay shares the same engine and transition policy.
The same spec owns **required full 10-band EQ**: preamp, factory/custom presets, per-output profiles, response curve, bypass, clipping/headroom, smooth live ramps, and honest DSP. Qualify streamed/downloaded/CarPlay playback together; keep the EQ editor off the driving interface.
Direct Plex streaming and offline downloads are separate mandatory playback paths. The Offline Library needs cold-start navigation/playback, ready/partial and quality filters, snapshot freshness, and reference-safe bulk local removal—not merely a completed transfer.
Automatic eligible-Wi-Fi caching is bounded and evictable, distinct from explicit downloads. Separate streaming/cache/download settings, preserve Original source bytes, negotiate lower profiles, and never silently rewrite existing downloads or evict retained media.
Read `docs/FEATURES_AND_OPTIONS.md` as the required v1 feature contract, including FE gates for smart playlists, sleep timers, queue tools, lawful lyrics/credits, local stats/bookmarks, import/export, nondestructive cleanup, native command equivalents, Siri/App Intents, and widgets. Do not treat these as optional backlog.
App Intents and WidgetKit are concrete owned implementation packets: registered actions plus a built/embedded `RevAMPedWidgets` extension with safe snapshots, supported commands, installation, and integration evidence.
Native Lock Screen/Control Center Now Playing is required: verify public MediaPlayer behavior, current artwork generation guards, metadata/progress/commands, background streaming/offline audio, and physical accessibility/interruption/route tests. Do not substitute unsupported custom Lock Screen rendering or a competing transport owner.
Do not invent extra skill names, tool availability, Apple APIs, Plex endpoints, codec support, or licensing conclusions to fill evidence gaps.
