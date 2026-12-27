# RevAMPed Mac view surfaces

These instructions apply to `apps/macos/Sources/Views/`. Follow the current user, [shared contract](../../../../AGENTS.md) and [macOS contract](../../AGENTS.md). This closer routing guide grants no ownership or runtime lease.

Read [Mac skill routing](../../skills.md), the [active polish queue](../../../../docs/POLISH_WORK_QUEUE.md) and the relevant handoff before editing. Activate the actual project-local [player experience skill](../../../../.agents/skills/revamped-player-experience/SKILL.md) for player, utility, import/library flow and sustained native design critique. See the [toolchain baseline](../../../../docs/TOOLCHAIN_BASELINE.md) for current SDK and tool availability. Verify SwiftUI, glass and motion behavior on the target system.

## View decisions

- Use vivid artwork-led desktop composition and native functional glass. Preserve real cover pixels, semantic typography and native titlebar/backdrop continuity. Give Artwork, Visualizer and genuine Lyrics their own content hierarchy while the same real transport remains accessible; all 20 designs/palettes use shared authorities.
- Design for a resizable sidebar/split workspace, multi-selection, visible keyboard focus, context menus, pointer metrics and deliberate Mac text sizing. Inspect minimum/wide, key/non-key and utility-window states separately from app/scene activity. Do not stretch phone controls or claim iOS Dynamic Type on Mac.
- Device imports need explicit On this Mac selection and native Add Music. Browse/play committed local originals during partial import; retain useful local search and playlist add/undo. Imports, Downloads and transfer jobs are distinct. Consume frozen MacAppModel catalog/context/playability/quality/artwork/lyrics APIs; never route an imported item's empty Plex parts to Plex/remote media. Native document-provider selection/recovery remains part of import.
- Preserve duplicate occurrence IDs, manual order, selected rows and drafts through filter/sort/reorder/save failure. A context menu cannot be the only route to a core action. Empty/error states need a truthful local action; no fabricated suggestions, silent success or permanently disabled unfinished control.
- Keep Listen and Now Playing artwork-led. When the library is empty, offer Add Music and one quiet route to [Settings → Connected Services](../../../../docs/cloud/CONNECTED_SERVICES.md) for setup. Keep account management there. Exercise Plex and local-library states with synthetic data, including lock, reconnect and cancellation.

## Ownership and evidence

Check the active queue before editing. MacAppModel, windows, menus, project configuration and shared services follow the current file assignments. Historical handoffs do not grant ownership. Coordinate shared changes through the single core owner. Only the orchestrator writes the queue.

Use one designated driver for any authorized native run. Record source, fixture, command and result. Verify actual Mac tasks across light and dark, narrow and wide, keyboard and VoiceOver, contrast, transparency and Reduce Motion. Check obscured windows, background activity and power behavior separately. Keep physical audio and sustained frame timing open until measured.
