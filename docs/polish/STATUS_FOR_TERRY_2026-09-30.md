# RevAMPed — completed packets and remaining first-release work

Checked 2026-09-30 11:20 UTC. The [active queue](../POLISH_WORK_QUEUE.md) records assignments and exact evidence. The [feature contract](../FEATURES_AND_OPTIONS.md) remains mandatory. These are bounded implementation/test results, not a completed release.

## Fades: not completed

Adjustable song-to-song fades, including intensity options, are **not implemented in the production renderer or native settings**. Current [PlaybackController](../../packages/PlaybackKit/Sources/PlaybackKit/PlaybackController.swift) reports gapless/fades unqualified; [TransitionPolicy](../../packages/PlaybackKit/Sources/PlaybackKit/QueuePolicy.swift) defaults to preserving the boundary. The [September27 audio experiments](../../packages/PlaybackKit/Research/Transitions/README.md) are historical isolated research. The strict composition overlap comparison failed; a diagnostic one-frame-offset comparison cannot qualify the product algorithm.

Required delivery includes Gapless/no overlap, album-aware Smart, manual1–12second crossfade, intensity choices, prepared incoming audio, conservative headroom and truthful processing. Existing EQ parameter smoothing is not a song crossfade.

## Completed and tested packets

| Packet | PASS scope | Remaining qualification |
|---|---|---|
| Twenty visualizer designs | Actual72nativeMetal buffer checks:20FullHD,20actual4K,20time-change pairs and12neutral palettes. Independent review accepted the four refined compositions. | Latest native inline flows, real audio response, sustained cadence, power and physical output. |
| Vivid player background | Native Mac labelled fixture: Light/Dark, titlebar continuity, moving album field, Artwork/Visualizer/Lyrics, saved Calm colours, retained Colours sheet and actualHD/4K still buffers. | Current imported-media journey, latest iOS renders and complete accessibility/energy checks. |
| Protected own-music importer | Core integrity, metadata/probe, duplicate-original, cancellation, atomic failure, reopen and lease checks/reviews. | Native Files/Mac picker, provider failures, relaunch and audio. |
| Typed device-playlist storage | Genuine occurrence CRUD/order/repeats, atomic Undo, bounded JSON backup, strict envelope and recovery tests/reviews. | Latest native Add/Edit/Undo/Save/backup tasks and future mixed-source playlists. |
| Device adapters/Pause | Actual iOS/Mac SDK compiles and host fault tests; root ran eight iOS negative checks plus two temporary silent-item Pause checks. | Complete current app and physical output. |
| EOF/seek callback correction | Immutable registration-ticket and seek-fence regression tests plus independent source review. | Attached-item native EOF/seek/recovery/output captures. |
| Mac command eligibility | Actual SDK compile and independent source review; device capability/recovery and active Pause admission corrected. | Native keyboard/VoiceOver/reimport; small Refresh search-wording correction. |

## Original plan: remaining work

| Essential area | Not yet complete |
|---|---|
| Native UI/Liquid Glass | Continued composition/interaction polish; current full builds and native resize, scroll, keyboard, VoiceOver, appearance and energy matrix. |
| Player/artwork/lyrics | Latest iOS/device colour flows; real plain/timed lyrics addition, missing/offline/provider states and cold relaunch. Parser/store/native source exists. |
| Plex/Home/streaming | PARKED by Terry. Protected profile/PMS/live browse/playback and secure offline authorization remain open. No further PIN retry requested. |
| Playlists/sync/import/export | Mac typed Add/Save caller integration, whole native journeys, remote conflicts/outbox, M3U and complete matching preview. |
| Downloads/cache/storage | Premium artist/album/playlist browsing and search, resumable background transfers, renditions, Wi-Fi caching, shared assets, low disk and restart. |
| Gapless/fades/loudness | Production transitions, intensity controls, gain provenance, incoming readiness, trim, clipping/headroom and route/output measurements. |
| Broad codecs/quality | Mainstream/long-tail decoder corpus, licensed dependencies, seeking/recovery and truthful source/representation/processing/output evidence. |
| Full10-band EQ/presets/profiles | Shared implementation exists; complete streamed/offline, rapid gesture, extreme headroom, bypass, reconnect and physical-route qualification. |
| Sleep timer | Full background, stream/offline, seek, queue-change and overlap behavior. Existing duration/boundary/cancel code is preserved. |
| Queue/history/restore/save | Genuine Mac completed history, exact inclusion/preview, current Save callers, named sessions and durable/native fault journeys. |
| Smart collections/suggestions | Complete native workspaces, unknown facts/index scope, real listening inputs and daily mix generation/play/save. |
| Credits/editions/discs | Complete contributor/edition provenance and deliberate native presentation. |
| Private stats/bookmarks | Qualifying listening-event producer and native UI; typed device bookmark contract is ready, implementation/verified resume remains open. |
| Health/storage suggestions | Non-destructive reports/repair, unique-byte previews, shared retention/active lease safety and native cleanup flows. |
| Commands/Siri/widgets | Full registry, Mac entities/widget, installed invocation, useful actions, stale/redacted and no-window states. |
| Lock Screen/CarPlay/Mac media | Physical locked-device artwork/control/background tests, CarPlay entitlement/device evidence and complete Mac system-media equivalents. CarPlay remains essential. |
| Release/reliability/accessibility | Complete fault/endurance, migration, security/licenses/signing, installed identity and target hardware/runtime evidence. |

## Latest additions: open

FE19iPhone/Mac listening continuity; FE20real daily mixes; FE21mixed imported/Plex library/queue/playlists; FE22verified compatible asset reuse; FE23excellent search and optional actual explicit-content/quality/codec labels. These are now required. Native Handoff and shared identity dependencies are being reconciled before implementation. Imported-media cloud upload is not implied; intentional repeated playlist entries must survive asset deduplication.

## Teamwork and next step

Root coordinates original iOS chat01a0e13b and bounded Mac/shared workers, with one owner per file and compiled API checkpoints. Both apps consume one shared playback/storage/palette/visualizer implementation. One driver owns native app/simulator/audio tests. Current work finishes iOS/Mac typed Add/Save and device colour callers, then coherent builds and isolated native own-music journeys.

Actual environment: Mac27.2/26B5091g host, selected SDK27.0, iPhone18Pro simulator27.0. Physical iOS27.2, complete release evidence and external entitlement gates remain OPEN/BLOCKED.
