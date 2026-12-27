# macOS independent review · C18

**26 December 2026 · C06d · Hold for corrections.** Five findings affect saved music, playlist controls and predictable browsing. The existing wave 08 receipt from the earlier cloud checkpoint remains valid for its original scope. The Mac implementation owner should add regressions for M1–M5, then use a fresh candidate for independent replay. No app code, shared contracts or previous evidence changed in this review.

## Results

The review used synthetic metadata on Linux x86_64 with Swift 6.4.4. All three wave 08 digests matched for complete inputs, adapters with tests, and shared contracts. The five Mac adapters were compiled anew with Swift 6, complete concurrency checks and warnings treated as errors. The shared modules came from the existing cloud build. The Swift parser accepted all 59 app files. Apple SDK type checking and execution remain open.

| Evidence | Result | Scope |
|---|---|---|
| Existing portable tests | 36 passed in 2 suites | Includes all 24 shared search vectors |
| New tests of production adapters | 6 passed, 2 failed | M1 and M5 produced five failed expectations |
| New tests of extracted branches | 1 passed, 3 failed | M2, M3 and M4 produced five failed expectations |

The last group ran verbatim model methods and selected view expressions with in-memory state, a queue capture and synthetic dependencies. It exercised decisions before dispatch. It cannot establish that SwiftUI rendered a control or that an action reached a server, file or speaker. No sign-in, media access, service request or deletion took place.

## Reproductions and corrections

Paths start at [apps/macos/Sources](../../apps/macos/Sources). Gate IDs refer to [acceptance](../ACCEPTANCE.md) and [features](../FEATURES_AND_OPTIONS.md). M1–M3 share a fixture. A verified person has one ready saved original with album and artist IDs, no selected server or library and no live tracks. The model’s search request correctly forces saved-only playback.

### M1 · Artists is empty for saved music · L01, L02

Open Artists with a blank search, then filter by the saved song’s artist. Each request returned one song, one visible album, zero visible artists and zero artists available to open. [MacMusicSearch.swift](../../apps/macos/Sources/App/MacMusicSearch.swift#L198) 198–205 and 247–267 group artists only from live tracks. [MacLibraryView.swift](../../apps/macos/Sources/Views/MacLibraryView.swift#L415) 415–416 and 713–715 need both artist arrays.

Group the validated retained songs separately. For saved-only requests, derive the displayed artists and their routed details from that same collection. Check an artist with both saved and missing songs, an unrelated person and a change of saved session.

### M2 · Listen and Albums disagree with album detail · A05, O01

On the same saved album, the Listen spotlight and ordinary album tile produced a disabled playback plan. Open Album and the Downloads tile both produced an enabled saved-only plan. [MacBrowseDestinations.swift](../../apps/macos/Sources/Views/MacBrowseDestinations.swift#L176) 176 requests automatic playback. [MacCollectionViews.swift](../../apps/macos/Sources/Views/MacCollectionViews.swift#L377) 377 infers policy from the readiness badge. [MacAppModel.swift](../../apps/macos/Sources/App/MacAppModel.swift#L486) 486–501 has no automatic source in this state.

Pass the inherited playback policy to the spotlight and album menu. Keep the badge purely visual. Recheck Play, Play Next and Add to Queue from all four surfaces. Removing readiness before dispatch must leave the queue unchanged.

### M3 · Local playlist actions lose saved-only policy · A05, O01, FE12

Add the saved song twice to a local playlist. Header Play and the row primary action use the same track-array overload. Focused Play Next uses the default selection policy. Each tested path admitted two distinct automatic entries. Passing the inherited policy produced two saved-only entries. [MacPlaylistEditorView.swift](../../apps/macos/Sources/Views/MacPlaylistEditorView.swift#L861) 861, 1076 and 1099 feed [MacAppModel.swift](../../apps/macos/Sources/App/MacAppModel.swift#L1597) 1597–1613 and [MacCollectionViews.swift](../../apps/macos/Sources/Views/MacCollectionViews.swift#L15) 15–28. The resolver permits a remote request for automatic entries if a saved lease is absent. No remote request was executed.

Use one policy-aware selection for header, primary, keyboard and menu commands. Carry the captured presentation and current search admission. Verify that both occurrences retain their own queue IDs and saved-only policy, including after filtering. Test loss of a saved copy between rendering and dispatch.

### M4 · Remove remains enabled during playlist filtering · P04, FE12

Select two of 10,000 repeated occurrences, then enter a filter that matches none. Before the asynchronous match completed, zero rows were visible while two selected tracks remained and the extracted Remove predicate returned true. Both selections cleared on completion. [MacPlaylistEditorView.swift](../../apps/macos/Sources/Views/MacPlaylistEditorView.swift#L1027) 1027–1038, 1078, 1099, 1117–1125 and 1146–1150 admit the old selection until the completion callback. Native input timing and actual deletion remain untested.

Suspend removal, Delete and focused playback for pending filters. At dispatch, check the current list and visible occurrence IDs again. Retest with a delayed result, rapid replacement query, list dismissal and two identical recordings with different occurrence IDs.

### M5 · Same-name artists move after refresh · L03

Use eight different artist IDs with identical displayed names and rebuild the same ordered input across 16 fresh scopes. Five independent repeats yielded 3, 3, 2, 2 and 3 distinct artist orders respectively. All eight identities survived each rebuild. [MacMusicSearch.swift](../../apps/macos/Sources/App/MacMusicSearch.swift#L10) 10–13 sorts dictionary groups by localized name alone.

Break equal-name comparisons with the stable media identity, following [MacAlbum](../../apps/macos/Sources/App/MacPlaybackPresentation.swift#L35). Assert identical ordered IDs after refresh, reversed inputs and saved-only browsing.

## Controls that held

- Filtering 513 ordered playlist rows retained all 257 matching occurrences. Each got a distinct queue ID and the spoken positions followed reordering and removal.
- A three-song album with one ready original admitted only that original. Missing device records stayed out of available-only results. Removed and foreign records were excluded. Old actions expired across query changes, dismissal, profile changes, replaced registry sessions and changed saved sessions.
- The ten connection stages preserved pending disconnection and failure priority. Source inspection traced the library invitation and source menu through the Connected Services link to Settings. Plex connection, server selection, profile management and disconnection belong to that scene.
- Timeline geometry fit 81 synthetic widths from 160 to 560 points with enlarged labels and no overlap. Source includes labeled transports, reduced-motion handling and an opaque background fallback. Artist tiles currently draw abstract placeholders, and the Downloads picker offers Albums, Songs and Playlists. The requested artist artwork and dedicated Downloads artist route remain open.

## Native qualification and receipt

Launch [RevAMPedMacApp](../../apps/macos/Sources/App/RevAMPedMacApp.swift) through its Xcode schemes when a suitable cloud Apple SDK is available. Exercise the main library, Command Search, local playlist editor, Settings and Mini Player together. Repeat the five journeys with keyboard and VoiceOver, switch source with a menu open, inspect light, dark and increased-contrast appearances at 640 × 560 and wide sizes, then check reduced motion and transparency. The [Mac gate list](MACOS.md#native-gates-remain-open) also requires the guarded profile, saved-playlist and App Intent fixtures, offline relaunch, actual output and audio checks. All of these remain open.

The private scratch receipt is `C18.json` with SHA-256 `ec13bbe442ca400c0209d824e43287b4d69d632b6f79adb07f5f14fff5fac69d`. It records input and probe digests, counts, outcomes and native exclusions. It contains no queries, listener identifiers or listening data. In the isolated review directory, `bash build full` replays the baseline, `bash build probe` runs the direct tests, and `python3 model.py` followed by `bash model-build model` runs the extracted branches. The latter two test runs return failure on C06d. The receipt uses the completed baseline, second direct run and fourth extracted run. The first extracted harness required a missing import and a binding stand-in before it compiled. Earlier iterations remain separate.

## C18b · C06f independent replay · 26 December 2026

**M1–M5 cleared in the Linux replay. Hold for M6 and review M7.** The wave 10 receipt from the earlier cloud checkpoint matched the requested SHA-256 `9dd738dc940c631a221acc557841900e663b8c239c616f3d01a679c9cc5d96d5`. All three input digests matched when paired with the frozen 54 manifest. The current root manifest added separate PCM transport work. Its Mac target declarations matched frozen 54, including MacMusicStorage. Both manifest hashes are in the new receipt. The preceding C18 findings and receipt remain unchanged.

| Check | Independent result |
|---|---|
| Swift 6.4.4, Linux x86_64 | Recompiled frozen 54 PrismCore and RevAMPedDomain, then six production Mac adapters. Reused matching LibraryStore, PlexKit and Swift Crypto objects. Swift 6 builds used complete concurrency checking and warnings as errors. |
| Existing suite | 54/54 passed, including 24 shared search vectors |
| Direct adapter replay | 8/8 passed |
| Extracted model and view decisions | 10/12 passed. Seven failed expectations across M6 and M7. Three further repetitions of the 20 independent cases gave the same results. |
| Source checks | 44/44 passed. All 63 app files parsed in DEBUG and release configurations. Three native fixtures parsed only. |

The extracted harness used the production queue admission and deferred checks, focused actions, playlist filtering and Song Mix validation with in-memory state. It captured queue requests before the audio engine. Temporary LibraryStore instances operated on synthetic metadata and generated digital silence.

### M6 · A conflicting byte count still appears saved · A05, O01, O02

1. Import a generated 8,864-byte silent WAVE file as an original with no declared part size. Keep its media ID, part ID and path unchanged.
2. A refreshed title declaring 8,864 bytes still receives a playback lease. Change only that declared length to 8,866 bytes and save the refreshed item in a local playlist. Read the playlist back from the store.
3. With no server selected, the saved badge remained true. Header Play was available, the keyboard target counted one song, and the row primary action admitted a saved-only command. After selecting the server, search also marked the conflicting item downloaded. The label correctly used the source format and the [store](../../packages/LibraryStore/Sources/LibraryStore/LibraryStore.swift#L231) correctly declined a matching lease.

[MacAppModel.swift](../../apps/macos/Sources/App/MacAppModel.swift#L215) 215–221 and 511–515 project the retained file to its track. That drops its measured byte count. The label lookup at 602–606 keeps it. [MacQueueSelection](../../apps/macos/Sources/App/MacPlaybackPresentation.swift#L78) compares tracks without measured lengths. In [PlaybackController](../../packages/PlaybackKit/Sources/PlaybackKit/PlaybackController.swift#L194) the queue replacement precedes source lookup. The model mismatch could therefore interrupt listening. No actual queue replacement or output was observed.

Use the retained file’s measured length for the shared original comparison in search, badges, album planning, initial and deferred queue checks. Preserve the displayed saved metadata. Recheck a missing declared length, an exact length after a title change, a conflicting length, and a saved-only command after dismissal. Conflicts should leave the current queue alone.

### M7 · Device row and player disagree on stale metadata · A05, L02

**Conditional model finding.** Two valid synthetic device records used one recording ID and artifact with different titles. Present the earlier row while the registry and catalog hold the later projection. The current row remained playable. The earlier row passed both admission and deferred dispatch. The [player’s exact comparison](../../apps/macos/Sources/App/MacAppModel.swift#L3174) would reject it. The current [canPlay check](../../apps/macos/Sources/App/MacAppModel.swift#L517) checks availability by ID alone.

Require equality with the current registered track when admitting a device command, as the player and label lookup do. Test an older row while [device playlists](../../apps/macos/Sources/Views/MacDevicePlaylistViews.swift#L284) refresh, then play the new row. Whether a listener can encounter this mismatch during native refresh is open. Ordinary same-byte reimport [preserves existing metadata](../../packages/LibraryStore/Sources/LibraryStore/LocalMusicImport.swift#L120).

### Verified controls and remaining gates

- Saved artists and detail routes agreed. Listen, Albums and album detail produced playable saved-only plans. Same-name artists kept a single order across 16 fresh scopes with forward and reversed inputs.
- Header, row, focused Play, Play Next and Add to Queue preserved repeated occurrences and saved-only policy. The 10,000-entry pending filter synchronously disabled Remove and retired old focused commands. A previously admitted command could finish after dismissal. A changed playlist, profile, device session or missing original rejected the old dispatch.
- A saved Song Mix excluded the anchor, queued song, different section and different person. Changed queue contents or a replaced Now Playing occurrence invalidated confirmation. Eight label preference combinations passed on inspected device facts. Replaced editions stopped using the older file’s codec.
- In Settings, active playback blocked optimization, reopening invalidated confirmation, and including imports required a separate review. Cancellation before work left counts unchanged. The selected section kept four songs using one file after verification. Copies in the other section and account stayed separate.

Run the [native Mac gates](MACOS.md#native-gates-remain-open) on a supported cloud Apple environment. The library, Command Search, Settings and Now Playing entry points were inspected in source. Actual focus routing, text-field shortcuts, keyboard input, VoiceOver, sheet dismissal, rendering, concurrent playback, native migration and output remain open.

The private receipt is `C18b.json` with SHA-256 `83f420891fa9fec13b1574eaaf9cda91d9cc83fafc5839a6b5df662ee7b85904`. Replay in that isolated directory with `bash build domain`, `bash build full`, `bash build probe`, `python3 model.py` and `bash build model`. The model run returns failure for M6 and M7. The receipt uses the second compilation and fifth model run. An early compiler invocation saw two spellings of the module cache path. A separate fixture initially exceeded the decoder’s 4,096-frame evidence bound. Both harness issues were corrected before counting results.

## C18c · Independent replay of C06g · 26 December 2026

**M1–M7 passed in the Linux replay. Native Mac qualification remains open.** The wave 11 receipt from the earlier cloud checkpoint matched SHA-256 `3413ca181d2857af0ae2ddaf2ec12349ca90818829780653cf6c274f1de2c3dd`. The complete input, adapter and shared contract digests matched frozen 57 with the Mac target including `MacDeviceCollectionModel`. The earlier failed runs above remain evidence for their respective candidates.

| Check | Independent result |
|---|---|
| Portable suite | 62/62 passed in two suites, including 24 shared search vectors |
| Direct adapter cases | 8/8 passed |
| Extracted model and view decisions | 19/19 passed, including all 12 C18b cases and seven additional cases |
| Repeatability | All 27 independent cases passed on each of three further runs |
| Source checks | 51/51 passed. All 63 app sources parsed in DEBUG and release. Four native fixtures parsed only. |

Swift 6.4.4 on Linux x86_64 rebuilt PrismCore, RevAMPedDomain and seven Mac adapters, reusing matching LibraryStore, PlexKit and Swift Crypto objects. Swift compilation used complete concurrency checks and warnings as errors. Tests used synthetic metadata and generated digital silence in isolated stores. The harness captured queue decisions before the player and ran the production [removal method](../../apps/macos/Sources/App/MacAppModel.swift#L2978), [operation lifecycle](../../apps/macos/Sources/App/MacAppModel.swift#L2557) and [inventory refresh](../../apps/macos/Sources/App/MacAppModel.swift#L2816) as extracted Swift code. Service recovery and artwork were inactive.

### Saved playback and device selection

- M1–M5 still passed for saved artists, album actions, repeated playlist occurrences, the pending 10,000-row filter and stable artist order.
- M6 now agrees with the actual file lease. A renamed song identifying the measured 8,864 bytes remained playable. An 8,866-byte declaration against that original lost its saved badge, saved search membership, playlist header action, focused count and primary action. The original metadata still carried no declared size.
- M7 rejected the old title before dispatch. A current selection could survive closing search. Rebuilding the same [device registry](../../packages/RevAMPedDomain/Sources/RevAMPedDomain/DeviceMusicProjection.swift#L21) with identical rows invalidated the earlier deferred action. Duplicate registry IDs failed during preparation. The real [device playlist model](../../apps/macos/Sources/App/MacDeviceCollectionModel.swift#L146) moved, removed and restored individual occurrences of a tripled recording. Reopening the library rejected changes from its previous session.

### Removing individual downloads

The [playlist context menu](../../apps/macos/Sources/Views/MacPlaylistEditorView.swift#L1115) and [library confirmation](../../apps/macos/Sources/Views/MacLibraryView.swift#L146) were traced in source. The following checks ran at the model and [store boundary](../../apps/macos/Sources/App/MacMusicStorage.swift#L130).

1. Select A, B, A in a saved playlist. Three occurrences produced two individual download reasons. A changed filter, dismissed search, edited playlist, switched listener, replaced presentation or wrong confirmation stopped the operation. A mixed selection counted only eligible individual copies. Playlist-only songs, missing songs and conflicting editions contributed zero.
2. After reviewing A and B, remove B independently or replace it at the same size under the same key. The original confirmation changed neither target. The model refreshed its inventory and rejected another attempt with the old confirmation.
3. Use LibraryStore’s fixture writer to fail the second write after the first individual reason commits. **The batch can complete partially.** With A held by a saved playlist, both A occurrences remained playable and a fresh review offered only B. With A held solely by a playback lease, its bytes stayed readable until release. New leases and the previously accepted queue action failed. Retrying B, releasing A and reopening the store left no saved songs in that fixture. The generated source remained unchanged.

The private receipt is `C18c.json` with SHA-256 `e94293dc903faa2a26cd0530739a02d1834b8a40c66ab1aec32023ee946573a7`. In the isolated review directory, use `bash build domain`, `bash build full`, `bash build probe`, `python3 extended.py` and `bash build model`. Two exploratory harness problems were excluded. Initial assertions referenced a private field and compared non-equatable snapshots. A duplicate registry fixture was initially expected to reach publication, but preparation correctly threw first.

The [native gates](MACOS.md#native-gates-remain-open) still require an Apple SDK build, a launch through RevAMPedMacApp and checks of actual menu selection, keyboard focus, confirmation dismissal, VoiceOver, rendering, audio, relaunch and interrupted writes on macOS. No live account, provider, personal file or playback device participated.
