# Library, listening and storage

## What the Apple source can do

Begin in Listen or import music without signing in. Settings → Connected Services is the only account-management destination. The input catalog belongs to the selected device library or authorized person. Changing sources still observes the existing isolation and playback fences. A common view does not authorize a mixed session. Explicitly retained originals use their measured edition.

- Search understands title, artist, album, year, codec, format and genre fields. Names, years and tags are music metadata. Never pass file locations, account identifiers or request values to the search index.
- Daily listening uses real favourites, high ratings and eligible local history first. When those signals are missing it can use the currently playing edition or eligible authored playlists. If no signal exists, there is no invented recommendation. Each reason points at evidence for the choice. Suggestions are stable during the same UTC day for identical inputs. Queued recordings and unavailable editions stay excluded.
- **Make a Song Mix** takes a recording in the active catalog and shows related artists, albums or genres in a reviewable set. Selecting a song never opts into history. Confirm replacement of existing playback. Offline-only listening uses validated retained editions. Changing the active edition, profile or policy invalidates pending actions.
- In Settings, song labels show explicit content by default. Codec and quality are opt-in. A missing advisory stays unknown. Known source sample rate and bit depth are independent of the device output format. The labels also supply spoken text.
- The app keeps user-authorized original files private. Listening history is optional, scoped and bounded. Never upload the catalog or a playback log. See the [service boundaries](CONNECTED_SERVICES.md).

## Personal playlists on this device

1. To import a DRM-free purchase, open the device library. Choose **Add Music** and select up to 256 files. The import journal keeps one outcome per selection. Exact duplicates can reuse the original without creating another recording. An oversized selection is rejected before a file is copied.
2. Choose an authorized Plex profile and music section in **Settings → Connected Services**. Open **Playlists → Personal Playlists**. A personal playlist is local to this app. It can refer to imported originals and existing verified files from the selected personal Plex library. It never uploads files or edits a server playlist.
3. Creating the first personal playlist requires confirmation of the version 3 library format. A previous build may be unable to reopen it. Browsing alone leaves the existing format intact. Test this on a disposable fixture library before upgrading real data.
4. A private playlist preserves order and each occurrence, even for A, B, A. Moving or removing one A leaves the other intact. The same library can hold up to 512 lists, 64 saved sessions and 100,000 entries across the shelf. Each list or queue accepts at most 10,000 entries.
5. Playback validates the exact edition and current permission of each referenced original before replacing a queue. An unavailable row blocks the complete selection. Switching person or library retires pending actions and hides inaccessible metadata. Returning to the same library does not reactivate an old confirmation.
6. The saved personal queue keeps the current occurrence, position, shuffle order and repeat mode. It is independent of the ordinary device and Plex queues. Clearing it writes a scoped deletion. An unsaved clear is retried on departure using the original writer. Starting ordinary playback keeps the last personal position. No server synchronization is implied.

Preparation reports the number of unique originals verified. A playlist with five entries for one original still plays all five occurrences. Cancellation, a changed playlist or an expired library invalidates the pending replacement. If a newer saved queue arrives, stale progress must not overwrite it. Review the changed queue before explicitly adopting it or replacing it. Recheck the saved revision when acting on that choice.

The [shared presentation](../../apps/shared/PersonalPlaylists.swift) owns the editor visit and the ordered save operation. The [store](../../packages/LibraryStore/Sources/LibraryStore/ListeningCollections.swift) validates ownership and revisions. Both hosts use the original playback controller. A retained original is never substituted blindly when the server metadata changes.

## Storage review

The [Store](../../packages/LibraryStore/Sources/LibraryStore/RetainedAssetPool.swift) counts logical songs, distinct files and bytes that may be recoverable. Counts apply to the chosen scope. They are estimates, independent of actual filesystem allocation. Review device originals alone, or include those originals explicitly when reviewing a particular Plex library. No account is automatically included by another account.

The confirmation carries the reviewed store revision. Changing the scope, bindings, file or lease state invalidates the plan. Immediately before reuse the store checks complete managed bytes, representation and stable file identity, then rechecks the revision and active pins. An eligible plan commits all changed bindings in a single manifest update. Each song keeps its own logical identity and retention reasons. File collection follows the commit and waits for any remaining owners. Interrupted collection may leave extra bytes for recovery.

A confirmed change can upgrade the manifest to v2. Older builds cannot open that version. A review without an eligible change leaves the earlier format intact. Test on disposable synthetic libraries before any migration of real user data. Keep the older-build warning visible and verify current-version reopening after interruption.

The optional server media version distinguishes two editions even when the part key and length agree. Older records without it still decode. Preserve the selected version when binding the measured length. A fresh download may reuse only the selected stored version. The retained copy leads with the selected part and keeps alternatives in order, leaving the catalogue untouched. Legacy records resolve an earlier non-first choice only from unambiguous stored facts. After reopening, Downloads, playback and removal use that same choice. The old on-disk metadata order survives a retention edit. A catalogue row with a sparse or multipart first entry stays visible without promoting a different file into its place. A version ID alone proves neither file integrity nor ownership.

When a refreshed server row has the same ID and part but a different byte count, the measured local edition remains separately accessible. The refreshed row loses its saved badge. A stale delete confirmation cannot remove a replacement artifact. Ownership and byte equality never prove that a server edition is still current or that another profile may use the same file. Fresh Plex downloads remain gated.

## Portable evidence and remaining checks

The controller-facing catalog is immutable per device generation. Grouping, indexing and sorting run off the main actor. Repeated queue edits can reuse that projection. The [50,000-song launcher](../../tests/LinuxAdapters/LongDeviceDiscovery.swift) verifies that three real queue mutations change exclusions and that four consecutive results have 48 distinct picks. Separate release-mode probes cover 250,000 invented records. Hardware timing, first-load cost, energy and peak working set on supported devices remain open.

The [discovery review](DISCOVERY_REVIEW.md) captured a day-to-day selection bias and tested the corrected tie break and genre coverage. Keep both waves. Portable tests cover corrupt or absent files, duplicate ownership, interrupted writes, stale confirmation, immutable catalog snapshots, unavailable anchors, changed byte counts and offline mix selection. Native checks still include file protection, accessibility, actual cover presentation, queued changes during playback, native decoder behavior, multi-window updates and restored-session permission checks. The Windows and Android studies remain separate from this Apple checkout.
