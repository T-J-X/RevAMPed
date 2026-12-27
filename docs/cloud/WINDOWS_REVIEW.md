# Windows review

## Current result · 27 December 2026

The native WPF desktop project and portable listening library cross-built on Linux for Windows x64. The [Windows verifier](../../apps/windows/verify.sh) passed **544 distinct synthetic checks**. The managed study launch stopped before startup with exit 150 because Linux lacks `Microsoft.WindowsDesktop.App`. Windows UI, media keys, WinRT playback and physical output remain unverified.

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
| Shared inputs | The 85 build and test inputs include the original app icon, two PrismCore source files and four shared contracts. The portable runner and desktop used byte-identical listening assemblies. |
| Study artwork | All six exported SVGs matched the [shared sleeves](../../contracts/sleeves/) byte for byte. |

The tests use generated diagnostic signals, invented library records, a temporary store and an in-memory HTTP handler. They make no live Plex requests and require no account. The source tree excludes generated evidence, binaries, private data and build caches.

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
