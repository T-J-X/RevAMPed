# Windows review

## Current result · 28 December 2026

The native WPF desktop project and portable listening library cross-built on Linux for Windows x64. The [Windows verifier](../../apps/windows/verify.sh) passed **658 distinct synthetic checks**. The managed study launch stopped before startup with exit 150. The Linux runtime lacks `Microsoft.WindowsDesktop.App`. Windows UI, media keys, WinRT playback and physical output remain unverified.

| Check | Result |
| --- | --- |
| Recovered source before the decision fix | 311 passing checks, including the two missing-dependency launches |
| Direct-play cases added to the previous listening assembly | 50 failures among 74 new checks. All 309 existing checks in that process passed. |
| Earlier decision-code fix | 383 main checks plus one missing-recommendation check and one missing-signer check passed. |
| Earlier reproducibility check | Three clean runs of the decision-code fix produced matching hashes for all 85 inputs and ten desktop payload files. Each passed the same 385 checks. |
| Version checks on the earlier decision-code assembly | 60 of the 100 new checks failed. All 383 existing main checks passed. |
| Earlier version checks | 46 opening checks, 48 renewal checks, five resume checks and one explicit retry passed. The complete suite passed all 483 main checks and both missing-dependency launches. Both builds reported zero warnings and errors. |
| Earlier version repeat build | The first run passed 484 checks. After adding the explicit retry case, only the test source changed among the 85 inputs. All ten desktop payload hashes matched the first run. |
| Fresh metadata cases against the earlier assembly | The new runner reproduced 41 failures among 59 new cases. All 483 previous main checks passed. |
| Fresh metadata fix | All 542 main checks and both missing-dependency launches passed. The Windows cross-build and the portable build each reported zero warnings and errors. |
| Playback selection | All 560 main checks and both missing-dependency launches passed. Each build reported zero warnings and errors. |
| Mix attribution | All 565 main checks and both missing-dependency launches passed. Both builds reported zero warnings and errors. |
| Resume and scrubbing | All 585 main checks and both missing-dependency launches passed. The Windows cross-build and portable build had zero warnings and errors. |
| End of a song | All 589 main checks and both missing-dependency launches passed. Both builds reported zero warnings and errors. |
| Library paging | All 615 main checks and both missing-dependency launches passed. Both builds reported zero warnings and errors. |
| C81 saved selections and progress | 635 main checks and two dependency checks passed. The twenty additional cases cover queue admission, cancellation and the progress controls. |
| C82 personal mixes and automatic advance | 656 main checks and both dependency checks passed. The 21 added cases cover the evidence for each pick, delayed verification and natural completion. |
| Shared inputs | The 89 build and test inputs include the original app icon, two PrismCore source files and four shared contracts. The portable runner and desktop used byte-identical listening assemblies. |
| Study artwork | All six exported SVGs matched the [shared sleeves](../../contracts/sleeves/) byte for byte. |

The tests use generated diagnostic signals, invented library records, a temporary store and an in-memory HTTP handler. They make no live Plex requests and require no account. The source tree excludes generated evidence, binaries, private data and build caches.

### Checking a mix before Play

Try the daily picks or **Make a Song Mix**, then Play, Play next and Add to queue. During verification, remove the last saved reference to the starting song in **Saved only**. The new choices must stay out of Up Next. Repeat with a second saved reference, a harmless library edit and a position update. Those changes leave the mix eligible. A missing later local file must prevent accepting the whole batch.

The [decision tests](../../apps/windows/Tests/PlaybackSelectionChecks.cs) and [mix checks](../../apps/windows/Tests/MixChecks.cs) run with fixture data. The cloud review also replayed the extracted handlers with a temporary file library and a simulated player. In the first 182 cases, 25 failed before revalidation and all passed after it.

### Checking a saved selection

From a saved playlist, a row or Search, choose Play, Play next or Add to queue. RevAMPed checks each distinct local file before accepting the batch. Repeated songs retain their positions. Leave the existing queue playing or paused while the check runs. Use **Cancel** or Escape to keep that queue, its position and Undo. A late click from an old check must leave a newer request alone.

The [selection tests](../../apps/windows/Tests/PlaybackSelectionChecks.cs) cover unavailable files, removal, cancellation and later commands. A separate replay used the actual shell handlers with a synthetic player, UI and dispatcher. The first correction raised the result from 16 to 38 passes out of 38. With the progress controls included, 80 of 80 passed, including 21 checks starting with an empty queue and 21 with an existing queue. These tests overlap the verifier.

A further check found that the dock could announce a playback cancellation while the listener was adding songs. Play, Pause and Space now control the current occurrence. Cancel in the progress strip and Escape handle the pending check. The expanded handler replay passed 125 of 125 cases, including 45 with a restored, paused or playing queue. The prior handlers passed 110.

On Windows, check the first large selection before the dock opens. Repeat while playing, with high contrast and Narrator, at high display scaling and at the narrowest supported width. Confirm one useful announcement, visible focus and a reachable Cancel button. Check the audio and queue after reordering during the wait.

### Confirming the end of a library

A two-song fixture returned a single song without a total. The previous build stopped there. The [catalog reader](../../apps/windows/Listening/PlexCatalog.cs) now asks for the next page and confirms the end. If a page supplies the total for the first time after offset zero, it must also supply the offset. Only a completely unmarked empty page can end an unknown-length scan without it.

The [synthetic server](../../apps/windows/Tests/SyntheticPlex.cs) supplied a conflicting server on an empty page, a directory and an individual row. The app rejected those replies and allowed a clean retry. Of 26 additional checks, 19 failed against C78 and all passed against C79. A separate boundary test admitted 100,000 songs after an empty confirmation page and refused one more. Verify recovery and focus through Settings on Windows with an authorized library.

### Resuming playback

A synthetic queue contained the same recording twice. With the saved position at 575 ms and the Windows seek callback held, the previous player sent Play at zero and saved zero back to the queue. The [player](../../apps/windows/Desktop/MediaBackend.cs) now holds Play and keeps 575 ms in the checkpoint. Pause cancels the pending start. A newer scrub replaces the destination. A refused seek or 12 seconds without confirmation leaves the target available for an explicit retry.

[Twenty-four portable checks](../../apps/windows/Tests/PlaybackPositionChecks.cs) exercise the [position and Play state](../../apps/windows/Listening/PlaybackPosition.cs). Windows does not identify the request in a seek completion, so only one seek runs at a time. The reported position must be within the smaller of 50 ms and half the requested movement. A return to zero must report zero, and a nonzero resume cannot accept zero. This tolerance needs validation with actual Windows decoders.

A Linux replay exercised the desktop’s queue checkpoint, active dock toggle and playback methods with a controlled dispatcher and player. An intermediate revision sent Play twice on a fast tap and lost play intent on a second scrub before Windows reported Playing. The revised player paused on the tap and resumed at the new 1,280 ms target. A queued End before Play no longer advances the queue. These observations overlap the portable checks. No desktop or audio device ran in this replay.

On Windows, [repeat the study journey](../../apps/windows/README.md#native-qualification-still-required) with a saved position, two scrubs, a track change and an interruption. Check the first audible sample, the persisted queue and the media-key state together.

### When a song ends

The [Windows player](../../apps/windows/Listening/PlaybackPosition.cs) distinguishes a Pause command from Windows reporting that playback has paused. A command cancels the current play request. A status update changes the dock and leaves the current song eligible for a subsequent End event. A newer start, seek or replacement rules out an old End.

A Linux replay sent 22 callback sequences through the desktop’s [End handler](../../apps/windows/Desktop/MainWindow.xaml.cs) and [queue navigation](../../apps/windows/Desktop/Transport.cs). The previous version missed six finishes when a simulated pause came first. In the revised version, eight finishes offered the correct next occurrence of a repeated recording and one cleared the position for the sleep timer. The other 13 sequences never advanced. The replay used a simulated Windows player and stopped at the request to play the next song.

A later replay held a replacement while the original song finished. The old queue could stall when a later local mix pick failed verification. Eleven of 21 additional cases reproduced a missing or incorrect decision. All 203 handler cases then passed, along with four delayed replies delivered out of order. Verify the [current implementation](../../apps/windows/Listening/PlaybackSelection.cs) in the desktop shell. A valid replacement wins. Otherwise an eligible automatic advance uses the current queue once. An explicit cancellation, Pause or expired listener session must never restart playback.

On Windows, compare a natural finish, Pause just before the end and a sleep timer set to the end of the song. Repeat after a route interruption and with two consecutive copies of one recording. Check the current occurrence, play count and media controls. Record the order of native playback-state and End callbacks.

### Two artists with the same song title

When two playable songs share a title and have different known artists, [Song Mix and daily recommendations](../../apps/windows/Listening/Discovery.cs) identify the artist who inspired the mix. In a saved-only view, only eligible downloads count. A single available credit keeps the shorter title. Artist placeholders, file paths and URLs stay out of the added credit.

| Synthetic selection | Earlier heading | Current heading |
| --- | --- | --- |
| Signal by North | Inspired by “Signal” | Inspired by “Signal” (North) |
| Signal by South | Inspired by “Signal” | Inspired by “Signal” (South) |

Two of the [five additional checks](../../apps/windows/Tests/MixChecks.cs) reproduced the ambiguity on the earlier listening assembly. A separate ten-case replay of the desktop’s portable mix and row-label code kept the same ranked order, evidence recording and queue destination. For example, the pick **Reply** by Echo retained its own identity while the reason changed to **Ambient, like “Signal” (North)**. These observations overlap the main suite.

On Windows, open each recording’s **Make a Song Mix** action with the keyboard. Check the heading and listen to the suggested row, Play, Add and More actions with Narrator. Confirm **Ctrl+P** previews the chosen recording and **Play next** queues that recording. Repeat at narrow width and with long artist names.

### What changed in direct playback

The earlier Windows adapter treated all 1xxx general decisions as eligible and ignored the specific direct-play code. A valid-looking part could therefore allow reading after the server selected conversion. The [Plex decision examples](https://developer.plex.tv/pms/#operation/transcodeDecision) and [shared provider rules](CONNECTED_SERVICES.md#direct-playback) distinguish direct play from conversion.

The [Windows adapter](../../apps/windows/Listening/PlexMedia.cs) now requires integer 1000 or the exact text `"1000"` for `generalDecisionCode`. When present, `directPlayDecisionCode` must agree. Explicit null, malformed values, unknown codes and conversion-only replies fail before requesting a range. A matching part, scoped recording, current permission and stable representation are still required.

The [W18 tests](../../apps/windows/Tests/AdmissionChecks.cs) run 37 cases when opening and the same 37 after the initial permission expires. Each phase covers six allowed representations and 31 rejected responses, including an omitted required field and explicit null in the optional field. Positive tests compare the exact synthetic bytes and count range requests. Rejections leave the destination untouched, prevent another range and retire an expired reader.

On the earlier assembly, relaxing only the expected error category in a separate test copy left 36 failed checks. The other 14 failures concerned the rejection category. The updated suite requires the specific unsupported-playback outcome for all 62 rejected cases. This exercise establishes client behavior against controlled replies. Server and relay behavior still require authorized qualification.

### Selecting the same recording and edition

The [catalogue](../../apps/windows/Listening/PlexCatalog.cs) keeps the first media version and its single part. If the catalogue names a version, fresh metadata must confirm it. A version first seen on opening also binds subsequent renewals of that stream. The decision may omit its version ID. If supplied, the ID must match the one in fresh metadata. Matching the part alone cannot establish an unknown version.

The decision must select one recording, one version and one part. The part must say `directplay`. Any verdict higher in the response must agree. The two selected indexes must both be zero when returned. The ordinary track number within an album remains independent. Explicit null, malformed fields, contradictory IDs and inconsistent byte lengths fail before another range request.

The [W19 checks](../../apps/windows/Tests/AdmissionChecks.cs) cover opening, expiry, retry and reloading a saved queue. The versionless case compares with the exact earlier resume identity. When a catalogue version changes, appears or disappears, Windows clears the saved position and validator while preserving favourites and repeated queue entries. This can reset the position once when upgrading a versioned library from an earlier build. A refused request cannot read bytes. An explicit retry can proceed after the server confirms the expected version.

### Fresh metadata before a byte request

Windows checks the fresh metadata on opening and whenever a stream needs renewal. The container, recording, selected version and selected part may omit their `decision` field. A supplied value must be exactly `directplay`. A contradiction stops the request before the separate server decision or another byte range. Matching metadata still requires an affirmative server decision. Catalogue browsing and unselected media versions stay independent of this check.

The [W20 checks](../../apps/windows/Tests/AdmissionChecks.cs) cover 29 openings, 29 renewals and one retry after correction. At each level, they exercise a matching or omitted field and reject conversion, remux, null, a boolean and a padded value. Other controls retain the track and disc numbers and ignore a conversion verdict on an unselected version. Rejected renewals retire the reader and leave the destination buffer untouched. The earlier assembly failed 20 opening checks, 20 renewal checks and the retry case.

A separate 124-case replay of C35b changed only the 16 incorrect approvals for conversion and null. That replay overlaps the regular suite and does not establish the semantics of optional pagination fields on single-item lookups.

### When a selected recording disappears

Previously, selecting a missing original or an unavailable entry in Up Next could save the new occurrence and stop the current song before the player discovered the problem. [Playback selection](../../apps/windows/Listening/PlaybackSelection.cs) now verifies a local copy or requests fresh direct-play permission before [changing the queue](../../apps/windows/Desktop/Transport.cs). The same player receives the verified read handle or admitted stream. No remote audio range is requested to make this decision. A revoked session still retires its protected playback.

The [18 additional checks](../../apps/windows/Tests/PlaybackSelectionChecks.cs) cover a restored placeholder, a changed file of the same length, a failed save, cancellation, superseding selections, refusal by the server and successful handoff. A stricter intermediate run caught a generic message for a changed recording ID. The final run distinguishes that case and directs the listener to reopen the library in Settings → Connected Services.

A separate Linux replay used the selection and transport methods with a player double and real portable queue persistence. Five of six unavailable choices had replaced the saved occurrence. All six now preserve it and produce one notice. Three valid choices still advance. Three more checks passed for originals that disappeared after verification. These observations overlap the regular suite. Actual keyboard focus, Narrator feedback, uninterrupted audio output and recovery from a later decoder or byte-range failure still need Windows qualification.

## Reproduce the checks

Use a private Linux x64 cloud workspace with a C compiler, clang, lld-link, binutils and .NET SDK 10.0.405 on the path. The offline run used a pre-populated NuGet cache containing `Microsoft.WindowsDesktop.App.Ref` and `Microsoft.NETCore.App.Host.win-x64` 10.0.16, `Microsoft.Windows.SDK.NET.Ref` 10.0.19041.57, `NSec.Cryptography` 26.4.0 and `libsodium` 1.0.22. Set `NUGET_PACKAGES` to the absolute path of that cache. The three lockfiles pin the NuGet library versions and content hashes.

From the repository root, use a fresh scratch directory outside the checkout.

```bash
cd apps/windows
work="$(mktemp -d)"
export HOME="$work/profile" DOTNET_CLI_HOME="$work/profile" TMPDIR="$work/tmp"
mkdir -p "$HOME/.nuget/NuGet" "$TMPDIR" "$work/empty"
export DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_CLI_WORKLOAD_UPDATE_NOTIFY_DISABLE=1
export DOTNET_GENERATE_ASPNET_CERTIFICATE=false NUGET_CERT_REVOCATION_MODE=offline
export RestoreConfigFile="$HOME/.nuget/NuGet/NuGet.Config"
cat > "$RestoreConfigFile" <<EOF
<configuration>
  <packageSources><clear/><add key="local-empty" value="$work/empty"/></packageSources>
  <auditSources><clear/></auditSources>
</configuration>
EOF
bash verify.sh "$work"
```

The script builds PrismCore twice, verifies native exports, verifies the cached NSec and libsodium package signatures and runs three separate processes. Offline verification does not refresh revocation or advisory data. Review `sources.sha256`, `binaries.sha256` and `results.jsonl` in the private output directory. Confirm that all three summaries report zero failures and that names are unique within the complete set. Retain aggregate counts and hashes for handoff. Keep the work folder private.

## Earlier review waves

These observations describe earlier snapshots from 26 December 2026. The independent probes below overlap the regular suite and should be counted separately.

| Snapshot | Independent observation and follow-up |
| --- | --- |
| C03b–C03c | C11a found failures in grant retirement, private playlist snapshots, history consent, changed media versions and playback priority. C11b confirmed portable corrections. Window sizing, focus, album colour and assistive technology still need native checks. |
| C03c–C03e | C11b exposed contradictory source metadata and cancelled account writes. C11c verified those repairs and found a grant could survive an interrupted rediscovery. C11d repeated the same 44 checks on both assemblies. The result rose from 20 to 44 passing checks. |
| C03f–C03g | C11e found two misleading recovery paths for optional Home selection and listener renewal. C11f verified the revised choices and messages, including protected profile handling. |
| C03h–C03i | C11g reproduced three failures involving incorrect stored sizes and stale actions after a playlist save. C11h passed the same 43 cases plus 18 additional checks on the repaired source. Those checks included imported originals, repeated occurrences and simulated selection and focus. |

## Windows qualification

Run the [native study and acceptance journeys](../../apps/windows/README.md#native-qualification-still-required) in a Windows cloud environment with x64 .NET 10 Desktop Runtime and the required Visual C++ runtime. Check keyboard and Narrator, high DPI, narrow and wide windows, contrast, motion, artwork colour and the opaque fallback. Use synthetic inputs to check the picker, DPAPI, interrupted imports, reconnect cancellation, offline restore, WinRT seek and route changes, media keys and audio continuity. Real account testing, offline eligibility, native audio features, signing and distribution remain separate gates.
