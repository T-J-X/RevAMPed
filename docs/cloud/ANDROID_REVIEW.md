# Android review

RevAMPed for Android uses a Java activity and playback service. The [source and build guide](../../apps/android/README.md) describes the offline and connected variants. The same [PrismCore](../../packages/RevAMPedDomain/Sources/PrismCore/include/PrismCore.h) implementation ranks recommendations in both. Both variants reference the original icon and the [shared contracts](../../contracts/README.md).

## Direct playback · C25b

The [Plex Media Server decision endpoint](https://developer.plex.tv/pms/#tag/Transcoder/operation/transcodeDecision) distinguishes direct play from conversion. The earlier Android check accepted every four-digit value starting with 1. A synthetic response still marked its part as directly playable while the general code allowed only conversion. The original [catalog adapter](../../apps/android/src/connected/java/dev/revamped/PlexCatalog.java) returned a player source in that case.

The current adapter accepts general code 1000 and an omitted or matching direct-play code. Each supplied code must be the integer 1000 or its exact string representation. Existing checks still require the same library, recording, version, part, byte count, verified server grant and a directly playable part. Playback does not enable remote downloads. The Android player keeps streamed bytes in memory.

The new [continuity test](../../apps/android/src/testConnected/java/dev/revamped/PlexContinuityTest.java) failed against the original compiled classes and passed after the correction. In C25b, four accepted combinations and 26 rejected combinations cover omitted fields, conversion, explicit denial, unknown codes and malformed values. No media request is needed to run this check.

A [launcher regression](../../apps/android/src/testConnected/java/dev/revamped/ActivityConnectionTest.java) opens the synthetic connected library and taps **Play album**. A conversion decision leaves a visible failure, the same library and a selected occurrence. The test changes the fixture to approval and taps **Play**. The second attempt must recheck both the item and the decision before the player reports direct play. The player uses simulated callbacks.

## Media identity · C25c

The player checks fresh metadata before requesting a direct-play decision. Each response must contain exactly one metadata row. An optional container size must be one. Sizes on the row, media version and part are byte counts. They must agree with the cataloged part. A direct-play part cannot override a conflicting row or media decision.

The client requests the first media version and its single part. Optional media and part indexes must be zero. A track’s album position is independent. Fresh metadata must retain a known catalog version ID. If only fresh metadata supplies that ID, the player can use it for this check. The decision may omit a redundant version ID. Any supplied ID must match the fresh version.

The Android replay of 27 synthetic C31 cases found three false approvals in C25b. The server declared conversion on the metadata row, reported a different byte count on the media version, or claimed two rows while returning one. C25c admitted only the two direct approvals. All 27 checks ended before any playback request. The Android parser also rejected decimal and exponent forms of the decision code.

Four new continuity tests failed against C25b. All 14 continuity tests passed after the correction. The decision now checks any supplied server, section and recording IDs throughout the response. Omitted optional fields remain valid. Explicit nulls and conflicting fields fail verification.

The [launcher test](../../apps/android/src/testConnected/java/dev/revamped/ActivityConnectionTest.java) taps **Play album** with a conflicting media size. C25b kept the connected library active. The corrected player returns to the device library and blocks the previous source. The listener can reconnect from **Settings → Connected Services**. Playback resumes only after a new play action with a verified response.

## Fresh metadata · C25e

Before a playback decision, the player checks the fresh response, recording, first media version and its single part. Any supplied server, library or recording ID must agree with the selected source. A conversion instruction or a malformed decision on the outer response also stops the request. The player still accepts omitted optional fields, ordinary track and disc numbers and additional versions after the first.

Two new host tests reproduced the earlier gaps. A third protected the existing refusal of inaccessible or missing files at all four levels. All 17 continuity tests passed on the corrected code. The tests check the request sequence so a refusal must stop at the item lookup, before the decision and audio requests.

The independent C35c review replayed 48 synthetic cases from C35b against the connected build. It verified all 70 inputs. Exactly ten results changed. Eight identity conflicts on the media version or part and two conflicting outer decisions now stop after one item lookup. The other 38 results stayed the same.

The launcher regression also reproduced the source conflict on C25d. On C25e, tapping **Play album** for an inaccessible file shows the failure and leaves the library open. A manual retry with a different recording ID closes the old source and restores the device library. Neither attempt reaches the playback decision or audio endpoint.

The meaning of optional `totalSize` and `offset` fields on these single-item responses still needs confirmation. The existing row-count check uses `size`. Catalog paging remains separate.

## Player controls · C70

The [launcher checks](../../apps/android/src/test/java/dev/revamped/ActivityPlayerControlsTest.java) start the Android activity with its launcher intent and use the synthetic study. The saved-copy checks exercise a simulated playback service. The following screen numbers refer to private software renders.

- **46 · Last copy removed.** Save one study tone, play it from Downloads and remove its only retained copy through Now Playing. C25e left Play, seek and the song menu enabled while pointing to an empty Downloads screen. The player now identifies the missing copy, disables unavailable controls and offers **Open Library**. The listener can also open Library from the current item in Up Next. Navigation preserves the queue entry. A temporary file cannot replace its verified digest. A deliberate matching save makes Play available again without resuming.
- **47 · Keyboard focus.** Queue an album and open Now Playing. With Play focused, press the directional pad’s centre button twice. C25e lost focus after the first press. Now the focused control follows Play → Pause → Play through preparation and service updates. A new route or library ends the handoff. A separate check verifies that Search retains its caret during a refresh.
- **48–50 · Large text.** Use a 320 × 640 dp portrait window, 1.6 font scale, increased contrast and reduced motion. Scroll vertically to the controls. At mdpi, C25e showed 29 of 48 pixels of Song actions, none of the quick equalizer button, 4 of 89 pixels of Genre and 18 of 57 pixels of Air. The new layout wraps actions using the measured pane width. Tests compare each button’s full bounds with its visible rectangle and require 48 dp or more in both dimensions.

The private receipt records control sizes and focus and recovery outcomes in `playerControls`. These checks cover simulated keyboard input and software layout. They cannot establish touch accuracy, TalkBack announcements or audio quality on hardware.

## Recommendation credits · C71

On C70 screen 18, both **Daily mix** previews showed a reason in place of the artist. The same text supplied the Play action’s accessibility description. Two recordings with the same title and reason could have identical Play, Add and song menu labels.

The [launcher checks](../../apps/android/src/test/java/dev/revamped/ActivityPreviewIdentityTest.java) give two in-memory study recordings the same title and genre relationship but different artists. A third pick shares its artist with the source. Screens 51–52 cover **Listen** and 53–54 cover playlist suggestions. Each pair uses a 393 × 852 dp phone at standard text and a 320 × 640 dp phone at 1.6× text with increased contrast and reduced motion.

The tests compare each row with the shared engine’s order and check visible credits, Android accessibility descriptions and the selected recording. A “More from” reason names the artist once. The playlist stacks Add and the menu vertically at enlarged text sizes. Each action must be fully visible after vertical scrolling, with at least 48 dp in both dimensions. The receipt’s `recommendationCredits` field contains aggregate counts and dimensions. TalkBack speech still requires device verification.

## Resuming from a saved position · C76

The [player](../../apps/android/src/main/java/dev/revamped/Player.java) waits for Android’s seek callback before starting a saved song partway through. A second scrub replaces the target, including a return to the beginning. Pause, a loss of audio focus or choosing another song retires the pending start. After 15 seconds without confirmation the player offers a retry.

The [launcher tests](../../apps/android/src/test/java/dev/revamped/ActivityEditionTest.java) can hold and deliver callbacks for a prepared player. Repeat that journey on a device with a large local original and check the first audible sound against the selected offset. Check interruptions from the lock screen, headphones and a new route. Android’s callback has no request ID or sample position. Software callbacks cannot establish audible timing.

## Scrubbing while playing · C77

The [launcher player](../../apps/android/src/main/java/dev/revamped/Player.java) also waits for the latest requested position during playback. A completion from the former position cannot advance the queue while the user is seeking. Pause keeps the latest target, even when an older callback arrives first. The playback slider retains keyboard focus through confirmation.

The same compiled [launcher checks](../../apps/android/src/test/java/dev/revamped/ActivityEditionTest.java) and companion transition and connection tests passed two of eight focused cases on C76 and all eight on C77. The full runs include 293 executions across 179 distinct cases. Use a device to verify delayed callbacks, a held media key, an output change and a user pause within the final second of a song.

## Losing the player service or access to a stream · C78

If the [service](../../apps/android/src/main/java/dev/revamped/PlaybackService.java) disappears while the app is alive, a delayed seek can no longer restart playback from retired controls. The player pauses and retains the selected copy and position. Intentional Stop detaches the old controls before Android finishes shutting down the service. Play starts a new session.

For a connected track, the [player](../../apps/android/src/main/java/dev/revamped/Player.java) checks the active stream before preparing and starting. The [connected launcher tests](../../apps/android/src/testConnected/java/dev/revamped/ActivityConnectionTest.java) include a denied request whose error has yet to reach the UI. Other local and authorized tracks remain usable.

The six launcher cases failed against C77 and passed after the changes. The two runs recorded 303 test executions across 185 distinct cases. All 47 offline and 55 connected synthetic renders matched their C77 counterparts. Repeat with a real service interruption, system transport controls and a slow decoder on each supported Android version. The synthetic tests control callback ordering and cannot qualify native timing.

## Keeping one server and person through a scan · C79

The [server reader](../../apps/android/src/connected/java/dev/revamped/PlexServer.java) discards a partial directory or track list when authorization is renewed. It restarts at the first page once. A second denial leaves the device library available. Reconnect from Settings. If a reply explicitly names another server, even on the empty last page or selected part, discard the scan. Legacy replies may omit the server identifier.

The original paging checks improved from three to seven passes. A second group of seven checks reproduced six server identity failures before the fix. All 14 now pass. Across the two variants, 317 test executions covered 199 distinct cases. All 102 synthetic renders and the offline package matched C78. Confirm recovery against an authorized server on a device. Without a revision, an edit that keeps the same grant, keys and totals may go undetected.

## Checking a queue selection and a repair · C81

From Library and Up Next, try Play, Play next and Add to queue with repeated recordings and a known missing or damaged copy. The current occurrence, position and Undo should survive a refused selection. Reimporting the same recording while an earlier check fails should let a still-pending request check the repaired copy. A pause, a different song or a newer selection takes precedence.

The [eight launcher cases](../../apps/android/src/test/java/dev/revamped/ActivityEditionTest.java) used the same compiled tests on both versions. Six failed before the change. All eight passed afterwards. The offline variant passed 32 host and 94 launcher tests. The connected variant passed 88 host and 119 launcher tests. That is 333 executions across 207 distinct cases. All 102 synthetic render hashes matched the earlier controls.

**Open case.** Hold a successful read while replacing the same saved recording, then release it. The file reopened by the player may have changed since that check. Verify that the player uses the checked recording or stops before decoding. The failed-read repair tests do not establish this property.

## Reproducing the checks

Follow [Cloud verification](../../apps/android/README.md#cloud-verification) for each variant. The offline build has no internet permission. The connected-service tests inject a synthetic peer. Both assemble unsigned packages with arm64-v8a and x86_64 native libraries. Host tests load a separate Linux JNI library. The launcher checks exercise the Android activity under Robolectric at API 35.

### Portable verifier · C25d

The verifier now looks for a private Linux user cache and a compiler on the system path. Explicit cache and compiler overrides remain available. It checks all pinned inputs before building and isolates temporary AAPT2 and AAR extractions. Downloading dependencies requires an explicit fetch option. These runs used no downloads.

Seventeen negative command-line checks exercised missing dependencies, a damaged pinned file, assertion settings, contradictory flags and unsafe cache locations. A direct checkout path, a relative path inside the checkout and an external symlink back into the checkout all stopped before creating a wave directory. These checks used temporary directories and no accounts.

Two failure checks are easy to repeat from `apps/android`. The command `REVAMPED_ANDROID_TOOLS=. python3 -B tools/verify.py --offline` must refuse the checkout. With a populated external cache, `CLANG=./missing-compiler python3 -B tools/verify.py --offline` must report the missing compiler. Neither should start a build.

## Cloud results · 27–28 December 2026

Each checkpoint below passed its full suites. Counts are per build. Shared cases run in both variants.

| Checkpoint | Variant | Host JVM and JNI | Launcher | Software renders |
| --- | --- | ---: | ---: | ---: |
| C02i | offline | 32 | 59 | 38 |
| C02i | connected | 69 | 75 | 46 |
| C25b | offline | 32 | 59 | 38 |
| C25b | connected | 70 | 76 | 46 |
| C25c | offline | 32 | 59 | 38 |
| C25c | connected | 74 | 77 | 46 |
| C25d | offline | 32 | 59 | 38 |
| C25d | connected | 74 | 77 | 46 |
| C25e | offline | 32 | 59 | 38 |
| C25e | connected | 77 | 78 | 46 |
| C70 | offline | 32 | 65 | 43 |
| C70 | connected | 77 | 84 | 51 |
| C71 | offline | 32 | 69 | 47 |
| C71 | connected | 77 | 88 | 55 |
| C76 | offline | 32 | 75 | 47 |
| C76 | connected | 77 | 94 | 55 |
| C77 | offline | 32 | 82 | 47 |
| C77 | connected | 77 | 102 | 55 |
| C78 | offline | 32 | 86 | 47 |
| C78 | connected | 77 | 108 | 55 |
| C79 | offline | 32 | 86 | 47 |
| C79 | connected | 88 | 111 | 55 |

All original cases passed again. Both C25b connected regressions failed against the original player classes and passed with the corrected decision check. In the earlier launcher run, the player still wanted to play after the server allowed only conversion.

C25c added four host cases and one launcher case. Each failed against C25b and passed on the corrected build. The [source verifier](../../scripts/verify-release-inputs.py) matched all 55 offline and 70 connected inputs to the new receipts. Its input checks detected both earlier receipts as stale against the changed files.

C25d tested both tool configurations. The connected run used the Linux user cache and found Clang on the system path, with both project overrides unset. The offline run used both overrides. Both unsigned packages, permissions and all 84 software renders matched C25c byte for byte. No pinned input or previously extracted tool changed.

C25e preserved all prior checks and added three host cases and one launcher case. All 55 offline and 70 connected build inputs matched their receipts. The offline package, both manifests and all 84 renders matched C25d. Only the connected package’s `classes.dex` changed. These comparisons cover software rendering only.

C70 retained all prior cases and added six launcher checks per variant. All six failed in a replay against the C25e connected app and passed on both C70 builds. Both variants displayed all 15 measured controls in full. The source verifier matched all 56 offline and 71 connected inputs. Package permissions stayed the same. Only `classes.dex` changed in each unsigned package.

C71 retained all prior cases. Four new launcher checks reproduced the ambiguous Play description on C70 and passed on both C71 builds. Both suggestions on screen 18 now name the artist. Screens 51–54 matched across variants and each had a minimum action size of 48 dp. The source verifier matched all 57 offline and 72 connected inputs. The study catalogue, shared ranking engine and package permissions stayed unchanged.

With the same compiled tests, the prior player passed six of twelve focused cases. C76 passed all twelve. The two runs include 278 executions across 171 distinct cases. All 102 synthetic renders matched C71. The 57 offline and 72 connected inputs include the revised player and launcher checks.

Each variant checked 24 search vectors and eight discovery vectors. A 365-day synthetic run drew 2,936 distinct recordings from 5,000 candidates. The connected suite loaded 50,000 tracks in 250 pages, rejected an over-limit catalog and exercised 11 injected denials and 15 cancellations during denial. In both variants, reloading storage after two posted Save callbacks showed one new playlist. Cancelling before dispatch added none.

## Earlier synthetic findings · 26 December 2026

The original Android build notes reported these counts. They describe the final run of each earlier checkpoint. The December 27 checks started from C02i. A dash means the notes describe only the other variant. Counts overlap across builds.

| Checkpoint | Offline host | Offline launcher | Connected host | Connected launcher |
| --- | ---: | ---: | ---: | ---: |
| C02a | 11 | 5 | — | — |
| C02b | 12 | 8 | 25 | 13 |
| C02c | 12 | 11 | 38 | 21 |
| C02d | 12 | 11 | 45 | 25 |
| C02e | — | — | 48 | 25 |
| C02f | 16 | 28 | 52 | 42 |
| C02g | 23 | 38 | 59 | 52 |
| C02h | 32 | 51 | 69 | 66 |

An early C02b check lost keyboard focus after moving a duplicate. The correction follows the queue occurrence. Six additional launcher cases failed on the first C02h offline build, covering stale media controls, obsolete song menus and replaced or removed saved editions. Both final C02h variants passed those cases.

The independent reviews below used additional probes. Raw logs, screen captures and packages stay outside the source tree.

| Review | Finding on the reviewed build | Subsequent evidence |
| --- | --- | --- |
| C13a on C02b | Eight defects involved grant retirement, file continuity, metadata paging, cancellation, consent and part identity. | C13b passed all 11 original cases on C02c. |
| C13b on C02c | Cancelling during a denial could leave a previous server grant usable. | C13c passed all 30 earlier cases on C02d. |
| C13c on C02d | A retired verification could write into a cleared diagnostic journal. | C13d passed 35 earlier checks and saw no stale journal entries across 22 overlapping operations on C02f. |
| C13d on C02f | Undo after an automatic or manual advance could reset the playhead or select the wrong duplicate. | C13e passed nine playback cases on both C02g variants. |
| C13e on C02g | Removing a filtered duplicate lost focus. Singular labels could use a plural noun. | C13f confirmed focus and wording on both C02h variants. |
| C13f on C02h | 61 of 64 checks passed. An already dismissed naming prompt could create a duplicate or commit a cancelled edit. | C02i added [eight launcher regressions](../../apps/android/src/test/java/dev/revamped/ActivityPromptTest.java), including a posted double Save, cancellation before dispatch and a retired Song Mix action. |

## Open qualification

The first release still needs a Gradle and NDK build, an approved application ID and installation tests on Android hardware. Verify system bars, TalkBack order, enlarged text, low-power and reduced-motion rendering, GPU effects and touch targets. Exercise document providers, storage pressure, process death, foreground playback, screen-off controls and audio focus.

On an authorized device, qualify Keystore recovery, browser return, local network access, TLS, Home profile selection, server paging, validator support and the decision and range path. These checks used no actual service account or music. File imports and saved synthetic studies do not establish authorization to download network tracks. Offline acquisition of owned library recordings needs separate rights and integrity tests.

Measure codec boundaries, gapless playback, route changes and EQ on real output. Crossfade, normalization, automotive behavior and distribution still need qualification. Both packages remain unsigned development builds.
