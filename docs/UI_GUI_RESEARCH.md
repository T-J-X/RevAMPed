# RevAMPed — UI and GUI research dossier

Research date: **2026-09-27**. This is a researched design brief, not a report of a working app, observed competitor screens, or completed usability tests.

The brief is **expressive, energetic, vivid, dynamic, playful, and fully Liquid Glass**. First release includes offline downloads and iOS CarPlay. The user's explicit priority is a beautiful, dedicated **offline music library**, not a download-job browser. Native iPhone and native Mac are separate interaction designs sharing a product language and data contracts.

Read alongside [Design direction](DESIGN_DIRECTION.md), [Architecture](ARCHITECTURE.md), [Acceptance](ACCEPTANCE.md), [Codec dependency audit](CODEC_DEPENDENCY_AUDIT.md), and [Toolchain baseline](TOOLCHAIN_BASELINE.md). This dossier explains the evidence and experiments behind design decisions; the design direction owns final tokens and composition.

## 1. Research method and limits

- Apple HIG and developer articles below were retrieved over HTTPS through their DocC JSON endpoints; **HTTP 200 plus substantive article text** was required to count as checked. A successful HTML shell alone was not enough.
- Human-facing links are listed below. The equivalent checked data URL is `https://developer.apple.com/tutorials/data/` followed by the article's `design/...` or `documentation/...` path and `.json`.
- Official music-service support documents were fetched separately for workflow evidence. Their descriptions establish documented behavior, not an assessment of the present apps' visual quality or Plex API guarantees.
- Product proposals below are RevAMPed decisions or hypotheses. No interviews, competitor interaction recordings, physical-device glass tests, or user task trials have yet been performed.
- Relevant local skills read: frontend-design; liquid-glass and its SDK-27, accessibility, Mac, and testing references; apple-swiftui-custom-liquid-glass and its official article; liquid-glass-motion and Reduce Motion; apple-motion-feel; swiftui-specialist. Live documentation and installed SDK declarations remain authoritative where they disagree.
- Exact API signatures and 27.2 behavior are implementation-time checks. The observed environment has Xcode/SDK 27.0, iOS 27.0 simulators, and a macOS 27.2 host; a 27.0 simulator is useful provisional evidence, not iOS 27.2 acceptance.

## 2. Checked Apple evidence index

All entries in this table returned **HTTP 200** with article text on the research date.

| ID | Primary source | Relevant evidence read |
|---|---|---|
| A01 | [HIG: Materials](https://developer.apple.com/design/human-interface-guidelines/materials) | Functional glass versus content materials; regular/clear variants; legibility and system adaptation. |
| A02 | [Adopting Liquid Glass](https://developer.apple.com/documentation/technologyoverviews/adopting-liquid-glass) | Standard controls adopt glass; custom backgrounds can interfere; test accessibility and appearance configurations. |
| A03 | [Applying Liquid Glass to custom views](https://developer.apple.com/documentation/swiftui/applying-liquid-glass-to-custom-views) | Group effects in containers; spacing changes blending; deliberate union/morph transitions; effect ordering and rendering cost. |
| A04 | [HIG: Tab bars](https://developer.apple.com/design/human-interface-guidelines/tab-bars) | Stable labeled top-level navigation; preserved navigation state; tabs navigate rather than perform actions. |
| A05 | [HIG: Sidebars](https://developer.apple.com/design/human-interface-guidelines/sidebars) | Collections and playlists; customizable hierarchy; meaningful content extending behind glass. |
| A06 | [HIG: Search fields](https://developer.apple.com/design/human-interface-guidelines/search-fields) | Suggestions, recent searches, broad default scope, refinements and tokens. |
| A07 | [HIG: Toolbars](https://developer.apple.com/design/human-interface-guidelines/toolbars) | Logical grouping; prominent critical actions; system-managed overflow; adaptation to window width. |
| A08 | [HIG: Lists and tables](https://developer.apple.com/design/human-interface-guidelines/lists-and-tables) | Editable lists; selection feedback; meaningful column titles; Mac column sorting and resizing. |
| A09 | [HIG: Drag and drop](https://developer.apple.com/design/human-interface-guidelines/drag-and-drop) | Equivalent non-drag actions; accepted-target feedback; failure feedback; preserve selection after a drop. |
| A10 | [HIG: Context menus](https://developer.apple.com/design/human-interface-guidelines/context-menus) | Hidden by default; contextual common commands; Mac menu-bar counterparts; clearly destructive actions. |
| A11 | [HIG: Motion](https://developer.apple.com/design/human-interface-guidelines/motion) | Purposeful, brief feedback; gesture-consistent behavior; system motion adaptation versus app-authored motion. |
| A12 | [HIG: Accessibility](https://developer.apple.com/design/human-interface-guidelines/accessibility) | Contrast, VoiceOver, keyboard access, per-platform target sizes, meaningful Reduce Motion behavior. |
| A13 | [HIG: Color](https://developer.apple.com/design/human-interface-guidelines/color) | Semantic colors; custom light/dark/increased-contrast variants; test physical lighting conditions. |
| A14 | [HIG: Typography](https://developer.apple.com/design/human-interface-guidelines/typography) | Platform-specific type; Dynamic Type where available; system font weights/widths; Mac text sizing distinction. |
| A15 | [HIG: Windows](https://developer.apple.com/design/human-interface-guidelines/windows) | Fluid resizing; standard window controls; active versus inactive appearance; multiwindow context. |
| A16 | [HIG: Keyboards](https://developer.apple.com/design/human-interface-guidelines/keyboards) | Preserve standard shortcuts; frequently used app-specific commands; contextual keyboard behavior. |
| A17 | [HIG: Playing audio](https://developer.apple.com/design/human-interface-guidelines/playing-audio) | Headphone routing expectations; interruptions; playback controls outside the app. |
| A18 | [HIG: CarPlay](https://developer.apple.com/design/human-interface-guidelines/carplay) | System templates; minimal interaction; locked-phone operation; prompt playback; day/night and real-car checks. |
| A19 | [HIG: Buttons](https://developer.apple.com/design/human-interface-guidelines/buttons) | Recognizable actions, press states, limited prominent actions, explanatory labels and tooltips. |

**Retrieval limits:** guessed HIG `/liquid-glass` and developer `/carplay/audio-apps` DocC paths returned **404**. They are not evidence. A01–A03 and A18 supply the relevant verified guidance. The HIG ratings/reviews page was fetched but concerns App Store ratings, so it is deliberately excluded as evidence for music ratings.

### Official music workflow comparison

These sources returned **HTTP 200** and substantive HTML was read on the research date. They establish documented workflows, not a visual appraisal of the installed apps. Apple/Spotify commercial catalog rules do not automatically apply to a personal Plex client.

| ID / primary source | Documented finding | RevAMPed implication |
|---|---|---|
| M01 — [Apple Music: iPhone queue](https://support.apple.com/guide/iphone/queue-up-your-music-ipha4521ef7d/ios) | Next versus later insertion, reorder, remove, clear, and history are separate queue operations. | Give each action a stable meaning and visible result; queue edits must not silently change a saved playlist. |
| M02 — [Apple Music: Mac queue](https://support.apple.com/guide/music/queue-your-songs-musb1e6d1c76/mac) | Music saves the queue when quitting and supports temporary insertion into an existing listening context. | Durable queue recovery is part of expected desktop behavior, not just an optional player enhancement. |
| M03 — [Apple Music: Mac playlists](https://support.apple.com/guide/music/create-edit-and-delete-playlists-musd5d051981/mac) | Multi-song selection, sidebar drops, contextual addition, Delete-key removal, and manual reorder under Playlist Order sorting. | Support genuinely native batch work and make the distinction between displayed sort and saved order explicit. |
| M04 — [Apple Music: iPhone playlists](https://support.apple.com/guide/iphone/create-edit-and-delete-playlists-iph21addc265/ios) | Editing includes name, artwork, membership, order, and separate sorting; removal from a playlist does not remove the song from the library. | Distinct Remove from Playlist, Remove Download, and Delete Playlist actions with clear object/count context. |
| M05 — [Apple Music: favorites](https://support.apple.com/guide/iphone/mark-items-as-favorites-iphbb0f5ff34/ios) and [Spotify: Your Library](https://support.spotify.com/us/article/your-library/) | Favoriting/saving has object-specific meaning; album, artist, and song states are not automatically interchangeable. | Define rating/favorite semantics and Plex mappings rather than borrowing a heart icon with ambiguous behavior. |
| M06 — [Spotify: playlists](https://support.spotify.com/us/article/create-playlists/) | Mobile offers explicit creation; desktop additionally documents Command-N, contextual addition, and dragging. | Creation should be discoverable on phone and efficient through commands, selection, and drops on Mac. |
| M07 — [Spotify: Play Queue](https://support.spotify.com/us/article/play-queue/) | Mobile queue access is available from Now Playing and from post-add feedback; desktop queue access is beside the playback bar. | Persistent Queue access plus useful View Queue confirmation after adding; do not make the queue a hidden navigation puzzle. |
| M08 — [Spotify: offline listening](https://support.spotify.com/us/article/listen-offline/) | Download indicators, offline mode, unavailable-item states, Wi-Fi-default transfer, and use of downloads without connectivity. | Treat download readiness, constrained-network preferences, and offline content scope as core UI. Do not copy Spotify-specific device/30-day licensing limits. |
| M09 — [Plex: Downloads Overview](https://support.plex.tv/articles/downloads-overview/) | Describes personal-server downloads, supported Plex apps, Plex Pass/Plex Home conditions, and owner Allow Downloads permission; article reports modification on 9 January 2025. | Probe permissions/capabilities and explain unavailability. Documentation for Plex's own apps does not prove the same download service is available to a third-party app. |
| M10 — [Plexamp official product page](https://www.plex.tv/plexamp/) | Advertises gapless playback, leveling, precaching, smart stations/playlists, themes, visualizers, CarPlay, and paid-feature distinctions including downloads/sample-rate matching. | The competitive baseline includes continuity and offline/route behavior as well as appearance. This is **marketing evidence**, not codec architecture or endpoint-fidelity proof. |

**Workflow source limits:** Plex `/articles/plexamp-faq/`, `/articles/download-ios-android/`, `/articles/downloads-on-desktop/`, and `/articles/downloads-sync-faq/` returned **403** and were not read. A guessed Apple queue URL resolved to a general guide homepage; only the actual M01/M02 article URLs count as queue evidence. No screenshots, app interactions, or closed-source inspection were performed.

## 3. Findings that change the design

| Finding | RevAMPed decision | Proof required before acceptance |
|---|---|---|
| Glass establishes a navigation/control layer above music content; applying it throughout content weakens hierarchy. A01–A03. | Full native glass for navigation, toolbar, player controls, and appropriate transient surfaces. Album covers, photographs, and track rows remain content, not piles of translucent cards. | Annotated screen inventory identifying every glass surface and its functional purpose; on-device legibility and compositing checks. |
| Standard controls inherit platform adaptation that custom chrome must reproduce itself. A02, A07. | Start with native tabs, split navigation, toolbars, menus, sheets, and buttons. Reserve custom glass for the signature player/control grouping. | Compare native and custom prototypes with the same busy/bright/dark artwork; justify each custom surface. |
| Stable labeled navigation and preserved per-tab state reduce relearning. A04. | Keep destinations and names stable when offline, unauthenticated, or empty; explain unavailable content within the destination. | Switch tabs after deep navigation, search, playlist selection, and a failed server refresh; state must survive. |
| Offline readiness needs visible status, while music discovery needs meaningful content presentation. M08 and A08 support these mechanisms; the dedicated destination is a user-driven priority. | Give Downloads a permanent iPhone tab and top-level Mac sidebar entry. Present an artwork-rich offline library, with transfer work and storage management in separate supporting surfaces. | Find and play a downloaded album or playlist without scanning transfer jobs; distinguish partial availability and recover failures without leaving the music context. |
| Search should begin broadly and narrow visibly. A06. | One understandable music search with visible type/server/offline refinements; distinguish library-wide search from filtering this playlist. | Find an artist, album, and duplicate-titled recording; never imply server-wide completeness when only cached results are available. |
| Dense track work benefits from textual rows and native table behaviors. A08. | Album artwork grids for discovery; readable tracks and occurrence-aware lists for editing; resizable sortable columns on Mac. | Large playlists, long metadata, narrow windows, selection, keyboard navigation, and virtualization under populated fixtures. |
| Dragging is useful but cannot be the only editing path. A09, A10. | Offer drag, Move actions, keyboard commands, and accessibility actions. Keep essential edit commands visibly discoverable. | Complete the same reorder without dragging and without opening a hidden context menu first. |
| Good motion explains action and spatial relationships. A11–A12. | One coordinated album-to-player moment; responsive controls; no obligatory staggered entrance on every visit. | Interrupt, reverse, dismiss, and repeat transitions while playback updates; no input lockout or lost focus. |
| Vivid color still needs adaptive semantic foregrounds and accessible variants. A01, A12–A14. | Artwork-informed energy belongs in the content atmosphere; text, selection, error, and quality semantics remain stable. | Contrast checks across representative frames and artwork, in light/dark/increased contrast, not only at animation endpoints. |
| CarPlay is a driving interface rendered through system templates, not a second custom music canvas. A18. | Recent, playlists, downloaded music, and Now Playing use supported templates. No animated album stage or elaborate playlist editor while driving. | Locked-phone, interruption, unavailable-server, offline, daylight/night, and native-template checks on appropriate hardware. |

## 4. Two native information architectures

### iPhone

- The user-driven product decision is five stable tabs: **Listen, Library, Playlists, Downloads, Search**. Downloads is permanently first-class, not an experiment or a Library subpage. A04 supports stable labeled destinations, but neither the count nor this exact arrangement is an Apple rule.
- Listen prioritizes continuing the current queue, recently played music, and a small set of useful library-derived collections. Avoid a discovery feed whose size conceals the user's own albums.
- Library offers artists, albums, tracks, and meaningful filters. Preserve location and scroll when moving into an album and returning.
- Playlists has an unmistakable New Playlist action, pinned/recent lists, search, and visible pending-change states. Creation must not require first selecting a song.
- Downloads opens the **offline music library**: artwork-led albums, artists, playlists, and tracks; local search and useful filters; clear ready/partial states. A compact transfer summary opens a separate tray; job rows never replace the default music-browsing canvas.
- A persistent compact player exposes current track, play/pause, and entry into Now Playing without hiding the final list row or conflicting with native tab/search behavior. Verify actual SDK accessory support before committing to its implementation.
- Now Playing makes artwork the focal content; primary transport remains within comfortable reach. Queue, output route, rating, and quality are labeled or have clear accessible labels. Avoid hiding all useful actions behind one unlabeled ellipsis.
- At large accessibility sizes, reduce columns, wrap metadata, and stack controls. Sacrifice decorative space before labels, control targets, or the user's place.

### Mac

- Use a resizable native window with **sidebar → music content → optional queue/inspector**. Give **Downloads** a visible top-level sidebar entry alongside the main library destinations, with the same rich offline collection views and separate transfer tray. Grouped/pinned playlists and native hierarchy replace oversized phone tabs. A05, A08, A15.
- Primary content alternates deliberately between visual album browsing and a high-utility track table. Columns can expose title, artist, album, duration, rating, source format, and download state without forcing all columns on every person.
- Treat single selection, range selection, discontiguous selection, focus, and playback as different states. Single-clicking to inspect should not unexpectedly replace the queue; establish explicit play activation and document it.
- Provide normal menu-bar commands and contextual equivalents, descriptive tooltips, focus rings, standard search/undo/select-all shortcuts, and contextual Space behavior that does not hijack typing. A10, A16, A19.
- Native window sizing and inactive-window appearance matter. Restore sidebar widths, table configuration, and navigation context without giving every window its own player.
- A compact player window is a separate surface over the same playback authority; it must not become a second playback session. Multiwindow navigation state can differ while transport state remains shared; its delivery scope follows the design direction.
- Mac text readability must use native metrics and a deliberate app-level text-size/density strategy. A14 explicitly states that macOS does not support iOS-style Dynamic Type; do not claim parity by setting a SwiftUI environment value.

## 5. Playlist editing is the interaction design flagship

The playlist screen should make membership, occurrence order, sorting, remote state, and local availability understandable without exposing implementation terminology. A08–A10 ground the interaction mechanisms; remote guarantees come from Plex capability research, not HIG.

| Situation | Visible behavior and invariants |
|---|---|
| Create / rename | Clear commands from the playlist destination; focused title input; preserve an entered draft on transient failure. Distinguish local pending creation from confirmed server creation. |
| Add tracks | Searchable destination picker; recent/pinned targets; New Playlist in context; selected count and destination shown before applying bulk actions. |
| Duplicate recording | Do not silently deduplicate. Show an understandable choice when appropriate; each occurrence remains independently selectable, movable, and removable. |
| Reorder | Clear insertion feedback; keep selection after drop; preserve occurrence identity; offer Move Up/Down and Move to Position alternatives. |
| Sorted or filtered view | Display the active sort/filter. Never silently translate a drag in a filtered/sorted view into a surprising canonical reorder; offer Return to Playlist Order or an explicit previewed Save This Order action where supported. |
| Bulk removal | Say **Remove from Playlist**, with count and playlist context. Do not overload this with Delete from Library or Remove Download. Provide undo/recovery consistent with actual synchronization guarantees. |
| Playlist deletion | Identify the playlist by name and distinguish deletion from unpinning or removing its downloads. Preserve a recoverable local snapshot when authorized and technically valid. |
| Smart versus static | Label smart playlists as rule-driven; expose supported rule editing separately. Do not present manual reorder controls as if smart membership/order were stable. |
| Pending edit | Immediate local response plus a compact **Waiting to sync** state. Track content stays usable. A spinner is not a substitute for telling the person whether the change was saved locally. |
| Conflicting remote change | Explain the difference in music terms, preserve both candidates, and offer applicable resolution choices. Never hide a server overwrite behind a generic success toast. |
| Partial server result | Identify which operations succeeded, which remain pending, and what Retry will do. Do not retry a non-idempotent add blindly and create unwanted duplicates. |
| Multiple servers/accounts | Display ownership/context where it changes available actions. Do not combine similarly named playlists into one writable object or assume cross-server track IDs are interchangeable. |
| Download playlist | Show **downloaded snapshot** versus the current playlist and whether new additions are being acquired. Removing an occurrence must not accidentally destroy a file needed by another downloaded collection. |
| Undo after synchronization | If a remote inverse cannot be guaranteed, explain the recovery path rather than claiming ordinary undo is transactional. Restore selection and position as well as data where possible. |

**Queue is not playlist order.** Label Play Now, Play Next, and Add to Queue consistently and describe any queue-replacement action before it discards intentional queued work. Queue occurrences are independently ordered; saving a queue creates/updates a playlist only through an explicit action. A shuffle view must not secretly rewrite the saved playlist.

## 6. Visual identity and a motion score

- The design direction's **Prism Pulse** signature forms a living album stage: vivid artwork-led color and a bounded chromatic ribbon around the meaningful album, with native glass transport floating above. This is app-authored composition, not a claim that Plex supplies animated covers or measured beat synchronization.
- Keep the original cover intact and recognizable. If licensed motion art exists, treat it as an optional provider asset with a still poster; otherwise use a restrained app-authored ambient background rather than fabricating a music video or artist image.
- Use the design direction's system typography intentionally: strong, selectively rounded display headings; highly readable body/row text; aligned utility metadata and duration numerals. Personality should survive accessibility sizing without requiring a custom font download.
- Define semantic tokens for canvas, content surface, primary/secondary text, selected state, brand emphasis, warning, failure, and pending state. Custom color tokens need light, dark, and increased-contrast variants, not one palette with inverted luminance. A13.
- Album-derived color may enrich the stage, not recolor every navigation target, error, or lossless badge. Artwork changes must not make the controls appear to belong to a different app.
- Use regular glass for text-heavy/custom functional surfaces by default. Clear glass is an exceptional media-overlay choice requiring tested contrast across the actual imagery. Let standard glass respond to system transparency/contrast preferences. A01–A03.

| Interaction | Purpose and proposed behavior | Reduced-motion / constrained-energy path |
|---|---|---|
| Album → Now Playing | Preserve visual continuity between selected cover and full player; use a native supported transition where appropriate. | System-adapted navigation or a brief nonspatial content change; keep reading/focus order. |
| Compact → expanded controls | Reveal a real hierarchy change with grouped glass; stable always-present trigger. | Materialize or update without spatial travel; verify no flash or focus loss. |
| Play/pause or rating | Immediate native press feedback plus persistent changed symbol/value; no celebratory full-screen effect. | Same semantic feedback, with no decorative pulse. |
| Dragging tracks | Selection follows input; insertion target responds continuously; successful placement remains selected. | Preserve direct manipulation; avoid overshooting release. |
| Album atmosphere | Slow bounded ambient color/motion only where it supports the active experience; stop when not visible. | Still artwork and static palette; respect Reduce Motion, playback state, low-power constraints, and user preference. |
| Download and sync | Status/progress communicates actual work, not an endless ornamental shimmer. | Static labels and determinate progress when known; meaningful failure/retry state. |

Motion timing is a prototype variable, not a magic number justified by “premium.” The motion skill supplies starting points, not Apple-mandated spring constants. Use named shared motion intents, keep transitions interruptible, and capture traces before deciding that a richer treatment is performant. A03, A11–A12.

## 7. Honest content and state design

### Quality, ratings, and artwork

- A compact quality badge must specify its subject: for example **Source: FLAC**, not an unqualified Lossless claim. The inspector separates source encoding, transport/transcode, processing, and observed output facts. Unknown is a valid value; Bluetooth or resampling must not be inferred solely from a source extension. See the codec audit and architecture.
- A rating is an editable music preference with a readable value, clear/unrated action, accessible adjustment, and pending/conflict state. Do not conflate favorites, ratings, and downloads; mapping to Plex values is an explicit capability-backed contract.
- Artist artwork has provenance, a last-checked time internally, cache behavior, and a neutral fallback. Refresh opportunistically without blanking a usable image; reserve geometry so a late image does not move the next tap target.
- Distinguish incorrect/missing artwork from a temporarily unavailable provider. Artist identity matching and image licensing need evidence; no UI promise of always-current photography can overcome an absent or restricted source.
- Long titles, compilation artists, multiple versions, explicit-content flags when known, non-Latin scripts, and missing dates must fit the real layout. Do not treat a tidy three-album fixture as a typography test.

### Offline and reliability

- **Design conclusion:** A08 recommends choosing grids for visual collections and readable rows/tables for textual work; M08 establishes visible offline availability, not a reason to show a transfer queue as the main screen. Combined with the user's stated dissatisfaction, this supports an offline library designed for choosing music. It does not establish that any competitor's current screen was visually inspected or objectively inferior.
- Lead with useful offline content such as recently downloaded albums and available playlists, then provide **Albums, Artists, Playlists, Tracks** views. Maintain recognizable artwork, readable metadata, and the same energetic Prism Pulse identity as the online library; empty, partial, and missing-art states still need designed compositions.
- Search within Downloads is local by default and keeps working with no network. Offer explicit filters for ready/partially downloaded collections, locally available file quality/format, and relevant artist/album metadata. Counts and results describe the local collection; a cache-only remote item must not masquerade as a playable download.
- A local-quality filter and badge describe the verified **downloaded file**, separately from the library source and output route. If a FLAC source produced an AAC download, show that distinction. Broader codec support does not authorize an end-to-end lossless badge.
- A separate **Transfers** tray contains queued/transferring/paused/failed work, progress, and retry/cancel controls. Its compact summary may appear within Downloads, but browsing a finished album must not require scrolling past jobs or storage diagnostics.
- **Storage** is a deliberate management surface with usage, selected-item counts, and a preview of actual reclaimable space when determinable. Offer native multi-selection and bulk Remove Download actions without converting the everyday library into a maintenance dashboard.
- Bulk removal changes local download intent only, never Plex source media or playlist membership. Release a physical file only when no remaining explicit download reference or active-use lease needs it; a shared file is not reclaimable once per displayed occurrence. Explain retained local copies in music terms, such as use by another downloaded playlist, rather than exposing database reference counts.
- Downloads need explicit queued, transferring, paused, verifying, ready, failed, unavailable, and removal states. **Ready** means verified local playback eligibility, not a completed HTTP request.
- Explain partial playlist availability as a count and offer Play Downloaded Tracks without silently pretending the entire playlist is available. Keep unavailable rows recognizable and preserve order/context.
- Offer clear pause/resume/retry/cancel-transfer/remove-download operations according to their real effects. Show storage cost and insufficient-space recovery; do not erase all completed files merely because a batch failed.
- When offline, search cached metadata and ready downloads with a visible scope statement. Preserve remote-search input and retry intent without showing an unexplained empty library.
- Recoverable failures belong near the affected collection/control; global banners are for genuinely global conditions. Authentication, account switching, and unavailable-server flows must preserve safe drafts and never display another account's private cached content.
- Playback continues independently of artwork requests or window navigation. Route changes, interruption state, buffering, and retry remain distinguishable. Apply A17–A18 expectations, including pausing when appropriate after headphone disconnection.

## 8. Accessibility and platform discrepancy ledger

- **Touch targets:** adopt a conservative RevAMPed iPhone target floor of 44×44 pt for primary interactive controls. This is a product choice informed by A19, not a claim that every current HIG control uses that minimum.
- **Source discrepancy:** A19 gives a general 44×44 pt rule, while current A12 lists iOS default 44/minimum 28 and macOS default 28/minimum 20. Prefer native Mac control metrics and evaluate spacing/activation; do not inflate the Mac into a touch interface. Recheck the live guidance when implementing.
- **Contrast:** use A12's text-size/weight-sensitive contrast guidance and conservative legibility targets, with 4.5:1 as the default text design target. Measure actual composited backgrounds; a fixed foreground/background token calculation alone cannot establish animated-glass contrast.
- **Not color alone:** pending, selected, downloaded, error, explicit, and quality states need text/symbol/semantic counterparts. Artwork-derived tints are not reliable state channels.
- **VoiceOver:** name icon-only controls, expose track/artist/state succinctly, offer reorder/rating actions, and announce meaningful completed actions without announcing playback time every second. Preserve focus after sheets and list changes.
- **Keyboard:** all essential Mac workflows need keyboard paths, visible focus, standard commands, and text-field-safe shortcuts. Test Full Keyboard Access on applicable platforms; normal focus navigation and accessibility navigation are distinct behaviors.
- **Motion:** test live changes to Reduce Motion, not only cold launch. Stop ambient loops rather than merely slowing them; keep nonanimated confirmation. Native material adaptation does not automatically excuse app-authored animations.
- **Appearance:** exercise light, dark, contrast, transparency, and supported user glass preferences across bright, dark, and saturated artwork. Physical display conditions matter; a simulator screenshot is layout evidence, not final material approval.

## 9. Required experiments and evidence

These are **NOT RUN** acceptance experiments. They operationalize “more intuitive and more beautiful” without pretending research documents prove either.

| Experiment | Procedure | Evidence / pass direction |
|---|---|---|
| E01 — First useful playback | From a clean authorized account state, locate a known album and play it; repeat from an offline-ready state. | Screen recording, actions/time to first audio, misunderstandings, wrong destinations; no coach needed after onboarding. |
| E02 — Playlist creation | Create a named playlist, add three tracks including a deliberate duplicate, rename it, and undo one removal. | Occurrence-level before/after snapshots plus UI recording; exact intended membership/order survives relaunch. |
| E03 — Precise reorder | Move a selected range in a long playlist using drag, keyboard/Move actions, and VoiceOver equivalents; repeat while filtered. | No unexpected canonical reorder, lost selection, duplicate loss, or mismatched insertion preview. |
| E04 — Queue literacy | Ask the user to Play Next, append to queue, play an album now, and save a queue without editing the original playlist. | User can predict each consequence; captured queue/playlist snapshots match the prediction. |
| E05 — Failure recovery | Inject server failure and a remote playlist change after a local edit; reopen the app. | Drafts and pending edits remain; UI explains choices; no silent overwrite or blind duplicate replay. |
| E06 — Offline journey | Download a partial playlist, interrupt transfer, relaunch, retry, disconnect network, play, and free storage. | Accurate ready counts, durable files, honest partial state, no accidental deletion of shared downloaded media. |
| E06a — Offline library discoverability | With the network disabled and some transfers failed, enter the iPhone Downloads tab or Mac Downloads sidebar item, find an album by artwork, switch to artists/playlists/tracks, search locally, filter by ready/partial state and downloaded-file quality, then play. | Music is the default canvas; no transfer-job scanning or network-dependent search; artwork, metadata, local counts, quality distinctions, and available actions remain useful in light/dark and accessibility variants. |
| E06b — Transfers and safe bulk removal | Open the transfer tray from the offline library, retry a failed item, return to the same browsing position, and bulk-remove selections that share tracks with another downloaded playlist. | Transfer controls do not disrupt browsing; selection and scroll survive; reclaimable-byte estimates do not double-count shared files; remaining downloads still play; Plex source files and remote playlist membership are unchanged. |
| E07 — Appearance matrix | Review core screens with bright/monochrome/saturated/missing art in light/dark and accessibility appearances. | Annotated images plus physical-device observations; text/controls remain legible throughout transitions. |
| E08 — Accessible tasks | Complete search, play, rating, download, playlist add/remove/reorder with large text, VoiceOver, and keyboard as appropriate. | Task completion/focus notes; no cropped essential action, hidden-only workflow, or drag-only operation. |
| E09 — Mac resize and windows | Narrow/widen windows, change focus, customize table/sidebars, create another window, then restart. | Stable selection/layout restoration and one shared playback authority; no phone-like empty oversized controls. |
| E10 — Motion and load | Rapidly interrupt player transitions while scrolling large data, loading images, and updating playback/download state. | Physical-hardware Instruments trace, recording, device/OS/build, hitch/CPU/memory observations; no unsupported smoothness claim. |
| E11 — CarPlay | Exercise supported templates with locked phone, downloaded music, no server, resumable/nonresumable interruption, day/night. | Simulator logic evidence separately labeled; entitlement, physical phone/vehicle evidence, and actual runtime recorded. |
| E12 — Personal comparison | On the user's available apps, perform the same playlist and playback tasks in Plexamp, Apple Music/Spotify where applicable, and RevAMPed. | User preference, task errors, discovery, recovery, and perceived delight recorded separately; no blanket superiority claim from aesthetics alone. |

Start visual exploration with three **complete interaction compositions**, not three recolored screenshots: artwork-led listening, playlist editing with pending work, and a dense Mac library with queue. Each must include light/dark and one accessibility variant before choosing the final composition.

The evidence bundle should identify app commit, dataset/fixture size, platform, OS/runtime build, device, appearance/accessibility settings, network mode, and whether Plex mutations used a disposable scope. Attach captures and trace filenames; never include access tokens or authenticated artwork URLs.

**Current outcome:** research and proposed decisions are documented; app usability, physical Liquid Glass appearance, performance, iOS 27.2 behavior, live Plex synchronization, offline playback, and CarPlay remain **NOT RUN** unless separate evidence explicitly says otherwise.
