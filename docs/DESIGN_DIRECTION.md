# RevAMPed — Design direction

**Artifact:** implementation brief for the two orchestrator prompts, not a claim that an app exists.  
**Audience:** one music-obsessed Plex owner who wants a dramatically more beautiful, intuitive everyday player.  
**Targets:** native iOS 27.2 and macOS 27.2 applications, primarily SwiftUI with appropriate Apple-framework bridges.  
**User-confirmed direction:** expressive, energetic, vivid colour, dynamic backgrounds and playful motion **with full Liquid Glass support**. Stream music directly from the user's Plex server and download it into a beautiful, dedicated **Offline Library**. Broad mainstream and long-tail non-DRM music-format coverage, **true gapless playback, smart fades/crossfades, full 10-band EQ, automatic Wi-Fi caching, Original/MAX plus selectable lower download quality, offline downloads and CarPlay** belong in the **first release**; measured capability, not an untested “plays everything” claim, defines actual support. The detailed settings, EQ and transition contract is [SETTINGS_AND_PLAYBACK_SPEC.md](SETTINGS_AND_PLAYBACK_SPEC.md); its `S01+` acceptance gates are mandatory alongside this brief.

**Also confirmed as first-release essentials:** smart playlists; sleep timer; queue undo/history/save; lyrics and credits where available and permitted; private listening statistics and bookmarks; playlist import/export; nondestructive library-cleanup suggestions; native Mac commands/search; Siri/App Intents and widgets; and beautiful native **iOS Lock Screen playback**. These are integrated parts of the product, not a separate optional backlog. [FEATURES_AND_OPTIONS.md](FEATURES_AND_OPTIONS.md) is the detailed essentials contract despite its filename; its FE-series gates are required.

The requested 27.2 releases are the product targets. At preparation, the inspected toolchain is Xcode 27.0 beta, build `27A5252f`, with Swift 6.4 and 27.0 SDKs. The arm64 host already runs macOS 27.2, build `26B5091g`, so physical Mac runtime testing is possible; installed iOS simulators are 26.5/27.0, not 27.2. A 27.2 SDK/API surface has not been verified as installed. Check [TOOLCHAIN_BASELINE.md](TOOLCHAIN_BASELINE.md) and the actual selected SDK before implementation. Distinguish runtime support from SDK/API availability; neither this document nor a build alone proves qualification.

## 1. Product thesis

**Your music, brought vividly into the present.** RevAMPed should feel like opening the sleeve of a treasured record inside a responsive, modern listening instrument. The collection is the star; the app supplies colour, depth, effortless control and unusually trustworthy library management.

The aspiration to surpass Plexamp, Spotify and Apple Music means improving the user's actual daily work, not copying their screens or promising a subjective victory. The differentiators are:

1. **Prism Pulse:** a recognisable chromatic ribbon motif that draws from the current artwork and lives behind crisp, genuinely native glass controls.
2. **Playlists you can trust:** precise ordering, intentional duplicates, reversible edits, visible sync status, and no disappearing work.
3. **Audio truth:** beautiful quality badges backed by real source, delivery and route evidence, never a decorative “Hi-Res” claim.
4. **Your collection everywhere:** direct Plex server streaming and a first-class, artwork-rich Offline Library, plus a useful, safe CarPlay experience from release one. Downloads is a listening destination, not a transfer log hidden in Settings.
5. **Two native instruments:** a one-handed iPhone player and a keyboard-efficient Mac library workspace, sharing identity and data semantics rather than a stretched layout.

Priority when goals conflict: listening continuity and data integrity → accessibility and comprehension → task speed → expressive finish. This is a quality hierarchy, not permission to defer visual design until the end.

## 2. Signature: Prism Pulse

### The deliberate visual risk

A broad, folded **chromatic ribbon** arcs behind the selected album and refracts through the player controls. It evokes a sound wave, record groove and stage light without becoming a literal equaliser wallpaper. Its silhouette is distinctive enough to recognise with the logo hidden.

- The ribbon is content, not another glass surface. Use native gradients, paths or a bounded rendering technique; choose implementation after profiling.
- Derive a constrained palette from artwork when available; preserve semantic text colours and contrast. A monochrome cover still produces an intentional composition using the brand palette.
- Express energy through composition, saturated edges and a few choreographed moments. Do not animate every card.
- “Pulse” is the visual identity. Do not imply beat synchronisation unless real analysis exists, is correctly timed and is independently tested.
- Keep album art recognisable. Do not distort faces, recolour the actual cover or generate a fictitious animated official cover.
- The motif is strongest in Now Playing, a restrained accent in Listen, and nearly still in editing/search screens. The playlist workspace remains vividly branded without fighting the task.

### Palette: seeds, not untested accessibility promises

| Token | Seed | Role |
|---|---|---|
| Deep ink | `#101426` | Dark-mode content field; dark text in light-mode artwork compositions |
| Porcelain blue | `#F4F7FF` | Light-mode content field with a cool, luminous cast |
| Electric azure | `#246BFD` | Brand focus and one part of the ribbon |
| Hot orchid | `#D936AA` | Expressive second ribbon hue; never error semantics |
| Solar amber | `#FFB52E` | Warm musical accent; never the only warning indicator |
| Glacier | `#7FE5E0` | Highlight in dark content compositions; not small text on white |

These six values define art direction, not a complete token system. Create separate, tested semantic colour assets for primary/secondary text, selected content, focus, warning, success, destructive actions and separators. Brand colours must not replace system-adaptive foregrounds on glass indiscriminately. Tune light and dark artwork-derived palettes separately; a bright backdrop under dark glass can produce muddy material even when every API call is correct.

### Type and rhythm

- **Display:** SF Pro with a deliberate rounded design for the RevAMPed wordmark treatment and a small number of hero headings. Use confident weight and generous scale, not ultra-thin lettering on glass.
- **Body/navigation:** standard SF Pro/system text styles. The family stays native and familiar; information hierarchy comes from size, weight, spacing and layout, not a collection of decorative fonts.
- **Utility:** monospaced digits for elapsed time, download bytes and measured rates; a restrained system monospace treatment only in Audio Details.
- Use semantic text styles, real iOS Dynamic Type support and localisable labels. macOS does not inherit iOS Dynamic Type; provide appropriate native text sizing and, where useful, app text-scale/density choices. Long album names are content to accommodate, not a reason to shrink all text.
- A candidate spacing scale is 4/8/12/16/24/32 points for content composition; use native control metrics and safe areas rather than forcing this scale onto system chrome.
- Album covers stay square and preserve their original artwork. A subtle corner treatment may unify presentation, but not every visual object gets the same capsule radius.

### What the design must not become

No beige editorial retreat, generic black-and-neon dashboard, wall of frosted cards, heavy skeuomorphic hi-fi rack, dense badges on every row, endless onboarding, or decorative “AI-powered” recommendations. Do not neutralise the user's expressive choice into quiet minimalism. Equally, do not trade legibility for colour: the ribbon carries the flourish while the control hierarchy remains obvious.

## 3. Full Liquid Glass means correct material, throughout

Use the platform's native glass language wherever functional chrome belongs: navigation, toolbars, search, tabs, appropriate sheets, menus and player controls. Native components come first. Custom glass is reserved for RevAMPed's distinctive player dock and tightly related functional controls.

| Layer | Material/behaviour | Examples |
|---|---|---|
| Content | Artwork, adaptive colour fields, ordinary readable content surfaces | Album grid, song rows, playlist editor, biographies |
| Functional chrome | Native glass; custom regular glass only when needed | Player dock, route control, navigation, tool clusters |
| Transient interaction | Platform sheets, menus, popovers and inspectors | Add to playlist, quality explanation, download options |
| Critical state | Stable readable message with actionable text | Authentication expired, playlist conflict, insufficient space |

Rules for both apps:

- Do not make every row, cover, panel or rating a glass card. “Full support” is native material adoption, not material saturation.
- Default custom functional surfaces to regular glass. Clear glass needs a deliberately controlled backdrop and separately verified legibility.
- Give neighbouring custom glass effects an intentional shared container; do not stack independent glass on glass or nest containers casually.
- System interactive feedback belongs only to actual controls. Disabled controls must truthfully communicate unavailability and must not appear to perform an action.
- Apply custom effects after layout/appearance configuration. Make the hit shape match the intended control, not just its icon.
- No opacity fading on a glass surface or its ancestors to fake material transitions. Use verified system glass transitions where supported; a static/materialised alternative is preferable to a false morph.
- Stable transition identities correspond to real controls. Do not invent APIs or assume a transition works because a tutorial depicts it. Verify against active SDK interfaces and live Apple documentation.
- Let native material respond to Reduce Transparency, Increase Contrast and the system glass appearance setting. Adapt the app's artwork/backgrounds as needed without overriding the material's accessibility behaviour.
- Judge actual glass appearance and motion on a physical iPhone and the host Mac. Simulator images are useful layout evidence, not visual acceptance.

## 4. Two native navigation systems

### iOS: five clear destinations, one persistent player

Primary tabs: **Listen · Library · Playlists · Downloads · Search**. Keep Playlists first-class because they are central to the user's dissatisfaction; give Downloads an equally direct route to its dedicated Offline Library. Both also remain accessible through relevant content actions/filters. Use five native destinations and the current SDK's native tab/search presentation, not a hand-drawn squeezed navigation strip. Test real compact-width and accessibility layouts.

```text
┌───────────────────────────────────────────────┐
│ Listen                              account   │
│                                               │
│          artwork + Prism ribbon               │
│          Continue listening                   │
│                                               │
│ Recently added                      See all   │
│ [cover]      [cover]      [cover]              │
│ Your favourites                               │
│ [cover]      [cover]      [cover]              │
│                                               │
│ [art] Track · Artist                     ▶     │ ← glass player dock
│ Listen  Library  Playlists  Downloads  Search  │ ← five native destinations
└───────────────────────────────────────────────┘
```

- Listen uses real collection/history facts: continue listening, recently added, favourites and recent playlists. No fictional editorial stories, fabricated popularity, or “because you listened” without an implemented recommender.
- Keep the player dock reachable and above content with safe-area accommodation. It must not hide a final row or an accessibility control.
- Tapping the dock opens Now Playing. The main play/pause affordance remains directly usable without opening it. Gestures are accelerators, never the sole access path.
- Preserve scroll position and selection per destination. Search does not destroy the queue or playlist editing state.
- Album and artist screens use standard hierarchical navigation. Long-press menus supplement visible primary actions.

### macOS: a real library workspace

Use native window chrome, a resizable sidebar, a central library/content region and an optional queue or details inspector. **Downloads is a top-level sidebar destination**, opening the same premium Offline Library concept in a native Mac workspace. The app is not an iPhone frame enlarged onto a desktop.

```text
┌───────────────────────────────────────────────────────────────────┐
│ ◉ ◉ ◉      back/forward     search                    view tools  │
├──────────────┬───────────────────────────────────┬────────────────┤
│ Listen       │ Playlist title          Play      │ Up Next        │
│ Library      │ artwork + ribbon accent           │ current track  │
│  Artists     │ editable title / description      │ ordered queue  │
│  Albums      │───────────────────────────────────│                │
│  Songs       │ #  Track       Artist    ★  Time   │                │
│ Downloads    │ 1  …                              │                │
│ Playlists    │ 2  …                              │                │
│  …           │ 3  …                              │                │
├──────────────┴───────────────────────────────────┴────────────────┤
│ [art] Track · Artist      ◀  ▮▮  ▶     progress      route  volume │
└───────────────────────────────────────────────────────────────────┘
```

- Support sensible small-window collapse, wide-window density and full screen. Choose a measured minimum window size during the vertical slice; do not hardcode a large minimum merely to protect a mockup.
- Offer collection grid and table/list views where each helps. Songs and playlist editing deserve sortable columns, multi-selection, context menus and standard selection behaviour.
- Provide native menu commands, search focus, transport, queue visibility and playlist editing shortcuts; list real bindings in menus. Space toggles playback only when an editing control does not own the key.
- Back/forward, keyboard focus and selection are window-local. Playback and the listening queue have one app-wide authority: opening a second window must not start a second audio engine.
- Provide a compact player window in the first release sharing that single authority. It must not steal keyboard focus unexpectedly or create a separate queue.
- Inspector visibility and view preferences persist. Closing a browser window must have explicitly defined playback behaviour; quitting always ends the process normally.
- Drag tracks from search/library to a playlist or queue. Provide keyboard/menu alternatives and clear insertion feedback. Do not use hover as the only way to discover an essential action.

## 5. Core screen and journey contracts

### A. Connect and recover

1. Explain “Connect your Plex music library” in one concise screen, then use the supported authentication flow verified during protocol discovery.
2. Show actual available servers and music libraries with reachability state. An unreachable server is not an empty collection.
3. Start a useful library view as soon as enough data exists; do not block listening behind a full artwork refresh.
4. Keep cached collection data readable when authentication or networking fails. Protect account boundaries and explain which operations need reconnection.
5. Distinguish expired sign-in, server offline, permission denied, no music library, unsupported content and a genuinely empty library. Each state supplies its next useful action.
6. Account/server changes must not mix ratings, downloads, playlist edits or private cached art across identities.

### B. Find music and understand the collection

- Search albums, artists, tracks and playlists with obvious result types; show local cached results quickly and indicate incomplete/offline coverage.
- Preserve query text across navigation. Cancel obsolete requests so results from an older query never overwrite the current query.
- Provide album/artist/year/genre/quality/downloaded filters only when backed by real metadata. “Unknown” is a valid value.
- Albums show artwork, artist, year when available, track/disc organisation, duration, rating and a concise source-quality summary. Mixed-quality albums are labelled honestly.
- Artist pages lead with a verified portrait or graceful placeholder, library albums, appearances/compilations and available metadata. Distinguish “in your library” from external discography.
- Do not falsely label an artist's library-most-played tracks as global “Popular”.

### C. Play and manage the queue

- Direct streaming from the selected Plex server is a primary listening mode, not an import step. Pressing Play on an undownloaded track starts the verified authenticated stream as soon as its supported buffering policy permits; do not require a full-file download first or claim a fully cached file is a streaming proof. Distinguish LAN, remote-direct and relay connectivity from the separate original/remux/transcode media decision.
- A track's identity remains the same across streaming and local availability. Choose a valid downloaded asset when policy permits; otherwise use its supported Plex delivery path. State whether playback is from this device or the server without duplicating the track in the user's library or queue.
- True gapless and smart fades/crossfades are release-one playback modes, not optional future polish. Automatic transitions preserve contiguous album playback gaplessly and use suitable smart track overlap elsewhere, with understandable user overrides. A true gapless boundary contains no artificial overlap/fade; smart overlap is deliberate processing, not “bit-perfect” output. Settings expose the actual policy, duration/behaviour where supported and a coherent fallback when analysis is unavailable, following [SETTINGS_AND_PLAYBACK_SPEC.md](SETTINGS_AND_PLAYBACK_SPEC.md).
- Give the required full **10-band EQ** a beautifully legible response-curve editor, preamp, factory/custom presets, per-output preferences and immediate bypass, with accessible precise controls and safe live smoothing/headroom feedback. It applies coherently to streaming and downloaded playback, is reachable from Now Playing, and is honestly reported as DSP. Its complete design/processing contract and verification gates live in [SETTINGS_AND_PLAYBACK_SPEC.md](SETTINGS_AND_PLAYBACK_SPEC.md), not a decorative nonfunctional slider mockup.
- Define **Play now**, **Play next**, and **Add to queue** once and use the same semantics everywhere. A primary album Play action starts the album in its authored disc/track order unless shuffle is explicitly chosen.
- Queue rows represent occurrences, not merely track IDs; playing the same track twice is valid. Show the current item separately from upcoming items. Required queue history, undo and **Save as playlist** make a listening session recoverable and reusable; their scopes and occurrence identities are explicit.
- Reorder/remove upcoming entries without losing the current item or restarting audio. Clear Queue makes its scope explicit and is undoable where technically safe.
- Shuffle changes playback traversal, not the saved playlist's order. Leaving shuffle must have deterministic, documented behaviour.
- Tapping a new item must not silently discard a carefully built queue. Choose a consistent documented replacement rule with an undo/recovery affordance, rather than a confirmation for every tap.
- Now Playing exposes play/pause, skip, seek, route, queue, rating/favourite, download availability and concise quality. Secondary options belong in a clearly labelled action menu.
- Duration is unknown for a legitimate reason when absent; do not show invented progress. Buffering and seeking state are truthful without needlessly hiding the artwork.
- Route changes, calls, Siri, headphones disconnecting, sleep/wake and network changes are part of the journey, not technical afterthoughts.

### D. Make playlists the best part of the app

**Create:** Create from the playlist destination or “Add to playlist”; name the list; optionally add a description and chosen permitted artwork; add tracks immediately. An empty list offers “Add music”, not a dead screen.

**Add:** Search existing lists; put recently used lists first without changing the full list's alphabetic browsing option. Show whether the selected track is already present. Offer **Add again** or **Skip existing**, with clear batch counts; never silently deduplicate intentional repeated tracks.

**Edit:** Multi-select, move, remove, drag reorder, search within a list, and inspect unavailable entries. iOS provides an explicit accessible move/reorder path; macOS supports native multi-selection and keyboard actions. Temporary search/sort is a view state. Reordering in a filtered or sorted view is disabled with explanation or deliberately mapped to canonical order—never guessed.

**Trust:** Immediately show the local edit, then a subtle “Saving”, “Saved”, “Waiting for connection” or “Needs attention” state. “Saved” means the relevant persistence/sync contract actually succeeded. A local pending state is not server acknowledgement. Preserve work across app termination and reconnect.

**Recover:** Undo recent edits, including batch changes where supported. If another client changed the same playlist, show what is in conflict and retain the local intention. Do not overwrite the remote collection wholesale or guess duplicate occurrences from title equality.

**Import/export:** Required portable playlist import/export belongs in the playlist destination's actions on both platforms. Preview matching, preserve intended order and duplicates, and explain unresolved/ambiguous tracks before committing an import. Exported references must be useful and free of credentials/private signed URLs. A portable playlist is not a backup of audio files; document the supported formats and cross-server matching limits in the essentials contract.

**Scope:** Rename or remove a playlist changes that playlist. Removing a row from a playlist must never delete its library track. Deleting a download removes a local copy, not the Plex file. State these scopes precisely at destructive actions.

### E. Ratings without ambiguity

- Use a five-star presentation with an explicit **Unrated/Clear rating** state. Half-star steps are preferred if the verified Plex contract round-trips them without loss; otherwise document the supported mapping instead of rounding silently.
- Ratings are personal, never community scores. Show pending sync and preserve offline changes.
- If Favourite is separate, it must have a documented, stable storage model and interaction with ratings. Do not make heart and stars two contradictory controls for the same underlying value.
- Rating is available in Now Playing, track actions and detail screens; provide an accessible adjustable control or explicit value choices, not five tiny targets.
- “Unrated” and a server representation of zero must be normalised deliberately and tested; do not infer the mapping from the visual stars alone.

### F. Downloads: a first-class Offline Library from release one

**The job:** open Downloads and immediately find beautiful music that will actually play here, even after a disconnected cold launch. It must feel as complete and carefully composed as the streaming library—not like a settings page, filesystem browser, storage dashboard or queue of jobs.

```text
┌───────────────────────────────────────────────┐
│ Downloads                 Search   View   ⋯   │
│ Your music, ready here                        │
│ [pinned album artwork + restrained ribbon]    │
│                                               │
│ Albums  Artists  Playlists  Tracks             │
│ Ready to play · All qualities · Recently added │
│                                               │
│ [cover]             [cover]                    │
│ Album · Artist      Album · Artist             │
│ Original · FLAC     Downloaded · AAC           │
│                                               │
│ [playlist cover]    [cover]                    │
│ Road trip           Album · Artist             │
│ 18 of 20 ready      Complete                   │
│                                               │
│ 2 transfers · 1 waiting              Details  │ ← separate compact transfer tray
│ [art] Track · Artist                     ▶     │
│ Listen  Library  Playlists  Downloads  Search  │
└───────────────────────────────────────────────┘
```

The wireframe labels are illustrative, not actual detected assets. On Mac, the same destination expands into a richly browsable album grid or track table, with a local search field, accessible view/filter controls and an optional storage inspector. Functional controls use native Liquid Glass; album artwork remains content. The dark and light Offline Library receives the same Prism palette, typography, motion care and quality polish as online listening.

**Browse and rediscover**

- Offer Albums, Artists, Playlists and Tracks, with useful grid/list modes appropriate to the collection and platform. Group compilations, album artists, multi-disc albums and duplicates correctly from cached metadata.
- Put pinned albums/playlists and downloaded favourites within easy reach. A local pin is a browsing preference, not an implicit new server playlist, rating change or additional copy of the audio.
- Search and sort locally without contacting Plex. Include title, artist, album, recently downloaded, recently played and size where meaningful; retain the selected view and sorting independently from the online Library.
- Filter by **Ready to play**, partial items, original/download quality, actual local format and storage size/range where useful. Source quality and downloaded-file quality are distinct fields; an AAC download from a FLAC source must not appear as a lossless local file.
- Persist the metadata and appropriate artwork thumbnails needed to browse after process termination, device restart and loss of server access. Refresh is background work; a failed refresh must not erase a ready offline collection.
- Show fully ready collection counts separately from partial counts. Album/playlist cards explain partial readiness such as “18 of 20 ready”; avoid turning one ready track into a false “Downloaded” album.
- In airplane mode, the Ready to play filter excludes non-playable assets. A deliberate partial-items view may show unavailable members with clear status and an action that remains useful offline.

**Downloads and transfers are different surfaces**

- Download a track, album or playlist from its normal detail/actions; the quality picker offers **Original/MAX** for verified original delivery and selectable lower codec/bitrate profiles negotiated from actual server capabilities, with estimated size when available and expected quality. “MAX” is not a promise of higher fidelity than the source. Unavailable profiles explain why; changing the default does not silently re-encode or replace existing downloads. Per-download choices and explicit replacement follow [SETTINGS_AND_PLAYBACK_SPEC.md](SETTINGS_AND_PLAYBACK_SPEC.md).
- A compact transfer tray reports current work without replacing the Offline Library. Expand it to inspect item progress, waiting/failed reasons, pause/cancel/retry, Wi-Fi-only policy and pending membership updates. Finished jobs leave useful music in the library, not an ever-growing history of completed transfers.
- Distinguish **Queued → Downloading → Verifying → Downloaded**, plus paused, waiting-for-network, insufficient-space and failed states. Completed network bytes are not enough to mark a playable asset ready.
- Do not promise indefinite iOS background execution. A paused transfer must never prevent already downloaded music from browsing or playing.

**Playlist snapshots, storage and removal**

- A downloaded playlist identifies its local snapshot, readiness and relationship to the live Plex playlist. Make **Snapshot** versus an explicitly enabled **Keep updated** policy understandable; show when the live playlist changed and what an update would add/remove/download. Define behaviour if the remote playlist is renamed or deleted without destroying the still-retained local snapshot by accident.
- Server edits and membership updates have an explicit reconciliation policy. Do not fetch a huge changed list on cellular, mutate the server from a local-only removal or delete the last playable local copy during a failed update.
- Storage view gives meaningful totals, storage by download quality, and album/playlist/item sorting by size and recency. Separate unique physical bytes from overlapping collection membership and from evictable streaming cache; show estimated **space actually reclaimed** when shared assets remain pinned elsewhere.
- Support multi-select removal and a clear **Remove downloads** action. It removes the selected local retention reasons only; it never deletes source files, library metadata, Plex playlist membership or another downloaded collection's retained asset. Scope and reclaimable size are explicit before a large batch operation.
- Preserve explicit downloads separately from opportunistic streaming cache. The cache may be evicted; downloaded music cannot silently disappear through an unrelated cache cleanup.
- Automatic Wi-Fi caching is a bounded, evictable convenience for supported upcoming/recent content, with useful settings for policy, size and clear-cache behaviour. It is not a protected offline download or a reason to show an album “Downloaded”; disabling/clearing cache must leave user-retained assets intact. Honor network, power and storage constraints from the shared settings specification.

### G. Audio quality that earns trust

The quality surface has two levels:

1. **Concise badge:** describes a fact the user can trust, such as “Lossless source”, “AAC stream”, “Downloaded · Original” or “Quality unknown”.
2. **Audio Details:** explains **Source → Delivery → Decode/processing → Output route**. Include known codec/container, source bit depth/sample rate, server transcoding, local processing, negotiated output facts and why a field is unknown.

Examples are illustrative, not detected media:

| Known state | Honest presentation |
|---|---|
| FLAC source; server delivers AAC | “Lossless source · AAC stream”; no end-to-end Lossless badge |
| Original FLAC downloaded; Bluetooth route | “Lossless file”; explain that route quality is separate and not proven lossless |
| Verified lossless delivery and PCM decode; route details unavailable | Show verified stages, then “Output details unavailable” |
| Mixed-codec album | “Mixed formats”; show per-track facts |
| DAC reports a sample rate | Show the reported rate, not “Bit-perfect” without independent path validation |

**Coverage ambition: the widest practical non-DRM music repertoire across streaming and downloads, not just the files currently in one library.** Qualify mainstream MP3, AAC/HE-AAC, ALAC, FLAC, PCM WAV/AIFF, Opus and Vorbis; actively evaluate long-tail WavPack, APE, Musepack, WMA/ASF, DSD containers and other music-relevant variants identified in the codec audit. Container, sample format, gapless metadata and transport variants count as separate coverage, not filename synonyms. The owner's library determines early priorities, not the ceiling of the product.

Use working native paths where they satisfy the same measured requirements, then integrate selected open-source decoder/demux backends to extend actual coverage. Do not install two libraries for the same already-qualified native path without a concrete benefit. A local-file-only engine is not direct Plex streaming support; an appropriate bounded transport/demux adapter must be implemented and tested before making that claim. Where an original cannot be played directly, offer a verified allowed remux/transcode or a precise unsupported state; offline conversion/download requirements remain visible.

Do not claim Plexamp's exact decoder stack, universal codec support, high-resolution output or bit-perfect playback without research and evidence. The broad coverage objective requires active investigation and implementation, not simply a long list of “unknown” formats, but unmeasured paths must still remain labelled unknown. Record format gaps, selected fallback, remaining work and any impossible/unsupported cases explicitly.

### H. Current, trustworthy artwork

Priority: user-selected/pinned artwork → Plex-provided artwork and metadata → permitted optional provider with strong identity matching → intentional placeholder. Preserve user choices across refreshes.

- Store source, stable artist/album identity, fetched/checked time and validators when available. Background refresh respects provider rate limits and does not block playback.
- “Up to date” means the latest successfully checked permitted source, not a promise that every portrait is today's photograph. Do not show “Updated just now” on a failed refresh.
- Verify identity using supplied stable identifiers where possible; names alone are inadequate for ambiguous artists. Leave an uncertain image unset rather than presenting the wrong person confidently.
- Crop portraits responsibly at all sizes; allow a deliberate focal point for a user override.
- Offer refresh and choose/reset artwork affordances where feasible. Retain a working cached image on transient failure and show a fallback if the image is corrupt.
- Never fabricate artist photos. External provider terms, attribution and credentials belong in the integration contract; do not scrape restricted sites or assume another service's music-video canvases are available.

### I. Every confirmed essential has a natural home

Keep five understandable iPhone destinations and the native Mac sidebar. Do not add a tab for every capability or crowd the player with permanent secondary controls. Progressive disclosure is information architecture, not feature deferral: every required capability is discoverable and functional in release one.

| Required capability | Primary place and user journey |
|---|---|
| Smart playlists | **Playlists → Create → Smart playlist**; understandable rules and a preview before saving. Distinguish a local rule-driven list from a supported server-backed smart playlist; document available/offline evaluation rather than pretending every Plex capability exists. |
| Sleep timer | **Now Playing → Timer**, with remaining-time indication and easy cancel; duration/end-of-track/end-of-album choices where defined in the settings contract. Timer state stays legible without a continuously animated decoration. |
| Queue undo, history and save | **Queue** provides current/upcoming/history sections, undo for supported edits and **Save as playlist**. Undo does not rewind physical listening or fabricate remote play history; preserve queue occurrence semantics. |
| Lyrics and credits | **Now Playing → Lyrics** and **Album/Track → Credits**; readable typography, plain/synchronised lyrics only when supplied, provenance and a useful unavailable state. No invented lyrics, fabricated credits or scraping of restricted providers. |
| Private statistics and bookmarks | **Listen → Your listening** and a reusable **Bookmarks** collection, with bookmark actions in Now Playing. Local-first statistics use actual recorded listening, distinguish incomplete history, and offer clear/reset controls without telemetry by default. |
| Playlist import/export | **Playlists** menu and per-playlist actions, with a readable match/duplicates preview and a portable export. Keep the same stable playlist model rather than creating a separate import-only player. |
| Nondestructive cleanup suggestions | **Library → Review library** shows explainable suspected duplicates, missing art or metadata issues with supporting evidence. Suggestions never delete media, rewrite tags, remove playlists or “fix” ambiguous matches automatically. |
| Mac commands and search | Native menus, keyboard shortcuts and action/search affordances operate the active window/context; retain focus and do not hijack typing. Core tasks work without discovering a hidden gesture. |
| Siri/App Intents and widgets | Real tested system entrypoints for supported playback/library actions and useful current/recent music widgets. They share the playback authority, respect account/lock state and availability, and deep-link into the correct scene. Missing capability is an explicit gap, not a decorative mock widget. |

The definitive behaviours, permission/provider limits and mandatory FE-series evidence live in [FEATURES_AND_OPTIONS.md](FEATURES_AND_OPTIONS.md). Absence of lyrics/credits for a particular recording is a truthful content state; it does not justify leaving the integration absent or populating fictional content.

### J. Beautiful iOS Lock Screen listening

The native Lock Screen player is a required release-one surface. Provide current, appropriately high-resolution artwork with excellent aspect/crop fidelity, correct title/artist/album, actual elapsed time/duration/rate and truthful enabled transport/seek commands. The system's expanded-artwork experience is available when the OS and the user choose it; RevAMPed must supply excellent inputs and remain coherent with Control Center, headset commands, CarPlay and the in-app player.

- The OS owns Lock Screen composition, tint/material, supported appearance variations and expanded-cover presentation. Design for that native surface; do not promise an arbitrary custom glass screen, force the expanded cover or claim unsupported animated Lock Screen art.
- Rapid skips, a late artwork fetch and interrupted playback must never show the previous track's artwork or overwrite newer metadata. Tie publication to the active queue occurrence/playback generation.
- Store suitable cover artwork with downloads so a disconnected cold launch can populate the native player without contacting Plex. Missing artwork has a deliberate fallback, not an unrelated last-played cover.
- Verify physical lock/unlock, background playback, long names, VoiceOver, route changes and interruptions. A screenshot of the in-app player or simulator does not qualify Lock Screen playback.
- Use native Now Playing and system transport controls as the authority. Do not create a competing Live Activity that duplicates or disagrees with those controls.

## 6. Album motion and interaction choreography

| Moment | Full-motion behaviour | Reduced-motion/energy-aware behaviour |
|---|---|---|
| Open album or player | Native platform transition; restrained artwork continuity if supported | Native accessible transition or non-travelling replacement |
| Now Playing ribbon | Slow, bounded ambient movement only while visible and enabled | Static composed ribbon; no slower infinite loop |
| Available licensed animated artwork | Play only when visible, opted in and supported; retain poster frame | Static poster frame |
| Play/pause | Immediate native control response and icon/state update | Same clear state feedback; no added bounce |
| Queue/playlist edit | Short positional feedback tied to the actual edit; stable selection | Immediate order change or non-spatial feedback |
| Related glass controls appear | Verified system materialisation/morph in an intentional group | Materialise in place or update without spatial motion |
| Drag release | Tracks the gesture directly, then a momentum-appropriate settling motion | Keep tracking; remove overshoot and long travel |
| Download completes | Static complete icon/text plus optional brief native feedback | The same textual and semantic completion state |

Define shared named motion tokens and select native presets first. Tap-driven state changes should settle decisively; momentum can justify modest overshoot. Do not hand-tune undocumented glass squish parameters. Retarget interactions during animation; do not lock the entire screen until a flourish ends.

Album art itself is static unless an actual supported animated asset is supplied. A tasteful background motion treatment is not “animated cover art”. Never create fake equaliser bars that imply measured audio activity. If a visualiser is later built, scope its audio-analysis cost, data access and true signal semantics separately.

Ambient motion stops when offscreen, obscured, the app is inactive/backgrounded, Reduce Motion is enabled, the user disables it, or power/thermal policy requires it. At most one prominent animated artwork composition is active in a typical scene. Music playback must continue independently of animation visibility and lifecycle.

## 7. CarPlay is a different design surface

CarPlay ships in the first release **only when the required capability, signing and real test path are satisfied**. Missing entitlement is a visible release blocker, not a reason to quietly remove this requirement or claim success from a mock interface.

- Use Apple's supported audio app templates and navigation patterns. Do not recreate iPhone Liquid Glass chrome or Prism animations on the car display.
- Prioritise Now Playing, recent listening, playlists, favourites and downloaded music within supported template limits.
- Browsing is concise and predictable. No playlist editing, elaborate rating editor, animated backgrounds or phone-authentication flow while driving.
- The vehicle and phone observe the same queue and playback state. Commands are idempotent where appropriate and cannot create two players.
- When the server is unavailable, downloaded music remains reachable without forcing the driver through an error wall.
- Respect Siri/voice and system command affordances only as actually implemented. Do not advertise unsupported voice intents.
- Disconnection, reconnection, cellular loss, audio focus interruption and command delivery after phone backgrounding are essential test scenarios.

## 8. Accessibility, light/dark and focus are first-class design work

- Build **separate art direction for light and dark**. Light is luminous and saturated, not dark mode with inverted pixels; dark is deep and colourful, not pure black behind neon text.
- Offer System/Light/Dark preference with immediate, coherent updates in every window and sheet. System material still respects accessibility and its own appearance preferences.
- Test bold/bright/black-and-white covers and missing artwork. Readability must not depend on a friendly demo album.
- Colour never carries a rating, error, download state or selection alone. Pair it with text, iconography and accessibility value.
- Touch controls have adequate target sizes, generally at least 44 × 44 points on iOS. macOS uses native pointer control metrics, clear focus and keyboard alternatives rather than enlarged phone controls.
- Support VoiceOver reading order, meaningful headings, adjustable seeking/rating, selected/current-playing states, progress announcements that do not spam, and focus restoration after navigation or an edit.
- Support the largest iOS Dynamic Type sizes and relevant Mac text-scale/accessibility settings, long titles, right-to-left layout, contrast preferences and live changes to motion/transparency preferences. Do not claim that macOS supports iOS Dynamic Type.
- Avoid hover-only actions and context-menu-only access to core tasks. Keyboard focus remains visible above artwork and glass throughout motion.

## 9. Content and microcopy

Use short, precise, calm language inside a visually energetic product. Avoid marketing claims and implementation jargon in normal flows.

| Situation | Preferred example |
|---|---|
| Playlist local edit awaits sync | “Saved on this device · Waiting for connection” |
| Server cannot be reached | “Your server is unavailable. Downloaded music is ready to play.” |
| Duplicate addition | “3 tracks are already in this playlist.” → “Add again” / “Skip existing” |
| Partial download | “18 of 20 tracks downloaded” with a link to the two affected items |
| Source quality only is known | “Lossless source” with Audio Details explaining delivery/output |
| No portrait | Artist name and an intentional non-photographic placeholder |
| Conflicting playlist update | “This playlist changed elsewhere. Review changes before syncing.” |

Do not label a timeout “No results”, a queued write “Saved to Plex”, a cached portrait “Latest photo”, or a source FLAC file “Lossless Bluetooth”.

## 10. Design delivery and critique loop

The implementing orchestrators must deliver editable native design tokens and working views, not only attractive static mockups. Start with three high-fidelity vertical slices:

1. **iPhone Now Playing:** static and moving composition, glass controls, queue, truthful quality, light/dark, accessible/low-power variants.
2. **Mac playlist workspace:** real rows, duplicates, keyboard multi-select, drag reorder, a conflict state, and multiple window widths.
3. **Streaming-to-Offline-Library-to-CarPlay journey:** stream an undownloaded album directly from Plex, download a mixed-format collection, then cold-launch disconnected into the rich Downloads destination with cached art, local search, quality filters, a partly ready playlist, background playback and supported vehicle templates. The transfer tray never stands in for the Offline Library.

For each slice, capture normal, empty, loading, partial, failed and large-data states. Use permitted representative artwork and obvious fixture identities; never fabricate a working Plex connection for screenshots. Critique distinctiveness, usefulness and native behaviour separately. The ribbon signature must survive critique; remove unrelated decoration, not the user's expressive direction.

Link design evidence to the corresponding gates in [ACCEPTANCE.md](ACCEPTANCE.md), the mandatory S-series gates in [SETTINGS_AND_PLAYBACK_SPEC.md](SETTINGS_AND_PLAYBACK_SPEC.md), and the mandatory FE-series gates in [FEATURES_AND_OPTIONS.md](FEATURES_AND_OPTIONS.md). All confirmed essentials—including the integrated workflows and native Lock Screen experience above—are release-one scope. Do not relabel any as a separate optional backlog or silently defer it to declare the apps complete.

## 11. Implementation references

These local skill files were consulted for the brief. They are routing guidance; the active SDK and current official Apple documentation resolve API disagreements.

- [Frontend design](../.agents/skills/frontend-design/SKILL.md): distinctive, subject-grounded visual direction.
- [Liquid Glass](../.agents/skills/liquid-glass/SKILL.md), including its [availability firewall](../.agents/skills/liquid-glass/references/availability-and-sdk27.md) and [accessibility guide](../.agents/skills/liquid-glass/references/accessibility.md).
- [Apple custom Liquid Glass](../.agents/skills/apple-swiftui-custom-liquid-glass/SKILL.md) and its [official-article distillation](../.agents/skills/apple-swiftui-custom-liquid-glass/references/official-article.md).
- [Liquid Glass motion](../.agents/skills/liquid-glass-motion/SKILL.md), including [Reduce Motion](../.agents/skills/liquid-glass-motion/references/reduce-motion.md), [morphing](../.agents/skills/liquid-glass-motion/references/morphing.md) and [instrumentation](../.agents/skills/liquid-glass-motion/references/performance-and-instrumentation.md).
- [Apple motion feel](../.agents/skills/apple-motion-feel/SKILL.md): named motion intent and interruptible gesture behaviour.
- [SwiftUI specialist](../.agents/skills/swiftui-specialist/SKILL.md), particularly [stable row identity](../.agents/skills/swiftui-specialist/references/foreach.md) and [data flow](../.agents/skills/swiftui-specialist/references/dataflow.md).
- [Apple: Applying Liquid Glass to custom views](https://developer.apple.com/documentation/swiftui/applying-liquid-glass-to-custom-views).


## Confirmed extension: album-wide atmosphere and visualizer

On2026-09-27 the user requested artwork-color response throughout the app whenever an album is selected, coordinated with the Mac implementation. Share source-derived `ArtworkPalette` values from ArtworkKit; compose native iPhone/iPad/Mac surfaces with the existing semantic foregrounds. Atmosphere can respond globally without recoloring semantic errors, quality facts or the album cover.

Optional Standard1080p/4K2160p visualizers are now in scope, superseding the earlier conditional visualizer note. Use real Metal drawable dimensions with explicit status, bounded optional analysis of actual post-EQ levels, and energy/accessibility suspension. Distinguish requested rendering resolution from connected display resolution and treat static artwork-only animation honestly. See the dated feature-contract amendment for exact semantics.
