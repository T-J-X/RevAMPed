# Library, listening and storage

## What the Apple source can do

Begin in Listen or import music without signing in. Settings → Connected Services is the only account-management destination. The input catalog belongs to the selected device library or authorized person. Changing sources still observes the existing isolation and playback fences. A common view does not authorize a mixed session. Explicitly retained originals use their measured edition.

- Search understands title, artist, album, year, codec, format and genre fields. Names, years and tags are music metadata. Never pass file locations, account identifiers or request values to the search index.
- Daily listening uses real favourites, high ratings and eligible local history first. When those signals are missing it can use the currently playing edition or eligible authored playlists. If no signal exists, there is no invented recommendation. Each reason points at evidence for the choice. Suggestions are stable during the same UTC day for identical inputs. Queued recordings and unavailable editions stay excluded.
- **Make a Song Mix** takes a recording in the active catalog and shows related artists, albums or genres in a reviewable set. Selecting a song never opts into history. Confirm replacement of existing playback. Offline-only listening uses validated retained editions. Changing the active edition, profile or policy invalidates pending actions.
- In Settings, song labels show explicit content by default. Codec and quality are opt-in. A missing advisory stays unknown. Known source sample rate and bit depth are independent of the device output format. The labels also supply spoken text.
- The app keeps user-authorized original files private. Listening history is optional, scoped and bounded. Never upload the catalog or a playback log. See the [service boundaries](CONNECTED_SERVICES.md).

### Saved music during library selection

On iPhone and iPad, a saved song used to stay visible after automatic selection even though tapping it opened recovery. The new server or library had invalidated the previous list of verified copies. The [app model](../../apps/ios/Composition/AppModel.swift) now checks the retained songs and saved playlists for each selection **before** requesting more data. If a request stalls or is cancelled, an available original stays playable. The same check covers an explicit selection and a retry. An unchanged, complete selection keeps its existing Store read.

This preserves two separate decisions. Downloads checks that the selected recording and saved edition match. Playback still opens a newly verified Store lease. No remote request can stand in for a missing original. Changing profiles hides the old selection. If the Plex client reports that the current Home profile is locked, a cancelled request or an older library visit must still retire that profile. A reply for another profile, a different signed-in account or a device library has no authority over the new selection.

The [Linux replay](../../tests/LinuxAdapters/QueueLifetime/Scenarios.swift) uses the production selection and Store reads with synthetic metadata. On a native device, run `savedAtUnlock` in the [Home fixture](../../apps/ios/Composition/Tests/HomeProfileLockChecks.swift.fixture), then stop discovery at each request. Tap the downloaded song, check its playlist and switch profiles. Confirm the correct recording, no online fallback and no late update to the next visit. Linux does not establish audible output or native interaction.

### When a local read or save is interrupted

Two windows can ask for saved playlists before the first read completes. If both leave, an empty placeholder still has no confirmed result. **Try again** checks the local songs and saved playlist captures. It does not request the server catalog. An old button is ignored after a new read or a profile change. A confirmed empty list stays empty through a cancelled refresh.

A write can finish on disk without returning a success to the app. In that case the [Store](../../packages/LibraryStore/Sources/LibraryStore/DownloadsSnapshot.swift) cannot confirm the saved songs, jobs and playlists together. Close and reopen RevAMPed before using those listings. The app withdraws the affected choices while leaving the queue in place. Reopening reads the persisted result. A failed write that left the previous manifest intact remains retryable.

On iPhone and iPad, interrupt a synthetic save before and after replacement. Repeat while opening Music, a playlist detail, Transfers and Settings. Check spoken feedback and Dynamic Type, dismiss the second window during a read, then return. After a lost acknowledgement, there should be no zero-storage claim, setup shortcut or endless loading indicator. Hold each catalog reply in turn. A profile lock still hides that person’s library.

### Choosing a song in a library playlist

**Play playlist** starts at the first occurrence. Tapping the second copy of a song starts at that position. Each row announces its position along with the title and artist. Reordering the library or updating a note preserves the choice. A renamed, removed or resized list requires another choice. These checks use the catalogue and the fully paged response available to the app. An edit still on the server may become visible only on refresh.

A completed empty read shows **This playlist is empty**. A failed read offers **Try again** in that detail view. A contradictory result asks the listener to return to Playlists and refresh. If the last local save is uncertain, the app asks for a reopen instead. The retained catalogue remains available for recovery and its playlist choices disappear from the phone, system commands and CarPlay together.

The [playlist checks](../../tests/LinuxAdapters/QueueLifetime/PlaylistDetail.swift) use the phone and tablet action bodies, a synthetic server and the queue owner. Try an A, B, A list in two windows on iPad, including the final A with VoiceOver, a cancelled retry, a changed Home profile and a later Pause. Check that the existing queue survives every rejected choice and that a failed read never appears as a zero-song playlist.

### Loading more music

A short reply can be the first page of a larger Plex library. The [shared Swift reader](../../packages/PlexKit/Sources/PlexKit/TrackCatalogRefresh.swift) advances by confirmed rows. It checks offsets, totals, duplicate recordings, library scope and the current server authorization. When a track response gives no total, request another page to confirm the end. A server can still reorder or edit songs without changing identifiers or counts. These checks cannot detect every change without a reliable server revision.

- On iPhone and iPad, Library and Search offer **Load more music** for the selected server. Search covers loaded songs. Changing the query or leaving Search cancels its pending request. A retry of a network failure asks for the same page. If the list or authorization changed, refresh from the start.
- A refresh shows the confirmed prefix followed by remaining cached songs. The final page removes stale rows. A cancelled task that already saved a page still publishes that page to the same visit. Song and playlist results are saved separately. If the Store cannot confirm the write, reopen RevAMPed before retrying.
- On Mac, the app keeps the prior catalog until a complete replacement is ready. Without a cache, each verified page becomes visible while the rest loads. Only a complete scan replaces the saved catalog.

The [protocol fixtures](../../packages/PlexKit/Tests/PlexKitTests/ProtocolTests.swift) and [scan tests](../../packages/PlexKit/Tests/PlexKitTests/TrackCatalogRefreshTests.swift) use fictional records. The [phone replay](../../tests/LinuxAdapters/QueueLifetime/Scenarios.swift) injects cancellation and failures on either side of file replacement. For native review, compile [HomeProfileLockChecks](../../apps/ios/Composition/Tests/HomeProfileLockChecks.swift.fixture) as the fixture entry point and run `pageRetry`. Check VoiceOver focus and large text after retry in Search, Library and album detail. Repeat with a cold and warm Mac cache. Linux cannot verify the Apple views or actual server behavior.

### Distinguishing songs with the same title

The device playlist editor on iPhone and iPad shows artist and album where available. Review order by position, check unavailable originals before saving and move just one occurrence of a repeated song. The spoken actions include these credits. Missing credits stay blank. The display filter discards apparent paths, links and projected device identifiers without rewriting stored tags or changing playback identity.

On device, test a playlist with the same title by two artists and a repeated first recording. Check the result with VoiceOver, large text and a narrow split view. Move the repeat, remove the first instance and reopen the saved order. A native view and real gestures still need Apple qualification.

## Pausing during a seek

On iPhone, iPad and Mac, pressing Play while a paused seek is still in progress waits for that seek to finish. This includes pressing Pause just after dragging the playhead. A second seek takes precedence. If the native player refuses the position, the app keeps the chosen time for retry and does not start at the old location. Changing the Mac output while positioning requires Play on the new route.

The [portable controller checks](../../tests/LinuxAdapters/TransportOrdering/EndScenarios.swift) exercise pending and rejected seeks with a repeated song, Pause, Stop, Next, a second seek and route changes. On Apple, check the actual scrubber, keyboard or remote Play command and output separately. Test a large saved file and a synthetic slow source. Listen for any sound before the position is confirmed.

### Scrubbing while playback continues

A successful seek during playback keeps the same player running. If the current seek is interrupted, the Apple controller pauses and keeps the chosen time for Play to retry. An older rejection cannot cancel a later scrub.

In the synthetic A, B, A queue, select the last A. Let the player reach 11 ms, scrub to 17 ms and repeat with a second target of 29 ms. Deliver the old end event and reject the current seek. A progress tick must leave the chosen target and occurrence intact. Play should resume at that target. Confirm the audible result on Apple hardware with the device controls as well as the app scrubber.

### A failed item at the end of a song

A [failed player item](https://developer.apple.com/documentation/avfoundation/avplayeritem/status-swift.enum/failed) can be visible before the controller receives its notification. A queued tick or end event must leave the selected occurrence, last accepted position, history and sleep timer intact. Verify an explicit retry starts from that position.

The [transport checks](../../tests/LinuxAdapters/TransportOrdering/EndScenarios.swift) deliver the failure before and after an end event, including an end held through a scrub. Repeat on the iOS and Mac players with end-of-track sleep on and off. Compare a healthy item with the same queue, pending seek and timing. Pause at a known position, then press Play before the first failure notification and again in a separate run between notifications. An old callback must not cancel that request. A failed attachment needs one fresh resolution. A healthy attachment should resume in place.

## Reopening a finished song

A song can finish after its last displayed time update. The [player](../../packages/PlaybackKit/Sources/PlaybackKit/PlaybackController.swift) records a fresh starting position only after accepting the end event for the selected occurrence. On the last song or when the sleep timer stops at the end of a track, the saved queue will replay that song from the beginning. Stopping partway keeps the current position. Scrubbing after the song finishes replaces the replay position with the point you chose.

If the finished item is still attached, the player waits until the rewind or scrub succeeds before sending Play. A failed seek keeps the chosen position for a retry. The [end-of-track replays](../../tests/LinuxAdapters/TransportOrdering/EndScenarios.swift) check that a late update from the old end does not overwrite it.

To check this with a disposable library, queue A, B, A. Finish the second A, remove it and use Undo. Verify the second A is selected and stays silent. Save and reopen the queue. Press Play and check that playback begins at zero. Repeat after a deliberate scrub, an early stop and a sleep timer. A late callback from the previous item must never change the selection or add a second history entry.

## Personal playlists on this device

1. To import a DRM-free purchase, open the device library. Choose **Add Music** and select up to 256 files. The import journal keeps one outcome per selection. Exact duplicates can reuse the original without creating another recording. An oversized selection is rejected before a file is copied.
2. Choose an authorized Plex profile and music section in **Settings → Connected Services**. Open **Playlists → Personal Playlists**. A personal playlist is local to this app. It can refer to imported originals and existing verified files from the selected personal Plex library. It never uploads files or edits a server playlist.
3. Creating the first personal playlist requires confirmation of the version 3 library format. A previous build may be unable to reopen it. Browsing alone leaves the existing format intact. Test this on a disposable fixture library before upgrading real data.
4. A private playlist preserves order and each occurrence, even for A, B, A. Moving or removing one A leaves the other intact. The same library can hold up to 512 lists, 64 saved sessions and 100,000 entries across the shelf. Each list or queue accepts at most 10,000 entries.
5. Playback validates the exact edition and current permission of each referenced original before replacing a queue. An unavailable row blocks the complete selection. Switching person or library retires pending actions and hides inaccessible metadata. Returning to the same library does not reactivate an old confirmation.
6. The saved personal queue keeps the current occurrence, position, shuffle order and repeat mode. It is independent of the ordinary device and Plex queues. Clearing it writes a scoped deletion. An unsaved clear is retried on departure using the original writer. Starting ordinary playback keeps the last personal position. No server synchronization is implied.

Preparation reports the number of unique originals verified. A playlist with five entries for one original still plays all five occurrences. Cancellation, a changed playlist or an expired library invalidates the pending replacement. If a newer saved queue arrives, stale progress must not overwrite it. Review the changed queue before explicitly adopting it or replacing it. Recheck the saved revision when acting on that choice.

The [shared presentation](../../apps/shared/PersonalPlaylists.swift) owns the editor visit and the ordered save operation. The [store](../../packages/LibraryStore/Sources/LibraryStore/ListeningCollections.swift) validates ownership and revisions. Both hosts use the original playback controller. A retained original is never substituted blindly when the server metadata changes.

### Reimporting the same recording

Replacing a removed device original with the same bytes updates the recording in its existing queue slots. The two copies of A in A, B, A may have different playback policies. Each keeps its own selection ID and policy. The saved position and selected occurrence survive closing and reopening the library. Device playback still requires a local original.

### Opening the selected copy

A device or downloaded song can change after selection. Both Apple resolvers keep the library’s verified byte count and digest through [descriptor open](BOUNDARY_REVIEW.md#checking-the-opened-original--c74). A same-size replacement fails preparation before it can deliver bytes. The app retains the queue. Restore or import the correct original before retrying. A stored digest alone never grants playback or download access.

### Saving the order you reviewed

New Plex transfers require separate provider approval. The public client keeps them off. These checks use the synthetic client. Existing authorized downloads remain available under their current library and profile.

Open a playlist from Library. On iPhone and iPad, **Download playlist** saves the complete order shown in detail. On [Mac](MACOS.md#reviewing-a-remote-playlist), open the list before choosing **Download Saved Copy**. If the list changes during the read, reopen it to review the new order. Two appearances of the same song keep separate positions. Retrying a saved copy uses its saved order, even after a server edit.

The [iOS checks](../../tests/LinuxAdapters/QueueLifetime/PlaylistKeep.swift) cover a failed write, cancellation during publication and a cleanup error after publication. If a saved copy appears, **Save a new snapshot** must make a second copy. An uncertain write withdraws the actions until the library reopens.

The [Store checks](../../packages/LibraryStore/Tests/LibraryStoreTests/DownloadedCollectionOccurrenceTests.swift) compare the selected part, path, version and measured length. A saved playlist can protect a compatible original already on disk. It cannot bring back a superseded file still held by a player. Removing a playlist leaves other matching playlists, albums and individual saves in place. If an older store already lists two retained originals for the same recording, saved playback can be blocked. Preserve both files for recovery until their ownership is clear.

### Interrupting a saved music check

While a slow original is being checked, try another song, a queue edit or [Cancel on Mac](MACOS.md#cancelling-a-saved-music-check). Only the accepted request can take over. A rejected tap leaves the first check running. On [iPhone and iPad](../../tests/LinuxAdapters/QueueLifetime/SavedValidation.swift), repeat with Pause after the new queue appears. The player should keep that selection ready to resume.

The [Store test](../../packages/LibraryStore/Tests/LibraryStoreTests/OriginalVerificationCancellationTests.swift) uses silent files. It checks for cancellation before reading, between 1 MiB chunks and before granting a playback lease. A read already in progress can finish. Other listeners keep their leases, and an interrupted check cannot mark a damaged file as verified. Inventory, enrollment and cleanup that must finish continue separately.

Touch both files in a saved A, B, A playlist. Start at the last A. The Store checks B before reading A in full, even when A looks unchanged. Change A while B is being read and verify that the queue stays intact. Also replay the [manual collection cases](../../packages/LibraryStore/Tests/LibraryStoreTests/ReceiverDeliveryLeaseTests.swift). Explicit manual ownership can still protect two versions of a track.

### Playing a saved playlist

A saved copy can include unavailable songs. Play uses the available occurrences in saved order. Tapping the second copy of a song starts there. On Mac the same rule applies to a selection of rows, even in a sorted table. If the set of available songs, their order or their originals change after display, review the refreshed list and choose again. A verified download never grants access to a different account.

The [Store](../../packages/LibraryStore/Sources/LibraryStore/LibraryStore.swift) checks membership and verifies the starting file before Play, Play Next or Add to Queue. Phone and Mac saved-playlist actions accept an identical reread. [CarPlay](CARPLAY.md#selection-and-failure-behaviour) also requires the current playlist read. On iPhone and iPad an explicit Downloads tap carries its original choice through deferred execution. A cancelled refresh settles without clearing a newer one.

The [live queue](../../packages/PlaybackKit/Sources/PlaybackKit/QueuePolicy.swift) keeps those local file identities in memory only. Each open must still obtain its own verified lease. Replacing a file with another valid original of the same length and part fails the old choice. Undo restores the earlier choice. A cold restore has no session identity and remains paused. It checks the retained edition, length and file integrity again before playback.

Use the [iOS command replay](../../tests/LinuxAdapters/QueueLifetime/Scenarios.swift) and [Mac open cases](../../apps/macos/Tests/PersonalIntegration/OriginalOpen.swift.fixture) with synthetic files. On device, repeat with two windows, cancel a refresh during removal, skip while the next original is being verified and try an offline launch with a protected profile. Confirm the old queue survives rejection and no stream request occurs.

## Storage review

The [Store](../../packages/LibraryStore/Sources/LibraryStore/RetainedAssetPool.swift) counts logical songs, distinct files and bytes that may be recoverable. Counts apply to the chosen scope. They are estimates, independent of actual filesystem allocation. Review device originals alone, or include those originals explicitly when reviewing a particular Plex library. No account is automatically included by another account.

The confirmation carries the reviewed store revision. Changing the scope, bindings, file or lease state invalidates the plan. Immediately before reuse the store checks complete managed bytes, representation and stable file identity, then rechecks the revision and active pins. An eligible plan commits all changed bindings in a single manifest update. Each song keeps its own logical identity and retention reasons. File collection follows the commit and waits for any remaining owners. Interrupted collection may leave extra bytes for recovery.

A confirmed change can upgrade the manifest to v2. Older builds cannot open that version. A review without an eligible change leaves the earlier format intact. Test on disposable synthetic libraries before any migration of real user data. Keep the older-build warning visible and verify current-version reopening after interruption.

The optional server media version distinguishes two editions even when the part key and length agree. Older records without it still decode. Preserve the selected version when binding the measured length. A fresh download may reuse only the selected stored version. The retained copy leads with the selected part and keeps alternatives in order, leaving the catalogue untouched. Legacy records resolve an earlier non-first choice only from unambiguous stored facts. After reopening, Downloads, playback and removal use that same choice. The old on-disk metadata order survives a retention edit. A catalogue row with a sparse or multipart first entry stays visible without promoting a different file into its place. A version ID alone proves neither file integrity nor ownership.

When a refreshed server row has the same ID and part but a different byte count, the measured local edition remains separately accessible. The refreshed row loses its saved badge. A stale delete confirmation cannot remove a replacement artifact. Ownership and byte equality never prove that a server edition is still current or that another profile may use the same file. Fresh Plex downloads remain gated.

## Portable evidence and remaining checks

The controller-facing catalog is immutable per device generation. Grouping, indexing and sorting run off the main actor. Repeated queue edits can reuse that projection. The [50,000-song launcher](../../tests/LinuxAdapters/LongDeviceDiscovery.swift) verifies that three real queue mutations change exclusions and that four consecutive results have 48 distinct picks. Separate release-mode probes cover 250,000 invented records. Hardware timing, first-load cost, energy and peak working set on supported devices remain open.

The [discovery review](DISCOVERY_REVIEW.md) captured a day-to-day selection bias and tested the corrected tie break and genre coverage. Keep both waves. Portable tests cover corrupt or absent files, duplicate ownership, interrupted writes, stale confirmation, immutable catalog snapshots, unavailable anchors, changed byte counts and offline mix selection. Native checks still include file protection, accessibility, actual cover presentation, queued changes during playback, native decoder behavior, multi-window updates and restored-session permission checks. The Windows and Android studies remain separate from this Apple checkout.
