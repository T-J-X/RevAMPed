# RevAMPed — shared architecture

## 1. Architecture mandate

Build two genuinely native clients over one tested music platform. Product ambition is a personal Plexamp replacement with more intuitive playlist workflows and a vivid, beautiful, fully Liquid Glass interface. Reliability and audio truth are part of that ambition. This document is a proposed implementation contract, **not evidence that modules already exist**.

Use [design research](UI_GUI_RESEARCH.md), [design direction](DESIGN_DIRECTION.md), [protocol research](PLEX_AND_AUDIO_RESEARCH.md), and the [codec audit](CODEC_DEPENDENCY_AUDIT.md) to make technical decisions. Prove SDK availability against [the observed toolchain](TOOLCHAIN_BASELINE.md). The first release includes offline listening and iOS CarPlay.

## 2. Repository and targets

Planned source structure:

```text
apps/
  ios/                     iPhone/iPad app target, CarPlay scene, platform tests
  macos/                   macOS app target, desktop scenes, platform tests
packages/
  RevAMPedDomain/           identifiers, immutable domain values, service contracts
  PlexKit/                 authentication, discovery, versioned API adapters
  PlaybackKit/             queue, transport, decoder adapters, audio policy
  LibraryStore/            persistence, search index, downloads, durable sync journal
  ArtworkKit/              image identity, cache, refresh, palette, optional enrichment
  DesignSystem/            shared semantic tokens and portable presentation primitives
docs/                      architecture, decisions, evidence, work-packet ownership
research/                  source/provenance manifests, not unreviewed runtime code
.agents/skills/            full locked skill trees shared by both apps
```

Start with native Xcode application targets and shared Swift package products. One repository and one versioned domain contract reduce duplication. A module list is a responsibility map, not a demand for a package per tiny abstraction; consolidate products if a spike shows simpler boundaries without dependency cycles.

```mermaid
flowchart TD
    I[iOS and iPadOS shell] --> C[Application composition]
    M[macOS shell] --> C
    CP[CarPlay scene in iOS process] --> C
    C --> P[PlaybackKit]
    C --> L[LibraryStore]
    C --> X[PlexKit]
    C --> A[ArtworkKit]
    C --> DS[DesignSystem]
    P --> D[RevAMPedDomain]
    L --> D
    X --> D
    A --> D
    C --> OS[Platform audio and lifecycle adapters]
```

Composition injects concrete adapters. A lower-level service does not import either app target. Service contracts live near their domain responsibility; avoid a generic dependency-container framework or protocol for every struct.

## 3. Shared versus platform-specific

| Shared | iOS/iPadOS | macOS |
|---|---|---|
| Plex identity, auth, discovery, API normalization | Audio session, interruptions, background audio | Audio device discovery, route policy, device removal |
| Library, search model, ratings | Touch-first navigation and adaptive tablet layout | Sidebar, table density, keyboard, menu and focus routing |
| Playlist operations and synchronization | CarPlay templates and lifecycle | Main window, mini-player, settings, multiple windows |
| Queue, playback policy and quality facts | Now Playing and remote-command adapter | Appropriate desktop media-command adapter |
| Offline manifests and media validation | Background transfer/session lifecycle | Desktop transfer, app sleep and termination handling |
| Artwork identity/cache/provider policy | Touch/VoiceOver and Dynamic Type | Pointer/keyboard/VoiceOver and resizable layouts |
| Semantic visual tokens | Native mobile chrome and transitions | Native desktop chrome and window materials |

Shared tokens must not force identical layouts. No cross-device queue continuity service, remote control of other Plex players, or visualizer is implied by v1 unless its packet is explicitly added. Local playback on both apps is required; offline, playlists, ratings, accurate quality, CarPlay, true gapless playback, smart/manual fades, full EQ, Wi-Fi caching and selectable download quality are not optional stretch goals. The [settings specification](SETTINGS_AND_PLAYBACK_SPEC.md) owns their details. The [complete feature contract](FEATURES_AND_OPTIONS.md) also makes smart playlists, sleep timer, queue recovery/undo/save, lyrics/credits, private stats/bookmarks, import/export, non-destructive cleanup suggestions, Mac command search, Siri and widgets **required v1 work**, following the user's explicit scope expansion.

## 4. Domain identity and state

- Scope remote media identity by account, server machine identifier, library section, and item key. A `ratingKey` alone is not globally unique. Separate a temporary connection URL from server identity.
- `TrackID` identifies music metadata. `PlaylistEntryID` identifies one occurrence of a track in one playlist. `QueueEntryID` identifies one queued occurrence. Duplicate tracks are valid and must never collapse in SwiftUI identity or persistence.
- Preserve album artist versus track artist, compilation status, multi-disc numbering, release/version, explicit status when available, source media variants, and unknown fields.
- Represent missing information explicitly. Unknown bit depth is not 16-bit. Unrated is not zero stars. Artwork unavailable is not an endless loading spinner.
- Store source facts and origin timestamps separately from inferred presentation. A user artwork override outranks an automatic refresh until the user resets it.
- Treat queue state as user data: current occurrence, position, upcoming order, original order for unshuffle, repeat mode, history, and recovery epoch.
- Normalize to typed values at adapter boundaries; do not distribute raw Plex dictionaries or XML nodes throughout views.

Use Swift 6 concurrency with explicit isolation. UI-facing feature state is normally `@MainActor` and observable; send immutable snapshots across boundaries. Stateful services may be actors. Audio render callbacks are not Swift actors: keep them allocation-free and free of locks, I/O, actor hops, or logging; precompute data and use an appropriate real-time bridge only where needed.

Smart playlist predicates and local listening events are typed, persisted and account-scoped. Keep local rules distinct from server smart playlists; event recording happens once per playback authority, not once per visible window. Lyrics/credits have origin and timestamp confidence; no invented synchronized timing. Playlist exports contain stable, portable identities, not authenticated media URLs. Import preview reconciles unknown items without silently dropping them; library cleanup remains advisory, not automatic source deletion.

## 5. Authentication and Plex connections

Build a versioned authentication adapter around the current officially documented flow. Research has identified newer JWT PIN guidance; do not freeze implementation around an older third-party tutorial. Confirm actual signing, nonce, expiry, refresh, account switch, and legacy interoperability requirements against current docs and real responses.

Use the system browser authentication experience, Keychain-held secrets and private keys, and a stable app client identifier. Never request a Plex password inside a homemade login form. Cancellation, timeout, browser dismissal, revocation, refresh contention, server-specific tokens, and reauthentication are explicit states.

Discover authorized resources and evaluate reachable secure connections. Prefer viable direct connections according to user policy and measured reachability; fallback to remote/relay only with accurate quality/latency explanation. Cache a known-good endpoint, but do not race unlimited probes on every row load. A server's advertised URLs are candidates, not proof of trust or reachability.

Prevent credential leakage on cross-host redirects and artwork URLs. Use host-scoped authorization, redaction, TLS validation, and versioned connection policy. Treat a user-configured local insecure server as an explicit narrowly scoped compatibility setting, never a global transport-security disablement.

Capabilities must include account entitlement, server version/features, media availability, and effective permissions. A client implementation does not grant a Plex service entitlement. Avoid scraping protected provider catalogues or assuming Plexamp-exclusive features are public APIs.

## 6. Library, browsing, search, and metadata

Build a paginated local catalog with incremental refresh and disk persistence. An initial screen must not await a full-library import. Retain useful stale data while refreshing and expose offline/server-unavailable states without wiping the library.

Offer fast local search plus cancellable/debounced server search where it adds results. Reconcile by stable identity, normalize diacritics deliberately, and rank exact artist/album/track matches sensibly. Preserve search text, navigation and scroll when returning from an item.

Artist refresh policy: use Plex identifiers and server artwork first; optional authorized provider enrichment requires confident identity, documented usage rights, rate limits, cache lifetime, attribution and fallbacks. Prefer stale images during refresh. A TTL means a refresh attempt, not guaranteed new imagery. No blind name-only photo replacement for ambiguous artists.

Image pipeline: canonical identity keys independent of expiring credentials; downsample to display size; coalesce requests; bound decoded-memory cache; use disk cache and conditional HTTP validators where supported; negative-cache missing art; cancel irrelevant work. Palette extraction and optional visual effects happen off the main actor and are cached separately.

## 7. Playback and codec coverage

Before choosing an engine, test representative owned or properly licensed media through the actual installed frameworks. Separate codec, container, file versus stream, seek support, metadata, native decoder availability, and output-device behaviour. Consult the expanded codec audit; it is not enough to list file extensions.

The coverage mandate is broad, not limited to what happens to be in today's library. Evaluate AAC/HE-AAC variants, ALAC, FLAC/Ogg FLAC, MP1/MP2/MP3, PCM integer/float in WAV/RF64/W64/AIFF/CAF, Opus and Vorbis; investigate WavPack, APE, Musepack, WMA variants/ASF, TTA, TAK, Shorten, and DSD/DSF/DFF/DST. The codec audit distinguishes additional multichannel and specialist candidates. The user's library prioritizes work but does not cap the compatibility program. Select a broad, justified decoder set without importing duplicate engines, encoders, unrelated network stacks, or every FFmpeg feature by default.

Present stable Swift interfaces over tested Apple and open-source C/C++ implementations. Do not rewrite mature compression algorithms in Swift just to call the app native. For every claimed codec/container pair, publish a support row for direct Plex streaming, verified local downloads, seek, metadata, gapless where applicable, and restrictions. Downloaded source, compiled decoder and successfully exercised playback are separate stages; “all codecs perfectly supported” is not a substitute for this evidence. Unsupported/protected formats get a precise state and any authorized, clearly disclosed server fallback.

Prefer native decode/playback when it meets gapless, seeking, streaming, route, and energy requirements. Evaluate a narrowly built open-source decoder/demux adapter when it fills a proven gap. Do not hand-write codecs. Server transcoding is an explicit capability/policy fallback, with reason and actual delivered quality visible; lack of direct support must never masquerade as direct playback.

Native API names are candidate implementation mechanisms, not codec guarantees. Spike AVFoundation/Core Audio first; choose a unified queue/coordinator that can host native or custom decoder backends without separate competing transport state. Avoid a premature custom PCM engine if native playback meets measured acceptance, and avoid an AVPlayer-only commitment if it fails required gapless behaviour.

Document exact source pins, hashes, licence/build choices, notices, architecture slices, link dependencies, and reproducible acquisition before adding a native codec. Do not silently enable GPL/nonfree FFmpeg options or bundle an unneeded catch-all binary. Keep source download/build artifacts separate from tracked app code.

Playback state machine: idle, preparing, buffering, playing, paused, seeking, recovering, ended, failed; enrich with current-item generation and route/session state. Stale completion events must not replace a newer play request. Cancellation of a preparation must cleanly release its connection/decoder.

Buffer and prefetch policies adapt to local/remote/network cost and available memory. Seek through byte ranges only where the transport and demuxer support them. Reconcile server-transcode sessions and terminate unused sessions. Do not expose raw media URLs as persistent identifiers.

Test gapless using actual output capture and known continuous reference material, not merely an `ended` callback. Account for encoder delay/padding, pre-roll, resampling, track boundaries, album ordering, and decode EOF. **Smart fades and manual crossfades are also required**, not synonyms for gapless. Smart mode preserves contiguous album/live-work boundaries without overlap and applies analysed, bounded transitions where appropriate; user overrides are explicit. Choose an engine capable of preparing and scheduling both adjacent and overlapping streamed/downloaded sources. Test clipping/headroom, interrupted transitions, route changes and mixed formats. The shared [playback/settings specification](SETTINGS_AND_PLAYBACK_SPEC.md) owns behaviour and quality claims. Loudness normalization, crossfade and any other DSP change the path and must be disclosed.

## 8. Audio-quality truth model

Quality inspection is a four-stage report:

1. **Source:** container, codec, source bitrate, sample rate, bit depth, channels, source confidence.
2. **Delivered:** direct file/stream, remux, or transcode; delivered format; server reason when available.
3. **Processing:** decoder output format, resampling, loudness/gain, EQ/crossfade if enabled.
4. **Output:** route/device, observed negotiated format when knowable, and unknowns.

Use labels such as “Lossless source · FLAC 24-bit/96 kHz” and “Streaming AAC” without conflating them. Do not claim bit-perfect, hi-res output, spatial audio, or lossless Bluetooth/AirPlay merely because source metadata says so. macOS sample-rate changes affect shared hardware; require explicit user opt-in for device-altering policies, restore prior state where appropriate, and treat device removal robustly.

## 9. Queue semantics

Specify exact actions: **Play now**, **Play next**, **Add to end of queue**, **Replace queue**, **Remove from queue**, and **Clear upcoming**. Playlist edits do not silently rewrite an already-started listening session; define when subsequent playlist changes enter the queue. “Play next” preserves batch order.

Shuffle stores a recoverable permutation over occurrences. Repeat-one, repeat-all, history, and manual insertions must interact predictably. Removing the current occurrence has a defined continuation rule without restarting audio. Queue restoration after crash does not auto-play unexpectedly. All surfaces, including CarPlay, share these commands and snapshots.

## 10. Playlist synchronization — the core reliability feature

Support create-empty, rename, description/artwork where writable, append, duplicate occurrences, remove selected occurrences, stable batch reorder, delete with deliberate confirmation, and an appropriate recovery/undo affordance. Distinguish static editable playlists from smart/dynamic or permission-limited sources.

Server playlist occurrence identifiers, not track keys, address existing entries. Newly inserted offline occurrences receive local UUIDs until reconciliation maps them. Represent operations by stable identity and relative anchors, not only fragile numeric indices. Never call a helper that resolves only the first matching track when the user selected the second occurrence.

Proposed durable transaction boundary: persist optimistic local state plus its pending operation in one local database transaction. Render that state immediately. A serialized per-playlist sync worker submits operations, validates results, then persists acknowledgments and mappings. Parallel playlists may sync independently; account changes invalidate the appropriate work.

Journal each operation with operation UUID, account/server/playlist IDs, local occurrence IDs, base snapshot fingerprint, intent, anchors, attempts and status. A local operation UUID does **not** make a Plex endpoint remotely idempotent. After a timeout where the remote write may have succeeded, re-read and reconcile before retrying an append or delete.

Plex does not currently provide a proven playlist compare-and-swap transaction in the researched surface. Do not fabricate one using a local timestamp or lock. External clients can race. Re-fetch, compute changed occurrence sets/order, rebase compatible intents, preserve both remote and pending state, and surface a conflict when intent cannot be determined safely.

Undo before sync can cancel/rewrite journal operations. Undo after confirmed sync is a compensating operation against current state, not a guaranteed rollback. A playlist deleted remotely or lost permission requires a recoverable local copy/export and user decision; never silently recreate or overwrite remote data.

Tests cover duplicate-heavy sequences, offline reorder+append+remove, interrupted writes, restart recovery, concurrent external edit, partial failure, delayed responses, permission changes, and very large playlists. Property/model-based tests must preserve occurrence multiplicity and user intent. Full unobserved cross-device atomicity cannot be promised.

## 11. Ratings

Use a normalized domain value for half-star ratings and an explicit unset state. Current official research describes a 0–10 server scale; common clients map value 7 to 3.5 stars. Verify exact rounding, per-user persistence, track/album/artist support, and clear/reset semantics on the target server before wiring writes. Community reset behaviour is not a documented guarantee.

Show an accessible explicit picker in addition to gestures; a long press cannot be the only way to rate. Read-after-write, offline pending status, reauthentication, conflict behaviour, and reversal must be consistent with other durable mutations. Local-only favourites must be labelled separately if Plex does not expose the desired semantics.

## 12. Plex streaming and the dedicated Downloads library

Direct streaming from the user's Plex server and offline playback are equal first-class delivery modes. A file-only decoder library cannot satisfy streaming by itself. Prove byte delivery, buffering, range/seek behaviour and any demux adapter on real server streams as well as local files.

**Downloads is a music destination, not a settings pane or transfer queue.** On iOS it has its own top-level destination alongside Listen, Library, Playlists and Search. On Mac it has a top-level sidebar destination. Give it the same vivid artwork, complete light/dark themes, full appropriate Liquid Glass and interaction quality as online browsing.

Inside Downloads, offer Albums, Artists, Playlists and Tracks with artwork-rich browsing, useful list/table alternatives, local search, sort, favourites/pinned content where supported, quality filters and ready/partial availability. Every offline album/artist/playlist detail must remain navigable with cached art and metadata after a disconnected cold start. Show “18 of 20 ready” instead of making a partial playlist look complete; offer an explicit Play downloaded tracks action.

Keep active/paused/failed transfers in a separate expandable activity tray or view, so progress machinery does not replace the music collection. Storage management can show bytes by album/quality, largest or least recently used downloads, multi-select removal and retention policy. “Remove download” never means delete music from Plex; references from other retained collections protect shared files. Distinguish a downloaded playlist snapshot from the current remote playlist and make automatic refresh versus fixed snapshot behaviour explicit.

An offline library is not an HTTP cache. Use explicit persisted jobs, item manifests, media identity/version, selected source/transcoded quality, byte count, checksum when computable, verification state, storage location, permission/entitlement evidence, and references from downloaded playlists/albums.

Support queued/downloading/paused/verifying/ready/failed states, retry with resume only when validators prove compatibility, Wi-Fi/cellular policy, storage estimates and limits, cancellation, low-disk handling, and clear deletion. Promote a temporary file to playable storage atomically only after validation; never show a partially written file as ready.

Deduplicate physical media while retaining logical download memberships. Removing an offline playlist must not remove media still explicitly retained elsewhere. Persist artwork and enough metadata for fully disconnected navigation and cold-start playback. Queue/edit/rating changes remain durable offline.

Use platform-supported background transfers where the request type supports them; do not assume the OS grants indefinite background execution or that a segmented transcode is an ordinary resumable file. Reconcile jobs after relaunch, force-quit, account switch, credential expiry, server deletion, and changed media versions.

Check current Plex download/streaming permissions and actual transfer endpoints. Personal use does not establish service entitlement. Never extract or bypass protected third-party audio. Downloads requested here refer to authorized music in the user's Plex library.

Provide independent settings for streaming, opportunistic cache and explicit download representations. **Original** means retaining the authorized original source representation without client lossy re-encoding, not upsampling or relabelling a transcode. Lower selectable profiles must be backed by actual server codec/bitrate capability and show the resulting format. Changing a default affects future transfers; replacing completed downloads is an explicit verified atomic operation.

Automatic Wi-Fi caching is required: bounded upcoming-queue/recent-listening prefetch, a user-set budget and reserve, network-cost/constrained-path policy and recoverable background limitations. Cache entries are evictable; explicit Downloads are protected. Deduplicate only compatible verified representations. Promoting a cached file into Downloads succeeds only if it satisfies the requested representation and integrity contract; a low-quality cache cannot silently fulfil an Original download.

## 13. CarPlay — first release

CarPlay is an iOS scene over the shared playback/queue/library services, using Apple's supported audio app templates and permitted controls. Browsing, recent listening, playlists, offline-only availability, Now Playing and remote commands must work with the phone locked and as connectivity changes.

Do not bring expressive phone backgrounds, custom glass editors, star-rating grids, or playlist conflict dialogs into driving templates. The phone and Mac remain the rich interfaces; CarPlay prioritizes safe, quick audio access within system presentation.

Develop supported simulator flows now. Track entitlement, signing/provisioning and physical CarPlay verification separately. Never hide a missing deployment capability by checking off a simulator-only mock or quietly moving the requirement to a later release.

## 14. System surfaces, persistence and operational policy

Beautiful iOS Lock Screen playback uses Apple's native Now Playing presentation. Publish accurate current title/artist/album, high-resolution cached artwork, duration/elapsed/rate and supported remote-command state. Associate asynchronous image completion with the current item generation so late artwork never replaces the next track's cover. Update timeline anchors on meaningful playback changes instead of rebuilding artwork or metadata every tick. Native expanded-art presentation is controlled by iOS and the user; arbitrary glass layouts or animated lock-screen artwork are not app guarantees. Test locked streaming/downloads, seek, interruptions, remote commands and Control Center on an actual phone.

Siri/App Intents and widgets are required on their supported platform surfaces. They consume shared stable entities and minimal account-scoped snapshots, with actual platform execution/foreground rules checked in the App Intents skills and SDK. A widget/intent extension must not create a second playback engine or duplicate a retried playlist write. Route commands through the authorized playback/application authority and verified interprocess mechanism where necessary; secrets stay in properly scoped secure storage, not widget timelines or export URLs.

Choose SwiftData, Core Data, or a SQLite wrapper only after proving migrations, transactionality, indexed search, and durable outbox behaviour. Do not use UserDefaults for queues, playlists, or journals. A file-store plus database must survive partial commits via explicit recoverable states.

Schema migration tests use representative older stores; failed migration preserves a recovery copy. Partition account-bound data. Sign-out should explain retained offline-media policy and remove credentials; never leak one account's metadata to another.

Use structured, redacted local logging and signposts for startup, browse latency, image work, playback preparation, stalls, decoder failures, and sync. Export diagnostics only through an explicit user action, with redaction and no listening telemetry upload by default.

## 15. Engineering and release gates

Contracts and difficult spikes precede broad screen implementation. Build a complete vertical slice—authenticate, browse, play, inspect quality, edit a disposable playlist—before parallel feature expansion. Fixtures are necessary for reproducible UI/error states but do not replace real-server evidence.

Verify with Swift Testing for domain/model/integration logic where appropriate, XCTest/XCUITest for UI automation where supported, codec/reference fixtures, physical route capture, accessibility inspection, and Instruments performance/energy profiling. Test behaviour and invariants, not incidental SwiftUI tree shapes.

Candidate budgets and the final test matrix live in [Acceptance](ACCEPTANCE.md). Record actual hardware/library sizes/runtime/build/network/route in measurements. No success claim may exceed its evidence scope.

Completion means both apps work with the authorized Plex library, preserve user intent, deliver the complete first-release requirements, and pass platform-specific visual, performance, accessibility, audio, offline, and CarPlay gates. A high-fidelity mock, a clean compile, or an attractive hero screen alone is insufficient.
