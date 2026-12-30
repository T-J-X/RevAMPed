# RevAMPed for Mac

C06b through C06i continue the original [RevAMPedMacApp](../../apps/macos/Sources/App/RevAMPedMacApp.swift) scenes and the app-owned playback controller. The [Xcode project](../../apps/macos/RevAMPed.xcodeproj/project.pbxproj) assigns its synchronized Sources group to RevAMPedMac. The new [playback presentation values](../../apps/macos/Sources/App/MacPlaybackPresentation.swift) live in that group and in the portable MacListening target. No project, bundle, signing or deployment settings changed in this lane.

## What to try

| Entry point | Expected behavior |
| --- | --- |
| Search and Command Search | Open a result, then refresh the library so a different edition or part replaces that result. The older menu must never start the replacement. Check downloaded rows against the exact library and recording. |
| Saved playlist edits | Reorder two occurrences while an earlier selection is on screen. Try the old move, delete and undo actions. Neither a different duplicate nor a replacement playlist should change. Reopen the current playlist and edit it normally. |
| Settings → Connected Services | Plex connection, profile, retry and disconnection stay here. Offline listening explains the current restriction on new Plex downloads. Add Music Files opens the existing importer. The user explicitly selects On This Mac before importing owned DRM-free files. |
| Settings → Connected Services → Plex | Refresh a previously selected server or library. If it disappears, choose a replacement explicitly, even when the only remaining server uses an identical library number. |
| On This Mac → Add Music | Choose or drop up to 256 files at a time. Larger selections need separate imports. |
| Settings → Connected Services → Connection checks | Expand to read up to 64 steps held in memory, with the newest operation first. Refresh reads the same local journal. Clear requires confirmation and applies only to the reviewed snapshot. A change during review keeps the newer checks and asks for a fresh review. Closing the disclosure or changing profiles discards the view’s snapshot. |
| Listen → album | One album has a single spotlight. When personal picks lead, a direct album link keeps that album reachable. Opening the album remains possible when files are missing. Play available songs names the count and preserves album order and repeats. |
| Song actions → Create Song Mix | Open a preview from a library song, Command Search or Now Playing. Each pick explains its connection to the selected recording. Choose a song or the whole mix. Play Mix asks before replacing a queue. More offers Play Next, Add to Queue and Add to Playlist when available. |
| Search → Search Options | Try `artist:"Café Arcade" year:1990-2000` or `codec:flac`. Terms must match the same song. Available songs only on the device hides missing imports. Downloads only uses the verified person’s retained edition, even when an online replacement shares its key. |
| Command Search → Search Options | The same field matching, local filters and queue policy apply. Play Now, Play Next and Add to Queue use the actual result row. Dismissing the window or changing a filter retires pending menu actions. |
| Playlist search | Name searches accept plain terms or `title`. Within a playlist, filters keep occurrence identity and order. Saved and remote lists offer to reveal hidden selections. Remote removal requires every selected row to be visible. |
| Command Search | A partial device album requires confirmation. The model checks the current registry, ordered available songs and library session again before replacing the queue. The system Play Album intent still requires the full album. |
| Downloads | Manual acquisition, saved-copy capture and retry require the shared provider capability. The live implementation leaves that capability off. A verified person can still refresh, play or remove existing copies. Download-only queue entries cannot fall back to streaming. An injected client also needs an explicit test transfer. |
| Song actions → Remove Download | The library window asks before removing individual downloads. Repeated selections count once. Songs saved only by a playlist have no individual removal action. A playlist keeps its copy when the individual download is removed. A replacement file requires a new review. |
| Downloads → Artists | Browse ready originals by artist, including when no server is selected. Artist tiles use album covers already on this Mac or a fallback when missing. This is an album montage. The restored app has no dedicated artist portrait source. |
| Playlists → Personal playlists | With a verified Plex profile and music library, combine imports and that profile’s saved originals. Review the version 3 storage warning before creating the first list. Choose an occurrence to play, reorder or remove. Undo keeps repeated songs distinct. |
| Personal playlists → Resume saved queue | Reopen the prior queue paused. With no selection the button reads Open saved queue. If an original is unavailable, restore it or return to its library and refresh. |
| Now Playing → New Personal Playlist | Start a new personal list with the exact song playing in a personal queue, including an import. Save Queue as Playlist copies the entire order. |
| Playlists → On This Mac | Play the full playlist or choose visible occurrences. Play, Play Next and Add to Queue retain the saved-only policy. A changed playlist or pending filter invalidates the previous focused commands. Moving entries requires the full list. |
| Audio Details → Next track’s opening | Expand to measure the verified opening the player has already decoded. The readout shows duration, sample peak and RMS before EQ and volume. A silent opening and an unavailable measurement have different states. A new session, current queue occurrence or prepared head closes the disclosure. |
| Settings → Music Storage | Inspect counts for one selected library. Opt in separately to include imports with that library. Confirm before checking complete files and consolidating exact copies. The confirmation warns that older builds cannot open upgraded storage. The result shows actual file lengths removed. Available disk space depends on filesystem allocation and snapshots. |
| Settings → Appearance | Use artwork colors and Animate artwork backgrounds use the shared keys. The player freezes its decorative movement while paused or inactive. The EQ keeps its AppKit window backing with an opaque layer under Reduce Transparency. |
| Settings → Appearance → Song labels | Explicit content marks are on by default. Source quality and Audio codec are optional. Only known facts appear. Audio Details stays available with all three preferences off. |
| Settings → Playback | Private listening history remains off by default. App activation refreshes the active history once across all windows. A fresh read respects the same session, consent and retention policy. |
| Now Playing and Mini Player | Elapsed and total use measured tabular digits. The slider reflows independently of the transport. A stale drag cannot seek a different occurrence. Queue rows expose position, total and saved-only policy to VoiceOver. A keyboard delete reselects a neighbor only after the requested edit completes unchanged. |
| Now Playing → Lyrics | ⌥⌘J jumps to the current timed line without seeking or enabling automatic following. VoiceOver retains manual navigation. Reduce Motion removes animated following. |

Track identity checks use the shared original-matching API before queue admission and at the library’s playback lease. A refreshed title or rating can refer to the same original. A known change of part, path or byte count cannot silently substitute another recording.

## Equalizer and output changes

1. Open the Equalizer while playing a synthetic fixture. Shape the ten bands in Full, switch to Basic and move Bass, Midrange and Treble one at a time. Return to Full. Each active band in a zone moves by the same offset. The original slope, untouched bands, preamp and bypass state survive. If a band reaches a limit, the whole group stops. At low sample rates the unavailable bands retain their values.
2. Start an edit on output A. Switch to B and back, then finish the old edit or submit a delayed assignment. Neither action should change the new draft or stored assignments. Repeat with a preset change and a numeric field in focus. Test keyboard input and VoiceOver. With Increase Contrast, the enabled response curve is a solid primary stroke and the bypassed curve is dashed.
3. Open the native route picker over a named profile, then cancel. While the destination is unverified, the app falls back to the global default unless an explicit session draft is active. A cached device name cannot authorize a new assignment. Confirm a device, then test its saved settings. A cancelled inventory query alone must not interrupt a healthy output. Actual loss must pause audio.
4. Switch between System Default and an identified output while a live seek is pending. A late seek callback must not restart the old item. Explicit Play should retry the requested position. As a control, a confirmed change during steady playback should restore that playback once.
5. On iPhone and iPad, run the existing navigation test `testEqualizerFaderDragAndSliderFallback` with a synthetic library. Check Basic and Full at large accessibility sizes, compact width and right-to-left layout. Record the active mode, sample rate, input method and result without output identifiers.

6. On a synthetic 32,001 Hz input, set 16 kHz to +12 dB with the other bands and preamp flat. With Auto Headroom on, check the narrow peak near −1 dB. Repeat at 32,000 Hz. The top band should become unavailable and keep the saved gain. Record the actual processing rate if the device resamples the input.
7. Drag rapidly, bypass, resize and reopen the graph. Verify that only the final setting appears. Check the far ends of both axes and the highest and lowest displayed gains at compact widths, with an enlarged font and with Increase Contrast. Labels should drop out before overlapping. Check the spoken curve summary against the visible values.

The portable tests exercise the common settings, C processing, route coordinator and extracted controller behavior. Apple UI, HAL routing and acoustic results require separate evidence.

### Short clips and restarted selections

On a Mac with an authorized synthetic library, use an 8,191-frame 48 kHz clip. The scrubber midpoint should select about 85.3 ms. Check both labels, VoiceOver adjustments, keyboard steps and a drag while paused. Repeat after duration becomes unknown. The control should disable and announce the unavailable duration until a valid value returns.

While dragging, restart the same queue entry or let repeat select it again. Begin dragging the new selection and deliver the old slider’s final value and release. Only the new drag may commit a seek. Try a different entry, a temporary loss of seekability, and a keyboard adjustment after cancellation. The [playback boundary checks](BOUNDARY_REVIEW.md#remote-controls-and-tail-first-playback) cover phone and range-loader fixtures separately.

## Changing the queue without an output

When an output disappears, a paused item can stay attached. A scrub now detaches that item and saves the requested position. A queue change updates the selected occurrence, duration and position even while output is unavailable. Removing the final entry clears the stale error. Reconnection waits for Play. A late seek or end event from the retired item cannot start its replacement.

In the [Linux transport replay](../../tests/LinuxAdapters/TransportOrdering/Scenarios.swift), the C89 controller failed 56 of the expanded 694 Mac assertions. The revised [controller](../../packages/PlaybackKit/Sources/PlaybackKit/PlaybackController.swift) passed 694 Mac and 725 phone assertions with zero provider calls. These checks run the selected Swift decision paths with substitute output, source retirement and receiver state.

On an authorized Mac, play the second copy in A, B, A, then disconnect the selected output. Try Next, Previous, removing the playing copy, Undo and two successive scrubs. Check both windows and Now Playing. Reconnect without pressing Play, then press Play once. Verify the selected occurrence and first audible position, delivery of only one start, retired source cleanup and no stale completion. Repeat with no edits, with a pending seek and with an empty queue. Record route and device details separately from the portable replay.

## Navigation while a song is loading

With Repeat All off, press Next while the last occurrence is still loading. The [Mac commands](../../apps/macos/Sources/App/MacAppModel.swift) pause it without cancelling the pending source. Press Play and verify one load. With Repeat All on, Next advances to the first occurrence. For Previous, restore a saved position with Undo. A position above three seconds restarts the same song. At three seconds or less, Previous selects the preceding occurrence when one exists.

The [host checks](../../apps/macos/Tests/PersonalIntegration/HostScenarios.swift.fixture) exercise delayed loads and repeated songs in cloud. Verify the visible controls, keyboard and system media commands separately in the native app.

## Keeping Up Next after a failed save

When the Mac cannot write changes to On This Mac, it keeps the latest ordinary queue in memory. Returning to the same device library restores it paused and retries the write. Closing the app before a successful write can lose the changes. A different store, an invalid library or a changed recording cannot inherit this recovery.

[Six host tests](../../apps/macos/Tests/PersonalIntegration/DeviceQueue.swift.fixture) cover nine cases, including a delayed storage failure, a newer edit and removing the last song. With the same tests, four failed on the earlier model. All 26 host tests passed after the change. The Linux harness executes selected methods from the app with controlled storage and playback.

On a Mac with a disposable library, use a queue with the same song twice. Select the second occurrence, change position and switch profiles while the write is pending. Simulate a failed write. Check the selected occurrence, saved-only policy and position on return. Repeat after clearing the queue. Reopen the app after the retry succeeds and confirm that the change persisted.

## Playing a playlist on this Mac

A playlist under **On This Mac** can repeat a recording. Play uses every occurrence in its displayed playlist order. Play Selection and Add to Queue use the selected occurrences in that order. The [detail view](../../apps/macos/Sources/Views/MacDevicePlaylistViews.swift) carries the displayed playlist, library visit and selected entry IDs through the [queue decision](../../apps/macos/Sources/App/MacPlaybackPresentation.swift). The player checks them again before dispatch. A pending edit to this playlist asks you to retry. Saving a different playlist leaves Play available. A completed change affects subsequent choices and leaves already queued entries alone.

For native acceptance, open A, B, A in two windows. Leave a menu open on the second A. From the other window remove just that occurrence, move it to the front or delete the playlist. Try the old Play, Play Selection and Add to Queue actions. Check that the prior queue, current entry, position and playing state remain intact. Repeat while a save is pending and after switching away and back. With a different playlist saving, the original actions should still succeed. Review the feedback with VoiceOver and test Return, double-click and context menus. Verify availability changes separately by taking one original offline. The Linux replay exercises the handler and queue with a temporary library and synthetic audio. AppKit event delivery, rendered controls and physical output remain open.

## Selecting downloaded songs

From a song row, album, Search or Song Mix, try Play, Play Next and Add to Queue. The app retains the selected copy for each occurrence. A replacement under the same title and media part requires a fresh selection. A stale command must leave the current playback alone. Check both a change before Play and a replacement after a successful addition but before that occurrence opens.

The [portable controls](../../apps/macos/Tests/PersonalIntegration/DownloadedSongs.swift.fixture) exercise those twelve combinations with local synthetic originals. On a Mac, use the original controls, a slow file, a second window and VoiceOver. Check a newer Play, pause, cancellation and an interrupted local save. A save that may already have changed the library requires reopening it before selecting another saved copy. Repeat after Play, a list refresh, a queue save and a file open. A failed check must remove the old options for Play Next and Add to Queue. A delayed response from the old library must leave the reopened library alone.

### Cancelling a saved music check

When a saved song or playlist takes longer than 180 ms to check, Library, Mini Player and Now Playing offer **Cancel** beside “Checking saved music…”. An empty player shows “Preparing your queue” for a pending addition. The **Playback → Cancel Saved Music Check** command (⌥⌘.) is also available while the check is pending, including after Command Search closes. Cancelling withdraws that request. The current queue and playback continue. An earlier window’s Cancel cannot stop a later Play.

To test, start with an empty player and repeat while a song is playing. Hold a local file check, move the position, then let the current song end. Position changes should keep Cancel available. A new queue occurrence, including an automatic repeat, should retire it. The [portable Mac replay](../../apps/macos/Tests/PersonalIntegration/DownloadedSongs.swift.fixture) covers the model and extracted controls. Verify the shortcut with all player windows closed, VoiceOver focus, pointer stability, large text and reduced motion on a Mac. Withdrawal can precede the end of a file read.

Try **Play**, **Play Next** and **Play Later** from the [saved playlist controls](../../apps/macos/Tests/PersonalIntegration/SavedPlaylistChecks.swift.fixture). Choose a song in another window before the playlist check starts and again during the read. The second choice must win both times. Try an old row after removing it in a second window. The rejected tap must leave a valid check running. Cancel while the list refreshes. Dismissing the pending check should leave the existing player in place without a stale alert.

## Reviewing a remote playlist

Open a playlist from the gallery. With the synthetic download capability enabled, **Download Saved Copy** appears on a reviewed list. An editable list needs a confirmed server revision. A smart or read-only list needs a complete read. Saving uses the full Plex order, including repeats. Check the [shared rules](LIBRARY.md#saving-the-order-you-reviewed) with a song from another section on the same server.

For the native pass, open the list in two windows. Change one occurrence or its file while the first window is waiting. An old button must start no transfer. Repeat with an unchanged refresh and a revised note. Verify keyboard focus, VoiceOver and the updated message. The [synthetic model checks](../../apps/macos/Tests/MacDownloadedPlaylistFlowChecks.swift.fixture) leave the public download capability off.

## Personal playlists and queue ownership

The [personal playlist screen](../../apps/macos/Sources/Views/MacPersonalPlaylistsView.swift) uses the [shared playlist model](../../apps/shared/PersonalPlaylists.swift) and [Mac playback adapter](../../apps/macos/Sources/App/MacPersonalListening.swift). Playlists remain on this Mac. The verified person, selected library and current visit determine which originals the screen can show. Switching profiles or sources retires the view, pending confirmations and commands while allowing an accepted save to finish.

Before queue replacement, the app checks every selected recording. It requests a local playback lease for the matching original at playback. If one copy is missing or locked, the queue stays intact. It cannot substitute a stream. Ordinary Play Next and Add to Queue are unavailable while the queue belongs to personal playlists, including immediately after Remove All when Undo can still restore the previous order. Play Now can start an ordinary queue and preserves the departing personal queue’s position. An automatic teardown cannot erase an earlier ordinary save. A successful ordinary restore returns control to the person clearing or editing that queue.

Each library window owns its own Back route. Opening another window does not transfer a playlist editor. Open Here requires the other window’s draft to be saved or cancelled first. A failed picker read offers Retry without dropping selections. Each tap adds a new occurrence, even for consecutive copies of the same song. Search runs again when a preflight ends.

The [catalogue policy](../../apps/macos/Sources/App/MacServicePolicy.swift) can use a sole source on a first visit. Losing a previously selected source instead clears that presentation and waits for an explicit choice in Connected Services. An ordinary streaming queue waits for the matching server and library. Previously saved originals remain subject to the current person and exact edition checks.

## Personal picks and song mixes

The [daily selection](../../apps/macos/Sources/App/MacDailyListening.swift) uses favourites, ratings and eligible opt-in listening history in the current library. When those signals yield no songs, it tries the current song and then entries in authored playlists. A disliked song or a recent play with no useful metadata cannot suppress those fallbacks. Picks omit songs already in the queue. An empty result has no recommendation label.

The [Song Mix preview](../../apps/macos/Sources/Views/MacSongMixView.swift) stays anchored to the selected recording. It ranks locally, uses cached artwork and keeps a saved-only selection within verified saved music. It cannot fill an empty mix with unrelated favourites. The app checks the selection, current library, queue and ranking again before admitting a new action. The Now Playing route also checks the exact queue occurrence. A change to the source requires a fresh selection.

## Search isolation

The [Mac search adapter](../../apps/macos/Sources/App/MacMusicSearch.swift) scans only the selected registry, selected server and section, or authorized saved inventory. It passes the inspected device format to the shared search code. A missing title may display a filename for browsing. The fallback is excluded from search. Playlist, artwork and queue actions still use the original occurrence identities. Queries stay in the window and are absent from receipts.

Search Options can narrow the result list to files on this Mac. With no server selected, verified retained music stays in saved-only mode. A row must still pass current source and original checks at queue admission and acquire a playback lease when opened. No search result grants access.

An accepted Play command can finish after Command Search dismisses itself. A dismissed menu cannot admit a new command. The deferred action rechecks its catalogue, saved original and playlist identity before dispatch. A single LibraryStore actor turn gathers current retained originals and saved playlists so refreshed editions and their source labels stay in sync.

## Review follow-up

The [C18 review and C18b replay](MACOS_REVIEW.md) covered waves 8 and 10. The independent Linux replay cleared M1–M5. C06e addresses M1–M5 in the production search, selection and curation adapters. Saved artist results use the retained catalogue. The Listen spotlight, album card and detail use the active policy regardless of whether a readiness badge appears. Local playlist commands carry a revocable occurrence selection, and the LibraryStore actor compares the current snapshot and applies the edit in one turn. Equal artist names use a stable media identity tie-breaker. Native interaction gates remain open.

C06g addresses the two further findings from that replay. For M6, [MacRetainedMusic](../../apps/macos/Sources/App/MacMusicStorage.swift) keeps original metadata for display and a matching copy with the verified byte count. Search, album planning, playlist commands, saved badges, deferred playback and offline discovery use that measured edition. A title change can still match the same original. A conflicting size cannot claim it. The Store checks the file again for playback.

For conditional M7, the [device projection](../../packages/RevAMPedDomain/Sources/RevAMPedDomain/DeviceMusicProjection.swift) now builds off the UI actor. Superseded imports and refreshes cannot publish an earlier result. Search, [device playlists](../../apps/macos/Sources/App/MacDeviceCollectionModel.swift), album actions and playback use the same registered songs. An older title on the same recording ID no longer authorizes an action. Discovery reuses the projection’s immutable catalogue and supplies fresh preferences, history and queue exclusions for each request. Reproducing the old timing in a native window and independently replaying these corrections remain open.

The removal confirmation captures the selected per-song download reason and artifact for the active listener. It checks the selection and current library again before dispatch. LibraryStore compares the reviewed files and reasons before removing any. Each individual removal uses the Store’s exact artifact comparison. A multi-song removal involves separate commits and could partially complete on an I/O failure. The app rereads the current inventory after a failed attempt.

The [storage adapter](../../apps/macos/Sources/App/MacMusicStorage.swift) binds the ticket to the library, profile or registry, store and Settings pane. Changing tabs or closing Settings retires it. The store validates its own revision and file leases. Checking counts creates no registry and sends no request. Consolidation changes managed storage only after explicit confirmation and never changes the external source file. This implementation work did not migrate any existing installation.

## C06i cloud checks

The C18d and C12b follow-up used Swift 6.4.4 on Linux with synthetic metadata, generated silence and temporary libraries. The checks compiled the current Mac sources listed below with complete strict concurrency and warnings as errors, reusing existing portable package objects. These runs overlap in coverage.

| Check | Result | What ran |
| --- | --- | --- |
| MacListeningTests and MacPrivateListeningTests | 64 passed in two suites | Seven production adapters, including first selection, missing sources and parked ordinary queues |
| [MacPersonalJourney](../../apps/macos/Tests/PersonalIntegration/MacPersonalJourney.swift) | 17 passed in one suite | Shared playlist model, Mac adapter, LibraryStore and PlaybackQueue, including a 15 ms advance before restoring the same session and the final position on switching queues |
| [Host decision replay](../../apps/macos/Tests/PersonalIntegration/replay_controls.py) | 11 passed in one suite | Selected production method bodies and Back action, with controlled catalogue and playback stand-ins. Covers ordinary clears after an account or device restore, cross-window ownership, locked rows, append eligibility, search readiness, late server responses and stale queue commands |
| Mac source verifier | 51 source checks passed | 66 Mac source files plus the shared playlist source parsed in Swift 6 debug and release checks. Seven native fixtures parsed separately in debug. |

To repeat the host replay, use an existing Linux SwiftPM debug build with matching package modules and object files. Pass the SwiftPM scratch root containing the debug directory. The script creates and removes its own temporary test directory. Keep logs outside the checkout.

~~~sh
python3 -B apps/macos/Tests/PersonalIntegration/replay_controls.py \
  --portable "$portable_build" --scratch "$private_scratch"
~~~

The [host fixture](../../apps/macos/Tests/PersonalIntegration/HostScenarios.swift.fixture) takes the Back button body and named Swift declarations directly from the current app files. Missing or ambiguous declarations fail assembly. The filter check exercises a changed task key and reruns the method explicitly. Only a native test can show the actual SwiftUI task restart, window routing or keyboard and VoiceOver focus. No Apple SDK build, service connection or playback hardware was available in this run.

## Earlier cloud evidence

The following receipts belong to earlier test waves and are retained outside this source checkout.

The wave 11 receipt records 62 passing Swift Testing cases in two suites, 51 source wiring checks, 63 Mac sources parsed in DEBUG and release configurations, and four native fixtures parsed only. Linux Swift 6.4.4 incrementally rebuilt changed dependencies from frozen snapshot 57 in the prior Mac scratch tree, reusing the Swift Crypto cache. The sole change to that snapshot’s manifest was the addition of MacDeviceCollectionModel to MacListening. The result matched the root manifest at verification. Three further runs each passed 62 cases. A separate Swift 6 build of the seven production sources and both suites with complete strict concurrency and warnings as errors also passed all 62.

The tests generated an 8,864-byte silent WAVE file in temporary storage. They checked an undeclared size, a renamed song declaring the measured size, an 8,866-byte mismatch, a same-size replacement under the same recording key, and continued playlist ownership after individual removal. A separate test held the real device playlist model at its second read. The earlier row was rejected while that read was pending. The new row could be added twice in order. These tests ran without Plex access or Apple frameworks.

The wave 10 receipt records 54 passing Swift Testing cases in two suites, 44 source wiring checks, 63 Mac sources parsed in DEBUG and release configurations, and three native fixtures parsed only. Linux Swift 6.4.4 used a clean build for shared snapshot 53 with the new track metadata layout. It then rebuilt changed modules incrementally for snapshot 54. A separate build of the six production adapters and both suites in Swift 6 with complete strict concurrency and warnings as errors also passed all 54 cases. Swift Testing supplies these suites. The run did not depend on XCTest discovery.

New cases exercise the full 30-day listening cutoff, fallback ranking, exact mix anchors, excluded queued songs, stale originals, source labels, saved inventory refresh and Command Search dismissal. The tests run the production value adapters and isolated storage. The source checks and fixture parsing do not test native window behavior.

The wave 9 receipt records 46 passing tests across two suites, 37 source wiring checks, 61 Mac sources parsed in DEBUG and release configurations and three native fixtures parsed only. Linux Swift 6.4.4 used a new scratch build of shared snapshot 52, the manifest extended for MacMusicStorage and incremental Mac changes. The generated Swift Testing runner and a separate Swift 6 complete strict-concurrency build of all six production adapters and both suites passed. With indexing disabled, SwiftPM skipped XCTest discovery. The verifier counted the 46 Swift Testing methods against the runner result.

The regressions cover 16 artist refreshes, 10,000 playlist occurrences, a real temporary playlist journal, lookup and ordering through saved-only policy changes, stale measurement results, silent levels, and a storage upgrade using generated digital silence. In that isolated test, three scoped matching originals kept their logical identities while the store removed two duplicate files. A separate account’s file and the original input remained unchanged after reopening. This does not qualify macOS storage migration or the audio route.

The wave 8 receipt records an incremental SwiftPM rebuild in the isolated scratch tree, 36 passing tests across two suites, 30 source wiring checks, all 59 Swift sources parsed in both configurations and three native fixtures parsed. The Mac tests run all 24 shared [synthetic search vectors](../../contracts/search-v1.json). A separate strict Swift 6 build and run of the five adapters and both suites also passed all 36. The earlier receipts are unchanged.

Two Linux probes checked smaller pieces of the app in isolation. The extracted catalog code passed the new search test from the [intent fixture](../../apps/macos/Tests/MacMusicIntentChecks.swift.fixture). Extracted Command Search and model methods exercised duplicate rows, switching between online and saved editions, and a lock transition using stand-ins for the surrounding window and model. Neither probe exercised App Intents registration, SwiftUI, an actual store or playback. The full native fixtures remain unrun.

The wave 6 receipt records 58 Swift source files parsed in DEBUG and release configurations, two native fixtures parsed, 22 textual wiring checks and 26 passing Swift Testing cases across two portable suites on Linux. The wave 7 receipt adds the Connected Services review, with 24 wiring checks and 28 passing cases in those suites. Wave 6 used a clean scratch build. Wave 7 rebuilt the MacListeningTests target and ran its fresh test library through the Swift Testing runner. Both waves also passed a separate compile and run of the four Mac adapters and both suites in Swift 6 with complete strict concurrency and warnings as errors. The earlier [wave 5 results](../../apps/macos/Tests/CloudVerification.md) and historical Home-profile failures remain separate.

An isolated test of the extracted connection-review methods used the real PlexKit client with a transport and credential store that trap on access. It exercised the empty journal, wrong Settings category, changed profile, a confirmed clear and a stale clear. Synthetic observations also checked a truncated operation, step order and recovery guidance. This probe did not load the whole app model or a window.

The clean SwiftPM scratch build supersedes intermediate runs made while source membership and shared APIs were changing. An old test binary failed the freshness check. Mixed object files also failed to link, and a cached module lacked the new original-matching API. Those runs provide no passing evidence. The verifier records source and binary digests separately. Its freshness check compares modification times. It never launches the application or writes a listener’s history to the receipt.

[MacListeningTests](../../apps/macos/Tests/Portable/MacListeningTests.swift) uses synthetic metadata and measured-size inputs. Layout cases include a 125-minute duration, doubled label widths, narrow timelines and reflected coordinates. [MacPrivateListeningTests](../../apps/macos/Tests/Portable/MacPrivateListeningTests.swift) uses isolated, temporary LibraryStore directories. No account, provider request, personal library, real recording or GUI session was used.

To repeat with the prepared cloud Swift toolchain and cached dependencies, use a fresh scratch directory from the repository root. The verifier refuses to overwrite an existing receipt.

~~~sh
export TMPDIR="$(mktemp -d)"
swift test --scratch-path "$TMPDIR/build" --disable-automatic-resolution \
  --disable-index-store -j 2 --filter 'MacListeningTests|MacPrivateListeningTests'
mac_test_bin="$(swift build --scratch-path "$TMPDIR/build" --show-bin-path)"
python3 apps/macos/Tests/verify-cloud.py --wave 12 \
  --bin-path "$mac_test_bin" --receipt "$TMPDIR/mac-wave-12.json"
~~~

## Native gates remain open

1. Build Provisional27 and Release27_2 with a suitable Apple SDK. Swift parsing alone cannot verify SwiftUI or AppKit types, linkage, actual pixels or focus behavior.
2. Launch the app with Settings closed, already open and reopened. Verify the empty-library action, profile lock, cancelled authorization, dormant disconnection and local playback. Prepare an isolated native driver before running the guarded [Home](../../apps/macos/Tests/MacHomeProfileLockChecks.swift.fixture) and [saved-playlist](../../apps/macos/Tests/MacDownloadedPlaylistFlowChecks.swift.fixture) fixtures. This checkout parses those sources on Linux. The Mac scheme does not execute them. The denied case includes a repeated saved original and one missing song.
3. At 640 × 560 and a wide window, keep Output open while resizing. Check translated labels, right-to-left reading order, keyboard traversal, slider dragging through a track change and the 125-minute Mini Player. Inspect title-bar continuity on active and inactive EQ windows with contrast, reduced transparency and both appearances.
4. Verify VoiceOver positions before and after reordering, keyboard deletion, lyric-cue focus and hidden or inactive animation behavior. Exercise missing files, offline relaunch, queue restoration, gapless transitions, media keys and real output routing with authorized fixtures. A cold protected-library launch still requires a verified person.
5. Inspect connection checks in light, dark and increased-contrast appearances. Check keyboard and VoiceOver access to nested disclosures, a truncated operation, an interrupted clear, a profile switch and close/reopen. Verify that IDs, addresses, credentials and listening data never appear in that UI. The journal has no export or network action.
6. Test Search and Command Search side by side on macOS. Change filters during typing, switch libraries with a context menu open, test keyboard submission and VoiceOver, and compare a same-key saved edition with a replacement. Check hidden selections, repeated playlist positions, offline relaunch, and the lease failure when a saved file disappears. Qualify the actual App Intents search entry and time large-catalog typing on target hardware.
7. Repeat C18 in the actual library window. Open a menu and remove readiness elsewhere, then try Play, Play Next and Add to Queue through ordinary controls, VoiceOver and keyboard. Check matching artist names, offline covers, narrow Downloads picker, playlist filtering, Delete and focus after dismissal.
8. In an isolated native test library, test storage confirmation, active file leases, cancellation, scope changes, stale manifests, failed verification, reopening and the older-build warning. Review the denied and storage branches in the saved-playlist fixture. No installed user library should be upgraded during qualification.
9. Inspect Audio Details with no prepared track, a verified opening, a silent opening and rapid queue changes. Confirm that stale results disappear and no extra playback request starts. Verify that scrolling stays accessible and text remains visible at 640 × 560. The readout provides no evidence of gaplessness, overlap, actual speaker output or sample-accurate hardware transitions.
10. Check label defaults, all combinations, long localized values and missing facts on real rows. Open Song Mix from the library, Command Search and Now Playing. Verify cached covers, keyboard and VoiceOver actions, replacement confirmation, playlist addition and empty mixes. Dismiss Command Search during an accepted Play and verify it plays exactly once. Remove a saved file, change the current occurrence or switch profiles while reviewing a mix and verify the old selection cannot play.
11. Check M6 with a saved file missing a declared size. Try matching and mismatched lengths after a title change with no selected server, then with a server selected. Compare badge, availability, focused command count, offline queue policy, source label and actual playback. Leave a confirmation open through replacement, profile change and playlist ownership change. Verify the new copy survives.
12. Check M7 through the [device collection fixture](../../apps/macos/Tests/MacDeviceCollectionChecks.swift.fixture), live library and playlist rows, Command Search and App Intents. Refresh a registry while an earlier row is focused. Exercise duplicate occurrences, unavailable songs, interrupted imports and a source switch during discovery. Measure large-library responsiveness on target hardware.
13. In two native library windows, start a rename in one and press Back in the other. Verify the draft, filter and focus survive. Check a failed picker read, Retry, two identical selections and focus after removing the first. Change the query while playback is preparing and confirm it refreshes automatically.
14. In a disposable library, decline the first upgrade, then explicitly approve it. Exercise a saved original followed by an import. Verify artwork, labels, New Personal Playlist, queue copy, a missing original, a paused restore with no selection and the last playhead after leaving. Check menu, keyboard and system transport commands across queue edits and Undo. Clear the sole row after each kind of ordinary restore and relaunch.
15. With controlled responses, remove server A during refresh. Delay A’s final response while choosing B with the same section number. Verify stale controls and old rows disappear, the first Add to Queue can play, and returning to A honours its stored queue if still current. Try 256 and 257 synthetic imports with both Add Music and drag and drop.

App-wide refresh follows Apple’s [application activation callback](https://developer.apple.com/documentation/appkit/nsapplicationdelegate/applicationdidbecomeactive%28_%3A%29). Adaptive presentation uses native [Layout](https://developer.apple.com/documentation/swiftui/layout) and [ViewThatFits](https://developer.apple.com/documentation/swiftui/viewthatfits). Timed navigation uses [AccessibilityFocusState](https://developer.apple.com/documentation/swiftui/accessibilityfocusstate) and [ScrollViewProxy](https://developer.apple.com/documentation/swiftui/scrollviewproxy).
