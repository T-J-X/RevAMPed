# RevAMPed native contracts

These files define what a platform must preserve at the boundaries between library, discovery, playback and presentation. They are small synthetic specifications. Never put tokens, private history, URLs, device paths, actual artwork or recordings in this directory.

| File | Use |
| --- | --- |
| [Prism seeds](prism-v1.json) | Shared colour, spacing, response and atmospheric motion values from the original Swift design. Apple maps its native semantic colours and motion curves. Android and Windows load the same token set. |
| [Components](components-v1.json) | Roles, destinations, account routing, controls, fallback behavior and opaque contrast pairs. Platform controls supply their own semantics. |
| [Playback](playback-v1.json) | Source identity, version selection, queue, opt-in listening rules and the discovery ABI. These are semantic contracts. Adapters keep native persistence formats. |
| [Discovery vectors](discovery-vectors-v1.json) | Synthetic normal, empty, unavailable, invalid and playlist-only cases with independently specified results. Run with the actual C implementation. |
| [Study](study-v1.json) and [sleeves](sleeves/) | 18 fictional records, six albums and six original Windows study SVGs. Android redraws the brief in Canvas. Apple retains its existing DEBUG artwork and library. No sample recording is distributed. |

## Application behavior

**Listen** opens the authorized local or selected library. Keep service controls in **Settings → Connected Services**. A new user can add files or open Settings from the empty state. Do not ask for service access to play files already selected on the device. For a failed connection, keep the device queue and selection intact. A closed Home scope must clear its covers, playlists, search, pending selections, private history and playback controls.

**One player** owns transport and the queue in each running app. A recording can occur many times. Every queue occurrence retains its own immutable ID through moves, undo, shuffle, restoration and system actions. A captured action must still match its source, session and occurrence immediately before playback. Restore paused. A position belongs to a particular representation. A changed file cannot inherit its predecessor's playhead.

**Offline** means the currently authorized original is retained and verified. A playlist can hold a second retention reference to a file. Removing the first reference must leave the file usable. Download-only actions must never switch to a stream. A transient transfer, a cache hit, and a recorded download job provide no proof of playback rights. During a partially unavailable queue, preserve order and explain what can be played. Suppress protected metadata when permission expires.

**Quality** shows separate source, stored, render and output-route evidence. Leave unknown values unknown. A lossless file does not establish a lossless active route. A strong entity tag provides range continuity only. Changed versions, account revocation or server rejection require a new authorization.

**System surfaces** use the same session. A CarPlay list is an authorized, capacity-limited projection into Apple templates. It cannot handle sign-in. Android media controls and Windows media transport actions must re-check the selected scope when invoked.

## Ranking

[PrismCore.h](../packages/RevAMPedDomain/Sources/PrismCore/include/PrismCore.h) defines the integer-only interface. Swift imports it as a module. Windows uses a C calling convention and Android calls it through JNI. The implementation uses fixed buffers, retains up to 48 signals and returns up to 50 suggestions. Callers pass a single authorized snapshot and retain a local mapping back to the recording IDs. A result is never a grant.

Use ascending unique positive recording ordinals. Artist, album and genre zero mean unknown. Plays are non-negative and days since play uses −1 for unknown. Encode an optional UTC day in bits 2–17. A zero day gives unrotated ordering. Reserve playlist seeds and queued recordings from results. Rank only actually available music. Omit future, foreign and unavailable evidence. Explain a recommendation with the supporting artist, album, genre, favourite or rediscovery reason. Hide numerical scores. Distinguish an empty but enabled history from disabled or unavailable history.

## Material and motion

Let the sleeve stay sharp against an atmospheric colour field. Keep translucent layers on navigation, transport and interactive surfaces. Respect system contrast, reduced transparency, reduced motion, energy and thermal state. Use an opaque field if the content behind controls cannot meet contrast. Keep focus and selection visible without relying solely on colour. Preserve both occurrence position and current state in spoken queue actions.

iOS, iPadOS and macOS use native SwiftUI and Apple materials. Android uses its own drawing, compositing and system capabilities. Windows uses system backdrops and WPF. CarPlay retains Apple's safe template geometry. All use original RevAMPed designs. Live blur, motion, screen readers and physical input require native verification.

## Verification

Run `python3 scripts/verify-contracts.py` from the checkout. It checks the colour and motion seeds against Swift, the study asset inventory, primary opaque contrast pairs and the C vectors. Run `bash scripts/verify-native-core.sh` for the larger synthetic catalogue and PCM checks. A contract documents the target behavior. See the [cloud evidence index](../docs/cloud/README.md) for implementation coverage, distinct build scopes and missing gates.

### Library search

[`search-v1.json`](search-v1.json) contains invented tags and ordered expected IDs. All words must match the same recording. Bare words may match different title, artist, album, genre, year, codec or container tags. Fold case, accents, width and whitespace. Straight or typographic double quotes keep a phrase in one field. A recognized field prefix restricts a term. Text uses substring matching, `year` is an exact whole year from 1 to 9999 or an inclusive ascending range, `codec` is exact and `format` matches an exact codec or container. Unknown prefixes stay literal. Reject queries over 512 UTF-8 bytes or 32 terms. Empty filters preserve source order.

Search only known metadata. Never index paths, connection details, source identities, placeholder artists or inferred codecs. Search a selected account or device registry and preserve occurrence order. A saved-only selection must use the saved edition through row actions and playback. Discard stale results on query, presentation or selected library changes. Do not log, transmit or persist queries. Use local native matching with these shared vectors. Field availability depends on measured or reported tags.
