---
name: revamped-playlist-sync
description: Implement and investigate RevAMPed playlist editing, duplicate occurrences, ordering, offline mutations, durable outbox recovery, ambiguous writes, and conflicts with other Plex clients. Use for playlist correctness and synchronization tests.
---

# RevAMPed playlist synchronization

Read the playlist sections of `docs/ARCHITECTURE.md`, `docs/PLEX_AND_AUDIO_RESEARCH.md` and `docs/ACCEPTANCE.md`. Work from the current Plex contract; do not fabricate server transactions or compare-and-swap support.

## Identity before UI

Track identity is not playlist occurrence identity. Repeated copies of a track are valid. Server occurrence IDs address existing entries; new local occurrences use persistent UUIDs until reconciled. Queue occurrences have their own IDs. A `ForEach` keyed by a track or array index fails this contract.

The UI must offer create-empty, add, rename, multi-select, remove, reorder, and predictable recovery. A smart/dynamic or read-only playlist is not silently converted into a writable static playlist. Keep selection stable through background refresh and resolve a drag in the playlist's actual ordering, not a temporary filtered/sorted projection.

## Durable intent

Persist optimistic local state and an operation journal entry in the same local transaction. Operations carry account/server/playlist scope, occurrence IDs, relative anchors, base snapshot/fingerprint, operation UUID, attempt state, and a recovery record.

Serialize mutations per playlist. Acknowledge only after response validation and required read-after-write reconciliation. The local operation UUID is not remote idempotency; do not promise exactly-once delivery when the server offers no such primitive.

If a request times out after it might have succeeded, re-read before retrying. Blindly retrying append can duplicate music. A third-party helper that searches by track key may affect the wrong repeated occurrence; use the server occurrence contract.

## Rebase and conflicts

Refresh remote state before applying stale intents. Rebase compatible changes by occurrence IDs and anchors. If another client removed an anchor, changed permission, deleted the playlist, or made intent ambiguous, preserve the local pending copy and offer an understandable resolution. Do not overwrite the whole remote playlist to make a local optimistic view look correct.

Undo before sync can remove/merge pending operations. Undo after sync is a compensating edit against current remote state. Neither a local mutex nor a local timestamp protects against external clients.

State transitions—pending, syncing, applied, retryable, conflicted, failed—must be recoverable after process termination and visible where useful, without implementation jargon in the product UI. Account changes cannot send old edits to a new account/server.

## Behavioural verification

Use model/property tests and a designated disposable server playlist. Cover:

- Duplicate occurrences; selecting/removing/reordering only the intended copy.
- Stable batch order and insert-at-start/end, including an empty playlist.
- Offline append/reorder/remove followed by restart and reconnect.
- Lost response after successful append; partial batch success; repeated retry.
- External append/remove/reorder and deleted-anchor conflict.
- Permission loss, auth refresh, remote deletion, and account switch.
- Filter/sort/search views, long playlists, undo before/after sync.

Assert occurrence multiplicity, intention-preserving order, durable recovery and no silent lost edit. A matching screenshot or a successful HTTP status is not sufficient.
