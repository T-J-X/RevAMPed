# RevAMPed iOS feature surfaces

These instructions apply to `apps/ios/Features/`. Follow the current user, [shared contract](../../../AGENTS.md) and [iOS contract](../AGENTS.md). This closer routing guide grants no ownership or runtime lease.

Read [iOS skill routing](../skills.md), the [active polish queue](../../../docs/POLISH_WORK_QUEUE.md) and the relevant handoff before editing. Activate the actual project-local [player experience skill](../../../.agents/skills/revamped-player-experience/SKILL.md) for player, utility, import/library flow and sustained native design critique. See the [toolchain baseline](../../../docs/TOOLCHAIN_BASELINE.md) for current SDK and tool availability. Verify SwiftUI, glass and motion behavior on the target system.

## Feature decisions

- Retain vivid artwork-led composition and native functional glass. Artwork, Visualizer and genuine Lyrics are distinct in-player content modes with readable semantic chrome; all 20 visualizers and real palette choices use the shared renderer/preferences/requester contract.
- Keep five iPhone destinations and adaptive iPad navigation. Narrow/wide layouts, Dynamic Type, long names, VoiceOver, keyboard, light/dark, contrast, transparency and motion settings are implementation inputs.
- Device imports need an explicit selected local context and native Add Music flow. Imported originals remain distinct from Plex Downloads/transfer jobs. Use the app model's validated catalog/playability/quality/lyrics/artwork facade; no fake Plex account/parts, view-owned parsers, device-resolution fallback to Plex/remote media or source-file mutations. Native Files/document-provider acquisition and useful provider-failure recovery remain part of import.
- Preserve occurrence identities, canonical order, queue independence, add drafts, undo and selection through failures/context changes. Empty/partial/error states expose useful real next actions; no unfinished decorative controls or invented content.
- Keep Listen and Now Playing artwork-led. When the library is empty, offer Add Music and one quiet route to [Settings → Connected Services](../../../docs/cloud/CONNECTED_SERVICES.md) for setup. Keep account management there. Exercise Plex and local-library states with synthetic data, including lock, reconnect and cancellation.

## Ownership and evidence

Check the active queue before editing. AppModel, scene composition, feature views and shared services follow the current file assignments. Historical handoffs do not grant ownership. Coordinate shared changes through the single core owner. Only the orchestrator writes the queue.

Use one designated driver for any authorized native run. In the cloud, record the exact source, entry point, fixture, command and result. Keep simulator layouts separate from device evidence for Files import, accessibility, glass, motion, background audio, Lock Screen and CarPlay. Track live Plex and hardware gates independently.
