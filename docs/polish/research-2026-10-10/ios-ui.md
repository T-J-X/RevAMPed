# iPhone/iPad UI research — 2026-10-10

Owner: `/root/finish_ios_gui_research_20261010`; write scope: this report only. Root chat `01a0f0e5-44c5-7953-9b68-1610e5eebf40` retains queue/source/compiler/runtime/GUI authority. No production edit, build, test, playback or GUI action occurred. A bounded read-only explorer spawn was rejected by host capacity.

The five recommendations below are source-derived defects or missing delivery, **not current visual judgments**. Implementation and actual task verification remain separate. The vivid, energetic, artwork-led native Liquid Glass brief, five phone destinations and first-class iPad adaptation remain the product direction.

## Current source and evidence boundary

Audited actual production files, not the historical e029/f267 routing proposal. Short SHA-256 bindings at inspection:

| File | SHA-256 prefix |
| --- | --- |
| `apps/ios/Features/RootView.swift` | `bdda57f4efe52acc` |
| `apps/ios/Features/ListeningViews.swift` | `3da9661291269a99` |
| `apps/ios/Features/LibraryViews.swift` | `402730af64b2c5d5` |
| `apps/ios/Features/DownloadedPlaylistViews.swift` | `e205a8e52978b16b` |
| `apps/ios/Features/PlaylistViews.swift` | `b987efaaa6e33658` |
| `apps/ios/Features/PlayerViews.swift` | `27683519fd6e514c` |
| `apps/ios/Composition/AppModel.swift` | `94f32c86f6a2bf7c` |

`git rev-parse HEAD` returned an ambiguous/unborn HEAD: use source hashes, not a claimed commit. The queue ends on 2026-10-03 with source/build studies and GUI preparation. It retains the iOS supervisor deadline **FAILED** despite child build success. No current whole-source installation/capture is established here. Current GUI, physical glass, 27.2, Lock Screen and CarPlay checks are **NOT RUN here**.

### Genuine composition already present

| Surface | Actual source behavior | Important limits |
| --- | --- | --- |
| Root navigation | Five native labeled tabs, search role, `.sidebarAdaptable`, current-track accessory, navigation stacks, global queue/settings; source changes retire presentation. | iPad resize/sidebar, focus and accessory tasks unverified. |
| Listen | Artwork hero, prepared album shelf, device import/recovery/recent additions, loading/retry; catalog completion fences current input/context. | No direct Favourites entry; no visual acceptance. |
| Downloads Music | Real `offlineTracks`, album/artist/track browsing, local search, per-category sort, grid/list adaptation, Favourites filter, separate Transfers sheet. | Music empty/read state and refresh problem below; ready/partial and retained-quality filters and a deliberate bulk Storage surface are still absent from this browser. |
| Saved playlists | Cached mosaics, context/read fences, local search, repeats, available/total counts, timestamp/provenance, downloaded-only Play/Next/Queue, retry/scoped removal. | e205 empty routes/title growth already exist. Snapshots do not prove live membership or complete albums. |
| Favourites | Shared context/revision projection, real heart controls, loaded/loading/last-confirmed/failure/retry/empty states, scope text separating loaded, device and downloaded music. | Present as a Tracks filter, not a directly reachable collection destination. Favourite identity is not a star rating or download state. |
| Plex playlists | Source/loading/retry/read/play/download; occurrence-keyed rows and independent queue. Real local/device editors remain separate. | No iOS remote create/edit/recovery consumer. Local sheets do not edit Plex. |
| Now Playing | Actual Artwork/Visualizer/Lyrics selection, shared artwork atmosphere, wide two-column versus narrow/accessibility stacked composition, real transport/queue/EQ/details/route/sleep/heart. Long full-player metadata wraps. | Scrub lifetime defect below. Mini-player text caps at `xxxLarge` and title is one line; this is an accessibility/layout risk needing AX-size captures, not proof of illegibility. |

Source fallbacks do not prove rendered geometry, contrast or focus. Required captures include missing/bright/dark art, long mixed-script metadata and loading/partial/empty/failure.

## Current official research and installed declarations

Queried official Apple sources on 2026-10-10. Browser results supplied official indexed text; a read-only HTTPS fallback fetched live adoption/custom-glass Markdown with HTTP 200. HIG `.md` guesses returned 404 and are excluded; HIG findings use the actual official indexed articles.

1. **Keep native navigation as the functional glass layer.** Apple separates controls/navigation from content, recommends standard components, and warns that custom chrome backgrounds can obscure its material and scroll edges. RevAMPed already has native tabs/toolbar/accessory scaffolding; improve the journeys and content hierarchy within it, keeping original covers and extracted artwork atmosphere. [Adopting Liquid Glass](https://developer.apple.com/documentation/technologyoverviews/adopting-liquid-glass).
2. **Preserve destination state and truthful empty destinations.** Apple's tabs guidance supports labeled, available destinations and preserved navigation within each section. Its iPad pattern allows a tab bar to become a richer sidebar. The five-phone-tab count is RevAMPed's choice, not an Apple mandate. A native iPad top bar/sidebar is not a stretched phone layout; verify the actual resized experience. [Tab bars](https://developer.apple.com/design/human-interface-guidelines/tab-bars), [SwiftUI tab navigation](https://developer.apple.com/documentation/swiftui/enhancing-your-app-content-with-tab-navigation).
3. **Group actual custom glass functions.** Apple documents containers, effect ordering after appearance modifiers and bounded onscreen effects. These defects need no decorative gradients/custom tab bar/new player. [Applying Liquid Glass to custom views](https://developer.apple.com/documentation/swiftui/applying-liquid-glass-to-custom-views).
4. **Let text and layout grow.** Apple asks for large-text support and adaptation across window, orientation, locale and text-size changes. Native material adaptation does not prove the custom text/tap/focus composition. Use AX3 and AX5 task checks and reflow rather than treating the mini-player cap as qualification. [Accessibility](https://developer.apple.com/design/human-interface-guidelines/accessibility), [Layout](https://developer.apple.com/design/human-interface-guidelines/layout), [Larger Text evaluation criteria](https://developer.apple.com/help/app-store-connect/manage-app-accessibility/larger-text-evaluation-criteria).
5. **The accessory's placement is a real layout input.** Apple's accessory documentation describes expanded and inline presentations and an environment value for adapting its content. The player-open control, actual transport and final list row need verification in each supported presentation. [Tab bottom accessory](https://developer.apple.com/documentation/swiftui/view/tabviewbottomaccessory(content:)), [Accessory placement](https://developer.apple.com/documentation/swiftui/tabviewbottomaccessoryplacement).

Read actual local Swift/SwiftUI/SDK27, player, typography and glass/motion entrypoints and relevant references. Remote editing also follows playlist-sync and architecture/acceptance occurrence/journal contracts.

**SDK corrections:** selected developer path is `/Applications/Xcode-beta 2.app/Contents/Developer`; directly read its simulator arm64 SwiftUI/SwiftUICore interfaces, without compiling. Accessory placement is **`.inline`/`.expanded`**, not the local guide's `.collapsed`. `tabViewBottomAccessory(isEnabled:)` starts at iOS **26.1**, simple overload at 26.0. SwiftUICore line 3064 declares `glassEffect(_:in:)`; the local accessibility reference's `isEnabled:` overload was not found. `AdaptableTabBarPlacement` offers `.automatic`/`.tabBar`/`.sidebar`, not `.bottomBar` (a different type has that symbol). Installed declarations win. No packet needs invented 27.2 APIs.

## Five bounded production packets

All are **recommendations requiring reconciled root source grants**, not assignments or transferred leases. Downloads/Favourites packets overlap consumer files and must be serialized. Plex mutations are full-v1 implementation, not cosmetic polish.

### 1. Preserve the occurrence targeted by a seek gesture — smallest independent fix

**Source:** `apps/ios/Features/PlayerViews.swift:273` (`PlayerTimeline`); reference-only `apps/ios/Composition/AppModel.swift:1458`.

The slider saves only a position and editing flag. Release calls `model.seek(to: scrubPosition)` without the library/queue occurrence that started the gesture. An external Next command, automatic transition or queue replacement during the drag can make the release seek the newly current song. `AppModel.seek` admits a **fresh current** queue command and synchronously calls the existing playback authority; it does not accept an expected earlier context/entry. This is a source-derived stale-target defect; actual reproduction is **NOT RUN**.

**Exact owner scope:** only `apps/ios/Features/PlayerViews.swift`, confined to `PlayerTimeline`. Capture `libraryPresentationID` and `playback.currentEntryID` on gesture admission, compare both immediately before the synchronous existing `model.seek(to:)`, and cancel the scrub when either identity changes or the view disappears. Use queue-occurrence identity, including identical repeated tracks. Keep ordinary seeks usable and do not add a second command authority. MainActor guard followed by the synchronous call requires no new AppModel/shared API.

**Acceptance:** normal touch drag commits to the same occurrence; begin on A, advance to B before release, and confirm B has no stale jump; repeat with two queued occurrences of the same track and source/person change. On iPad, resize during a same-occurrence scrub and use the keyboard. VoiceOver adjustable seeking must actually change playback position; verify its Slider callback path rather than assuming it matches touch `onEditingChanged`. AX3/AX5 time/status text and slider stay reachable. Inspect source/compile separately from the actual interaction/position evidence.

### 2. Make Downloads Music read/refresh states honest

**Source:** `apps/ios/Features/LibraryViews.swift:195`, `:237`, `:709`; `apps/ios/Features/ListeningViews.swift:425`; reference-only `AppModel.swift:53`, `:2455`, `:2463`.

An empty `offlineTracks` immediately takes the offline-empty branch even when the typed `downloadsSnapshot` has not been read. That branch instructs the person to download a song, including when the selected source is a device-original library. Pull-to-refresh calls `model.refresh()` only for online Plex browsing and then refreshes Favourites; it **never calls `refreshDownloads` for Music**. Saved playlists and Transfers already do actual scoped reads. The Music surface has no truthful separate read/loading/error lifecycle beyond the global error label.

**Exact proposed consumer scope:** `apps/ios/Features/LibraryViews.swift` and `apps/ios/Features/ListeningViews.swift` only, after O-held consumer leases are reconciled. For a current valid DownloadsContext, use existing `refreshDownloads(context:)` on Music refresh, with admission and post-await context guards. Distinguish known-empty retained records, initial unread records and unsupported/device-source guidance. Keep imported originals in Library and existing ready content visible during refresh/failure. A nil snapshot alone cannot distinguish a failed initial read from in-progress reading: if complete failed/loading presentation needs it, request a **typed Downloads read-state contract** from the AppModel owner first, rather than guessing from an unrelated global error or silently widening the source lease.

**Acceptance:** delay initial Store read with zero published tracks; do not show a confirmed empty shelf before it settles. Known-empty has a usable real Library route; device-source guidance explains where originals are. Populate records, pull refresh and observe the genuine current Store read; inject failure and preserve confirmed ready rows/art. Current-source change during read cannot restore old music. Repeat local search/play offline without a server request, narrow/wide iPad, VoiceOver loading/retry focus and AX5 empty/recovery text.

### 3. Preserve Downloads browsing work across Music/Playlists switches

**Source:** `ListeningViews.swift:401`/`:415`, `LibraryViews.swift:126`, `DownloadedPlaylistViews.swift:7`.

`DownloadsView` conditionally mounts two different browsers. Music owns category/query/layout/sorts/Favourites selection in its local State; saved playlists own their local query. Switching segments removes that browser's structural identity, so returning recreates its defaults. Searching Tracks/Favourites, inspecting a saved playlist and returning loses the person's browsing task. This is a state-ownership defect, not a reason to paint another decorative container.

**Exact proposed scope:** `apps/ios/Features/ListeningViews.swift`, `apps/ios/Features/LibraryViews.swift`, `apps/ios/Features/DownloadedPlaylistViews.swift`, serialized with packet 2. Hoist only browser presentation state into a Downloads-lifetime owner and feed explicit narrow bindings/inputs; do not hoist Store data or create a new catalogue authority. Reset at `libraryPresentationID` changes, retain independent Music and saved-playlist search/sort/position. Avoid keeping invisible readers artificially mounted without visibility gating their Favourites/artwork/read requesters.

**Acceptance:** choose Tracks/Favourites, nondefault sort and query; scroll, switch to saved playlists, search there, return and verify each mode's intended state. Repeat after a nested saved-copy detail, failed read and tab switch. Source/person change clears previous-person state. Narrow/wide iPad/sidebar conversion must preserve the task; VoiceOver returns to a meaningful selected control/result and keyboard focus remains visible. Verify the native searchable presentation, not only stored binding values.

### 4. Give genuine Favourites a direct native entry

**Source:** `LibraryViews.swift:175` and `:342`; `ListeningViews.swift:33`; `RootView.swift:19`; reference-only `AppModel.swift:3010`/`:3020`.

The actual Favourites collection is reachable only after opening Library or Downloads, choosing Tracks, then Favourites. Listen has no entry and the iPad adaptable navigation exposes only the five destinations. This fails the requested first-class access even though the scoped Store/projection and robust load/failure states are already implemented. It is a **missing discoverability delivery**, not an absent favourite backend.

**Exact proposed consumer scope:** `apps/ios/Features/LibraryViews.swift`, `apps/ios/Features/ListeningViews.swift`, and only if routing needs it `apps/ios/Features/RootView.swift`; root must freeze the route representation before granting these overlapping files. Provide a clearly labeled direct Favourites entry from the primary Library/Listen composition and a deliberate native iPad navigation equivalent, reusing the same browser/projection/status/heart controls. Preserve the five main phone tabs, local/downloaded/loaded scope statements, source/person fencing and per-surface read visibility. Do not infer a favourite from a rating, deduplicate playlist occurrences, or display fabricated favourite artwork/results. Artist/album favourite semantics require their own contract before expansion.

**Acceptance:** from a populated or empty root, reach Favourites without knowing the Tracks filter; display loading, known empty, stale-confirmed/failure and real retry. Favourite/unfavourite via Now Playing and see the correctly scoped collection update. Test no network, device-versus-Plex source and delayed previous-person completion. Verify iPad tab/sidebar/narrow window, VoiceOver selected state/heart action/focus return and AX3/AX5 labels. Keep this source completion separate from usability and visual acceptance.

### 5. Deliver actual iOS Plex playlist editing — full v1 dependency packet

**Source:** `apps/ios/Features/PlaylistViews.swift:6` and `:99` exposes read/play/download only. Searches across iOS found creation/editing in `Collection/LocalCollectionsView.swift`, `LocalPlaylistDetailView.swift` and `DevicePlaylistViews.swift`, not a remote mutation consumer or AppModel remote facade. Local creation does not satisfy create/edit on Plex. An empty remote playlist therefore has no Add Music action. Remote cards use generic symbols rather than the supplied/cached artwork already achievable elsewhere; visual treatment should follow the genuine editor integration, not substitute for it.

**Bounded implementation waves:** first, sole iOS facade owner in `apps/ios/Composition/AppModel.swift` supplies an explicit context/revision-bound remote playlist presentation and commands over existing shared authorities. Then a consumer owner takes `apps/ios/Features/PlaylistViews.swift` plus new `apps/ios/Features/RemotePlaylistViews.swift` for create-empty/add/searchable destination/rename/occurrence selection/remove/reorder/pending/recovery/undo states. Integrator alone handles `RevAMPed.xcodeproj/project.pbxproj` membership if needed. Shared changes, if genuinely missing, require their owner's separate grant; no concurrent speculative UI/facade redesign.

**Reuse/reference:** `packages/RevAMPedDomain/Sources/RevAMPedDomain/PlaylistMutationModels.swift`, `packages/LibraryStore/Sources/LibraryStore/PlaylistMutationStore.swift`, `PlaylistSyncCoordinator.swift`, `packages/PlexKit/Sources/PlexKit/PlexPlaylistGateway.swift`; the native Mac consumer `apps/macos/Sources/Views/MacRemotePlaylistViews.swift` demonstrates the existing scoped presentation, read-only distinction and recovery shape. Translate to native iPhone/iPad interactions, not a stretched Mac table or copied alternate engine. Preserve persistent occurrence UUIDs, canonical ordering, atomic local intent+journal, account/server lease retirement, uncertain-write reread, safe undo and independent queue. Smart/read-only playlists remain honest states.

**Acceptance:** create an empty disposable remote playlist from the main destination, add A/B/A, select/remove or move only the intended A, rename, undo, disconnect/relaunch/reconnect, inject ambiguous append and conflict/permission failure, and preserve draft/selection/occurrence order. Scope live mutations to a designated disposable playlist. Test touch reorder plus explicit Move actions, keyboard iPad selection, VoiceOver reorder/remove alternatives, AX5 name/duplicate/recovery sheets, large data, loading and empty Add Music. Fixtures prove injected behavior; genuine server read-after-write is separate. This packet is incomplete until the full shared contract and real permitted task evidence exist.

## Integration and actual UI acceptance

Recommended order: packet 1 can be an independent one-file fix; reconcile and serialize packets 2–4 as one native browsing wave; treat packet 5 as facade-then-consumer delivery with shared interfaces frozen first. An independent review must check these exact invariants before root drives each actual candidate.

Root should task-check one bound candidate on small/large iPhone and narrow/wide iPad: light/dark, bright/dark/missing art, long mixed-script names, AX3/AX5/Bold Text, VoiceOver/keyboard, contrast/transparency and live Reduce Motion. Keep transport usable across utilities/destinations. Record device/runtime/build/source, data scope, settings and observed task. Simulator layout/logic does not qualify physical material, energy/audio, Lock Screen, casting or CarPlay.

Ready/partial retained-file filters, quality-aware storage/bulk local removal, all twenty inline visualizer compositions and the rest of FE01–FE27/all37 are still full-release obligations. These five recommendations do not close them. **Report status:** source/official-document/declaration review completed; recommended implementation **NOT RUN**; current whole-candidate UI/accessibility/physical acceptance **NOT RUN**.
