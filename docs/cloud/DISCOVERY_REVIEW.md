# Discovery and library review

## Keeping the reason for a pick current · C82

The [Windows mix](../../apps/windows/Listening/MixBatch.cs) checks whether the original reason for each pick still holds when it changes Up Next. A daily mix stays with its listener and day. A Song Mix stays with the song that inspired it. A source removed from **Saved only** can invalidate a mix even if every recommendation remains saved. Keeping a second saved reference to the same recording preserves the choice. The [Windows replay](WINDOWS_REVIEW.md#checking-a-mix-before-play) also covers later local files and the original song ending during the check.

## Saved songs as mix sources · C70

A track in Plex can lack a declared file size. After saving the original, the library knows its measured length. Previously that difference alone could remove current-song picks on iOS and macOS and prevent starting a Mac Song Mix. A synthetic 8,864-byte copy reproduced all four failed expectations across the two hosts.

The [shared selector](../../packages/RevAMPedDomain/Sources/RevAMPedDomain/PersonalDiscovery.swift) accepts a missing length when the active library has a matching verified copy. It keeps the selected track on every explicit mix result so the [Mac queue](../../apps/macos/Sources/App/MacDailyListening.swift) can recheck the exact selection. A changed version, mismatched length, new title or different bytes in a visually identical part path cannot bridge two rows. This comparison grants no permission to play a file.

Replay `DailyListeningTests`, `MacListeningTests` and `RetainedOriginalSelectionTests` using the [portable checks](README.md). In the native apps, start from Now Playing and then Downloads. Remove the copy while the mix is open and verify the original library, queue and offline policy before dispatch. Live Plex, native menus and audio are still open.

## Library rotation and explanations · C17

**26 December 2026 · Frozen 54 · Portable selection checks PASS. Large-library responsiveness remains open.** Today's picks now reach more of a large collection. The [iOS adapter](../../apps/ios/Features/DailyListening.swift) also recovers useful matches after weak listening signals. On the Linux host, preparing picks for 250,000 imported records still took 44 seconds. Frequent full refreshes would be costly.

## What changed for listeners

| Synthetic journey | Frozen 52 | Frozen 54 |
|---|---|---|
| One genre, 5,000 equally relevant tracks by distinct artists, 12 picks per day for 365 days | Only 319 distinct songs. Zero of 4,380 picks from the second half | 2,936 distinct songs. 2,242 picks from the second half |
| Move 100 rare-genre seeds from the start to the end of 5,000 sorted playlist IDs | The related song appeared on 365 days vs zero | 218 days vs 230. A uniform 48-seed sample would average 227 |
| Same rare genre at the end through iOS, ten UTC days, forward and reversed input | Zero days | Five days in either order |
| Dominant compilation with 24 other matching albums. Repeat with one performer and with missing performer tags | One album filled all 12 places in each case | 12 albums in each case |
| A single tagless listen, only down-rated listening history or an unrelated online-only favourite | Each could hide an otherwise eligible current-song match | All three recovered the match, including a saved-only choice |
| Missing names, unknown genre, or two different track credits sharing a compilation artist ID | Incomplete or misleading explanations | Unsupported reasons removed, including the false “More by” match |
| A zero-byte server part, zero-byte import or stale import title supplied directly to the adapter | All three could be suggested | All three excluded |

The [C ranker](../../packages/RevAMPedDomain/Sources/PrismCore/PrismCore.c) originally broke ties in 17 rotation bins by recording order. Frozen 53 added a full-width daily tie-breaker and separate album and artist leaders. Diversity is still best effort. With a two-song limit, a lower-scored combination can fall outside all three bounded pools even if it adds both an artist and an album.

## Independent replay

- All eight [contract vectors](../../contracts/discovery-vectors-v1.json) passed. Tests repeated 1,500 valid snapshots and rejected 1,500 malformed ones. An independent eligibility calculation matched all 4,800 calls over 1,200 small catalogues and four limits. Another 800 snapshots checked ordinal remapping, unrelated columns and changes to unavailable or disliked evidence. Clang 21 and GCC 14.2 produced identical revised probe receipts.
- The [Swift recommender](../../packages/RevAMPedDomain/Sources/RevAMPedDomain/PersonalDiscovery.swift) and iOS adapter passed 30 common checks on 52, 53 and 54. The adverse observations above were measured separately. Checks covered source changes, missing and removed files, repeated playlist and queue occurrences, saved editions, future history, [qualifying playback](../../packages/RevAMPedDomain/Sources/RevAMPedDomain/ListeningProgress.swift), stable input permutations and the 250,001-row refusal. A short skip adds no positive signal. It does not imply dislike. A favourite overrides a low rating.
- Song Mix passed 12 further checks on 53 and 54. The deliberately selected song can seed a mix even when rated low. Queued, unrelated and unavailable songs stay out. Stale and foreign anchors return no picks. Saved-only intent and queue occurrences survive. On 54 a foreign anchor also leaves no title in the empty selection.
- The exact 53 build still misattributed different performers on separate compilations. A separate 53 rebuild with only the artist-credit correction passed the [wire metadata](../../packages/PlexKit/Sources/PlexKit/WireModels.swift) replay. Frozen 54 includes that correction.
- Across 384 histories at five timestamps each, 380 changed eligibility within a UTC day on 53 and zero on 54. No early 30-day claim or missed midnight occurred on 54. Results matched in UTC, Honolulu, Kathmandu and Kiritimati. The raw API trusts supplied counts, including a 366-day-old fixture. Consent and retention depend on the [private ledger](../../packages/LibraryStore/Sources/LibraryStore/PrivateListeningHistory.swift).
- The optimized [import projection](../../packages/RevAMPedDomain/Sources/RevAMPedDomain/LocalMusicModels.swift) produced identical serialized tracks on 53 and 54 for 4,096 imports covering multilingual and missing tags, decomposed accents, title fallback, advisories and grouping identities.

## Scale and follow-up

Linux x86_64, Swift 6.4.4 with whole-module optimization and Clang 21 with `-O3`. Times below exclude fixture generation. Peak resident memory includes process and inputs. Host contention affected elapsed times. Server-shaped rows used 4,096 artists, 31 genres, album groups of 11 and a favourite every 71 tracks. C times are medians of seven calls. Swift times are medians of three fresh processes with the highest peak memory.

| Frozen 54 | 50,000 tracks | 250,000 tracks |
|---|---|---|
| Packed C rows | 15.5 ms · 2.1 MiB | 91.9 ms · 8.1 MiB |
| Swift ranking | 0.74 s · 57 MiB | 4.70 s · 203 MiB |
| iOS selection with server metadata | 1.19 s · 84 MiB | 5.62 s · 294 MiB |

An interleaved 52 and 53 rerun confirmed peak memory for 250,000 server tracks fell from 598 to 294 MiB for iOS selection. The indexed sort in Swift avoids copying an entire second track catalogue.

Device imports also require registry checks. Separate one-run comparisons include the cost of building the initial catalogue in the projection column. CPU includes fixture setup.

| Imported records | Projection | Prepare picks | Total CPU | Peak |
|---|---|---|---|---|
| 50,000 · 53 | 19.08 s | 24.98 s | 20.63 s | 161 MiB |
| 50,000 · 54 | 3.03 s | 8.67 s | 8.13 s | 141 MiB |
| 250,000 · 52, weaker checks | 86.87 s | 15.98 s | 57.95 s | 998 MiB |
| 250,000 · 53 | 101.57 s | 168.80 s | 111.83 s | 688 MiB |
| 250,000 · 54 | 20.67 s | 44.12 s | 42.37 s | 588 MiB |

**Next performance gate.** Measure repeated queue edits, cancellation and foreground refresh on native devices. Reuse validated metadata for an unchanged registry generation and invalidate it on any change to source, availability or recording. Preserve the stale-record check and obtain fresh permission at playback.

## Reproduction and scope

The private synthetic review receipt `C17.json` has SHA-256 `e1a11a37786c8c5f4b24ed93ed9dade6f71a2e749d35e5a2a6e0470a93ef95e8`. The archive `C17-replay.zip` includes instructions and checks, with no compiled app or media. From its C17 folder run `FULL_DEVICE=1 bash replay.sh "$frozen54" "$fresh_output"` with the frozen 54 export and a new output directory. Each revision rebuilt Domain, C and Swift adapters from source. Only the pinned Apple Swift Crypto dependencies reused built objects. An early 53 Song Mix link ran before Domain finished compiling. The failure is logged separately and the complete retry passed.

**NOT RUN** on Apple systems. This review exercised the Swift package path into `DailyLibrary.prepare` with generated metadata. It did not access a real library, provider, recording or account. In the installed app, verify Listen → Today’s picks and Make a Song Mix through queue confirmation, a profile switch, a lost download and UTC midnight. Check VoiceOver, actual saved-only playback without a network fallback, performance and energy. Native UI, real listening preference, playback authorization, CarPlay and other platforms require separate evidence.
