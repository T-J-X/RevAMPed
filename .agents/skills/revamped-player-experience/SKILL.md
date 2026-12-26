---
name: revamped-player-experience
description: Compose and critique RevAMPed native Now Playing, mini-player, player utilities, and device-local import/library flows on iOS, iPad and Mac. Use for sustained visual and interaction polish with real Artwork, Visualizer and Lyrics tasks; shared backend implementation uses its assigned domain skills and owners.
---

# RevAMPed player experience

Make the music and the person's next action unmistakable. RevAMPed's direction is vivid, energetic, artwork-led and native Liquid Glass. Distinctiveness comes from content composition, typography and interaction, not a repeated gradient panel applied to every destination.

## Establish the actual slice

Read [the shared contract](../../../AGENTS.md), the closest platform/folder instructions, [design direction](../../../docs/DESIGN_DIRECTION.md), [the full feature contract](../../../docs/FEATURES_AND_OPTIONS.md), [polish handover](../../../docs/PRODUCTION_POLISH_HANDOVER.md) and [current queue](../../../docs/POLISH_WORK_QUEUE.md). Inspect the assigned source and its live owners before editing; guidance does not transfer a file lease. Freeze the model/shared inputs with the orchestrator and request contract changes from their owner.

Choose a concrete journey and representative content: importing music then playing an album, adding a repeated song to a playlist, selecting a visualizer in Now Playing, or supplying missing lyrics. Include its empty, populated, loading, partial and failure states. An attractive populated player alone does not finish the journey. Preserve every v1 essential; the local-first wave parks further Plex implementation, not its protected data or release gates.

## Compose for the active content

Use the [current player and twenty-design amendments](../../../docs/FEATURES_AND_OPTIONS.md) and their accepted queue handoffs as the product/frozen-consumer contracts. A requirement in that document is not evidence that its component or API is already implemented.

| Mode or surface | Content decision and functional requirements |
| --- | --- |
| Artwork | The actual cover is the visual anchor. Preserve its pixels/aspect and use the shared extracted palette for surrounding atmosphere. Title, artist and album have deliberate hierarchy; long names wrap without pushing transport offscreen. Missing art has a clear abstract fallback, not an invented artist photo. |
| Visualizer | Replace the player artwork stage with the selected genuine renderer. All 20 designs and artwork/mood/custom/playlist palette controls belong to that listening surface. Each design needs a distinct spatial/motion composition, not a renamed color variation. Initial Artwork and transient explicit Full HD/4K selection respect the frozen contract; communicate lower/higher power. Distinguish requested dimensions from completed 1920×1080/3840×2160 render pixels; missing finite playback levels means explicit artwork-only response. |
| Lyrics | A reading surface with comfortable measure, semantic text and clear provenance. Plain text stays plain; supplied timed cues follow actual playhead/seek with stable repeated cues. Absent lyrics offers the real Add Lyrics path; malformed/replacement/failure retains prior material and useful recovery. Never insert fabricated lyrics or credits. |
| Mini-player and utilities | A compact current-track anchor with real transport and a clear full-player path. Queue, route, sleep, EQ and Audio Details use deliberate native disclosure. Keep playback visible and utilities usable when resizing; no competing player, duplicate command authority or permanent wall of secondary buttons. |
| Import and library | Explicit On this device/On this Mac source and native Add Music picker; browse real committed originals while import progresses. Import results and transfer jobs are distinct from music browsing. Useful local album/artist/song/search/playlist actions require validated catalog identities; do not infer Plex access from a preference or manufacture media parts. |

Use an intentional type scale and spacing from existing native/design tokens: content title, supporting metadata, transport, then utility facts. Avoid promotional headers that consume the player or empty library. iPhone/iPad layouts respond to available width and Dynamic Type; Mac has a desktop split workspace, pointer metrics, multi-selection and keyboard access. A stretched phone player is not Mac parity.

Native toolbar, sheet, picker, menu and button chrome supplies functional glass first. Keep lyrics, artwork and long result lists legible as content. Custom glass groups related controls without stacking independent glass layers or reducing ancestor opacity. Scope any dark artwork field to that stage; the whole player and its utilities still obey System/Light/Dark.

## Critique the task, then correct it

Inspect an actual rendered candidate with the sole runtime driver recorded in the active queue. The current owner is queue-writing chat `01a0f0e5-44c5-7953-9b68-1610e5eebf40`, represented by `/root` in its collaboration tree; another chat's `/root` is not that lease. Other workers request bounded evidence or use explicitly labelled isolated studies. A fixture must identify synthetic music/art/audio and exercised states. It cannot stand in for a real import, provider, Plex, physical route or Lock Screen result.

Ask concrete questions against the candidate:

- Does the cover, visualization or lyric text lead the composition, with transport easy to locate in each mode?
- Can the person complete the chosen task with touch, keyboard and VoiceOver, including cancel, retry, duplicate choice and undo? Does every control cause the described real action?
- Do narrow/wide sizes and long metadata retain readable hierarchy and reachable actions? Does the Mac sidebar/queue inspector leave useful space for content?
- Is scope clear: imported original versus Plex download, active local library versus locked Plex person, known source facts versus unverified output?
- Does a failed operation preserve the draft, queue occurrence order, selection and protected originals? Can a stale context completion replace current artwork, lyrics or results?

Correct the highest-impact composition or flow defect in owned files, render again, and repeat while meaningful defects remain. A passing build is an input to this loop. Do not stop at a mockup, generic recommendation or one screenshot while the actual task remains unfinished. Report a blocked dependency precisely and continue an independent ready slice assigned by the orchestrator.

## Acceptance that supports a claim

Retain candidate/source identity, exact entrypoint/task, fixture versus real content, commands actually run, runtime/device/window size and observed result. Use PASS, FAILED, NOT RUN and BLOCKED accurately.

| Check | Evidence needed |
| --- | --- |
| Appearance/layout | Light and dark; narrow and wide; long/missing/bright/dark covers; utility presentation; iOS accessibility Dynamic Type and Mac deliberate text sizing. Inspect key/non-key native window appearance separately from app/scene activity. |
| Accessibility/interaction | VoiceOver order and current/selected states; visible keyboard focus; pointer-only and keyboard-only Mac tasks; contrast, reduced transparency and Reduce Motion; reachable cancel/add/undo and honest unavailable reasons. |
| Player continuity | Artwork↔Visualizer↔Lyrics plus queue/route/EQ utility transitions use the same playback/queue/DSP authorities. Closing a window or dismissing a mode releases only its renderer/requester and does not stop another requesting surface or music. |
| Energy/rendering | Off, hidden/obscured/offscreen, inactive/background scene or app, Reduce Motion, Low Power and serious thermal states suspend optional continuous rendering/analysis under the frozen lifecycle contract. Non-key window appearance alone is not an audio-stop instruction. Explicit retry handles failure. Render readback proves dimensions only; sustained cadence/energy and physical display/audio claims need their own measurements. |
| Import/catalog/recovery | Native picker success/cancel/partial/provider failure and local search; repeated playlist add/remove/move/undo; disconnected relaunch paused; context switch with delayed callbacks. Source files and protected originals remain intact, and device resolution never falls through to Plex. |

No fake controls, fabricated suggestions/meters, decorative telemetry, new cloud service or new playback/storage/artwork/DSP authority. Quality badges report inspected source, delivered representation, processing and output as separate facts. Simulator layouts do not qualify physical glass/audio, iOS Lock Screen or CarPlay; those full-v1 gates stay visible.

## Focused technical routing

- Swift/UI changes: [Swift development](../swift-best-practices/SKILL.md), [SwiftUI specialist](../swiftui-specialist/SKILL.md), [SDK 27 guidance](../swiftui-whats-new-27/SKILL.md) and [native UI patterns](../swiftui-ui-patterns/SKILL.md); load the relevant dataflow/structure/collection/SDK reference and verify new symbols in the installed SDK.
- Glass/motion: [Liquid Glass](../liquid-glass/SKILL.md), its [availability firewall](../liquid-glass/references/availability-and-sdk27.md), [custom glass](../apple-swiftui-custom-liquid-glass/SKILL.md), [glass motion](../liquid-glass-motion/SKILL.md) and [Apple motion](../apple-motion-feel/SKILL.md). Prefer existing named motion intent and native transitions; authored motion owns its Reduce Motion branch.
- Real source/quality/level claims: [audio fidelity](../revamped-audio-fidelity/SKILL.md). Playlist/queue occurrence recovery: [playlist synchronization](../revamped-playlist-sync/SKILL.md). Authorized Plex work when its packet resumes: [Plex integration](../revamped-plex-integration/SKILL.md).
- Broader visual restructuring: [design guidance](../frontend-design/SKILL.md), adapted to native SwiftUI. Runtime jank: [SwiftUI performance audit](../swiftui-performance-audit/SKILL.md), using measured traces through the assigned runtime owner.
