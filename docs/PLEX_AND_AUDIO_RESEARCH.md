# RevAMPed: Plex interoperability, audio, and metadata research

**Checked:** 2026-09-27. **Purpose:** implementation constraints and research inputs for the two native Swift RevAMPed apps, not a claim that either app is implemented or qualified.

The companion [codec dependency audit](CODEC_DEPENDENCY_AUDIT.md) owns the expanded download, pinned-source inspection, decoder internals, license, and build-provenance plan requested for open-source codec research. Read both documents; a codec's appearance in this research matrix does not mean its source has already been downloaded or its binary linked into either app.

## 1. Executive decisions

1. Build an independent native client for the owner's Plex music using public Plex APIs, lawful interoperability research, and appropriately licensed libraries. Reading open-source codec implementations is useful; reproducing Plexamp's closed implementation is unnecessary. No inspected source establishes a complete, current inventory of the decoders embedded in Plexamp. Do not invent one.
2. Start with Apple's media stack and prove it against the actual library. A codec identifier in an SDK does **not** prove AVPlayer can remotely stream every container carrying that codec, seek it, or play consecutive items gaplessly.
3. The current official Plex developer documentation recommends the **JWT PIN authentication flow for new apps**, not legacy-token-only login. Implement a versioned authentication adapter and a refreshable credential lifecycle. [P1]
4. Give playlists a first-class occurrence model. `ratingKey` identifies a library item; `playlistItemID` identifies a specific occurrence inside a regular playlist. Duplicate songs must remain independently movable and removable. [P2, O2]
5. Do not promise server-side atomic playlist transactions or exactly-once mutation delivery. Neither the inspected official playlist operations nor the inspected reference client establish a compare-and-swap contract. Build explicit reconciliation and uncertainty handling.
6. Distinguish **source quality**, **delivered stream quality**, and **output route**. A FLAC source transcoded to AAC is not currently delivering lossless audio. A lossless delivered stream does not establish bit-perfect speaker or Bluetooth output.
7. Prefer Plex-provided metadata and images, with deliberate cache revalidation and reversible local overrides. “Always up to date” means a freshness policy with provenance and recovery, not a guarantee that a provider has the newest photograph.
8. Capability and entitlement detection is a runtime concern. Sonic analysis, download availability, library sharing, and remote access cannot be inferred from the app's name or the owner's assumed subscription.

### Toolchain truth

The project bootstrap reports installed **Xcode 27.0, build 27A5252f**, with a **macOS 27.0 SDK**. The parallel codec audit reports that the actual host is **macOS 27.2, build 26B5091g, arm64**, and ran read-only Core Audio capability enumeration there. The requested iOS 27.2 and macOS 27.2 releases are the product target, but no 27.2 SDK or end-to-end media playback qualification is established by this research. Re-run toolchain discovery before implementation, use only APIs present in the selected SDK, and qualify on the actual target runtimes. Never label a simulator pass on a different release as 27.2 validation.

## 2. Evidence hierarchy and boundaries

Use evidence in this order:

1. Current official Plex and Apple API documentation, SDK declarations, and selected-toolchain builds.
2. Redacted responses from the owner's actual Plex Media Server, recorded with server version, account context, selected connection, and observation date.
3. A pinned, inspectable open-source implementation as a secondary interoperability reference.
4. Older support articles or marketing descriptions as feature context, not exhaustive protocol contracts.

Official Plex documentation is now available at `https://developer.plex.tv/pms/`. Its embedded OpenAPI document was inspected in this research. The current page's OpenAPI `info.version` was `1.2.3`; that is **not** the version of the user's server. [P1–P6]

The inspected `python-plexapi` revision is **`610ffc354e8f705babba0b8c058a1c1c9aab9f9d`**, committed 2026-07-10. The former `pkkid/python-plexapi` URL redirects to `pushingkarmaorg/python-plexapi`. It is useful BSD-3-Clause reference material, not a reason to embed Python or reproduce its behavior unquestioningly. [O1–O5]

No account login, token creation, owner-library read, playlist mutation, media download, paid-service activation, or server configuration change was performed for this document. All network research was public and read-only. Some Plex marketing/support URLs intermittently rejected Python requests but were retrievable with `curl`; the obsolete open-source landing URL returned 404. A missing page is not evidence of a license or feature absence.

## 3. Authentication, credentials, and server discovery

### 3.1 Current preferred flow

The official documentation describes:

1. A device generates an Ed25519 keypair and a stable client identifier.
2. `POST https://clients.plex.tv/api/v2/pins` registers the public JWK while creating a PIN. Use a strong PIN for the hosted browser authentication flow.
3. The person authorizes RevAMPed at Plex's hosted authentication page. The documented hosted flow differs from generic OAuth implementations: do not assume PKCE, scopes, redirect semantics, or refresh-token endpoints that Plex does not describe.
4. Poll `GET https://clients.plex.tv/api/v2/pins/{pinID}?deviceJWT={signedJWT}` using the documented device JWT structure. The authorized response contains `authToken`.
5. Plex JWTs currently last seven days. Refresh uses `/api/v2/auth/nonce`, a device-signed JWT, and `POST /api/v2/auth/token` on `clients.plex.tv`. The refresh nonce is documented as valid for five minutes.
6. Supply the resulting Plex JWT in `X-Plex-Token` for Plex and server requests, subject to actual resource access validation. [P1]

Implementation requirements:

- Use a system browser authentication experience; do not collect the Plex password inside RevAMPed.
- Verify hosted URL composition, callbacks, cancellation, and timeout against the current official flow. Pin expiration must not strand a spinner.
- Use CryptoKit where its verified selected-SDK capabilities fit the signing contract. Use a reviewed JWT encoder/validator or carefully tested explicit implementation; do not improvise signature validation or confuse base64 with base64url.
- Store the private key, account credential, and any resource-specific access tokens in Keychain. Public metadata caches and `UserDefaults` are not credential stores. Ed25519 support does not imply Secure Enclave storage support.
- Restrict requested account-data scopes to what the app actually needs; music playback does not automatically need email or account-creation date.
- Refresh before expiry, coalesce simultaneous refresh attempts, account for clock skew, handle revocation, and distinguish “offline” from “credentials rejected.”
- Cancel account-scoped work and clear the appropriate credentials, media cache access, image requests, and sync jobs on logout/account switch.
- Tokens must not appear in logs, crash reports, analytics, screenshot fixtures, persisted playback URLs, share sheets, or copied diagnostic commands.
- The PIN polling contract puts `deviceJWT` in a query parameter; redact it everywhere. Prefer headers for ordinary authenticated fetches. When a streaming API genuinely requires a token-bearing URL, contain its lifetime and redact the full query.
- Do not assume an undocumented AVURLAsset custom-header option is supported. Prove authenticated progressive and HLS requests, including segment/range requests and redirects, through a supported loading strategy.

The reference client also contains a legacy `https://plex.tv/api/v2/pins` flow and an Ed25519/JWT flow. Keep legacy compatibility behind a documented adapter decision only when actual server/account compatibility needs it. Do not silently downgrade after arbitrary failures. [O1]

### 3.2 Discovery and connection selection

The reference implementation requests `https://plex.tv/api/v2/resources?includeHttps=1&includeRelay=1`. Resources include identity, connection candidates, ownership, availability, HTTPS requirements, and access tokens. [O1]

- Filter for server resources, then let the owner select server and music library.
- Identify a server by its stable machine/client identifier, not its display name or IP address. Scope library keys by server and authenticated user.
- Preserve the distinction among LAN, remote direct, and relay connections. Relay is not synonymous with a direct remote connection and can have different quality constraints.
- Probe trusted candidate endpoints with bounded concurrency and cancellation. Validate that a responding server has the expected identity.
- Prefer valid HTTPS connections. Never globally disable TLS validation, bypass certificate checks, or add a broad arbitrary-loads exception to “fix” networking. Any supported local insecure-HTTP mode must be explicit, narrowly scoped, and tested against current platform policy.
- Route credentials only to the selected, validated Plex resource. Cross-origin redirects must not leak tokens to arbitrary image/CDN hosts.
- Provide clear server-unavailable, permission-denied, local-network-permission, remote-unreachable, and reauthentication states.
- On iOS, qualify foreground/background transitions and local network permission. On macOS, qualify sandbox outbound networking and sleep/wake reconnect behavior.

### 3.3 Library and metadata contract

The official API documents library sections, section queries, metadata hierarchy, media parts, and streams. It distinguishes a metadata item from a playable `Part`. `Part.key` is the streamable resource; `Part.file` is the server-local pathname and is not a client file URL. [P5]

- Discover music sections, server-supported filters/sorts, and pagination. Do not load an entire large collection into a view model.
- Model artist, album, track, media variant, part, and stream separately. Album artists, contributing artists, compilations, disc numbers, various-artist releases, missing metadata, and multiple editions require explicit handling.
- Keep opaque Plex identifiers opaque in the domain layer. The wire schema sometimes uses numbers; UI identity should not rely on integer arithmetic or names.
- Preserve raw wire fixtures for contract tests, but remove tokens, account identity, server addresses, personal pathnames, and private filenames before committing them.
- Treat fields as optional and evolving. The official `Media` schema explicitly says media attributes are not universally guaranteed.
- Page reads with a completeness check. A partial page failure is not an empty library and must not delete cached records.

## 4. Playlist reliability contract

### 4.1 Evidence-backed operations

These paths are documented in the current official API. Required query/body details must still be verified against the owner's version; the official create operation and secondary client do not expose identical convenience behavior. [P2]

| Operation | Official path / behavior | RevAMPed implication |
|---|---|---|
| List | `GET /playlists`, filtered to audio as appropriate | Preserve regular/smart distinction and account scope. |
| Create | `POST /playlists`; official description says blank by default | Empty playlists should be a supported product flow; integration-test actual server parameters. |
| Metadata | `GET /playlists/{playlistId}` | Read title, smart state, count, update information, and capability context. |
| Rename/edit | `PUT /playlists/{playlistId}` | Verify field-level mutation contract; do not replace an entire playlist to rename it. |
| Contents | `GET /playlists/{playlistId}/items` | Page results and preserve every occurrence ID in order. |
| Append | `PUT /playlists/{playlistId}/items` with a content URI | Submission success requires authoritative readback, especially after timeout. |
| Remove occurrence | `DELETE /playlists/{playlistId}/items/{generatorId}` | For a regular playlist, use the targeted occurrence's `playlistItemID`; the path parameter has a generic generator name. |
| Move occurrence | `PUT /playlists/{playlistId}/items/{playlistItemId}/move?after={playlistItemId}` | `after` is another occurrence ID, not a track key or array index; omit it to move to the front. |
| Clear | `DELETE /playlists/{playlistId}/items` | Distinct from deleting the playlist; only regular playlists. |
| Delete | `DELETE /playlists/{playlistId}` | Distinct user action with recoverable local snapshot where feasible. |
| Smart rules | New content URI passed to the playlist-items operation | Smart membership is generated; do not expose regular manual-reordering semantics. |

The pinned Python helper currently refuses empty creation even though the official API says blank playlists are supported. Its `_getPlaylistItemID` helper chooses the **first matching `ratingKey`**; copying that helper would break second-occurrence editing. Its methods are evidence of request shapes, not acceptable product behavior to inherit wholesale. [O2]

### 4.2 Required identity model

Keep these types distinct:

- `ServerID`: stable server identity.
- `AccountScope`: authenticated user or managed-user context.
- `LibraryItemID`: server-scoped track metadata identity.
- `PlaylistID`: server/account-scoped playlist identity.
- `PlaylistOccurrenceID`: the server's `playlistItemID` for one occurrence.
- `LocalOperationID`: a locally generated UUID for a journal operation, **not** an assumed server idempotency key.
- `QueueEntryID`: independent local/server play-queue occurrence identity; not a playlist occurrence.

For `[A#11, B#12, A#13, C#14]`, removing `A#13` must produce `[A#11, B#12, C#14]`. It must not remove `A#11`, both occurrences, or a track from the media library. Moving `A#13` to the front must preserve all four occurrences.

### 4.3 Mutation pipeline and honest conflict handling

Use a per-playlist serialized actor/coordinator for local writes. Maintain an acknowledged server snapshot, a pending operation journal, and a separately derived optimistic UI order.

For each mutation:

1. Capture the expected ordered occurrence IDs and relevant metadata from a complete snapshot.
2. Record the intended semantic action: move occurrence X before/after occurrence Y, append these tracks in this order, rename title, or remove occurrence X. Do not store only a stale array index.
3. Display the optimistic change immediately with unobtrusive pending state and local undo.
4. Refresh if the snapshot is stale. If a relevant occurrence disappeared or a conflicting edit is detected, rebase where unambiguous or ask the person to resolve the conflict in the product UI.
5. Submit a bounded series of verified endpoint operations; stop on partial failure.
6. Re-read the authoritative playlist and reconcile operation results, count, order, and duplicates.
7. Mark acknowledged only after proof. If the network fails after an append may have been applied, mark **uncertain** and reconcile before retrying.

Critical limitations:

- No inspected contract establishes atomic multi-item moves, playlist ETags, compare-and-swap, or idempotency keys. A local actor cannot prevent another device or Plexamp from editing the same server playlist.
- `updatedAt` is a hint, not a proven monotonic revision or atomic precondition.
- A timed-out append is not safely retried just because the HTTP method is `PUT`; endpoint semantics can append a second copy. Adding a local UUID does not make the server deduplicate it.
- A pagination pass can span concurrent edits. Check count/version hints and a bounded consistency re-read; do not silently publish a mixed snapshot as canonical.
- Undo after server acknowledgement is a compensating operation, not time travel. It can conflict with later external edits and must not overwrite them blindly.
- Preserve intentional duplicates. “Remove duplicates” is an explicit optional action, never automatic background normalization.
- Deleted or inaccessible songs should remain identifiable placeholders where server evidence permits, with clear recovery/removal actions rather than unexplained row jumps.
- Smart playlists need a rule editor and an explanation of generated order. Unsupported rule forms remain readable and preserved, not destructively simplified.
- Cross-server playlist behavior exists in the reference client but needs separate qualification; start with the owner's selected music server before advertising it. [O2]

### 4.4 Playback queue is not a playlist

Plex has separate play-queue endpoints and `playQueueItemID`. A queue is a playback session artifact; editing “Up Next” must not mutate a saved playlist unless explicitly requested. Define the canonical queue owner, shuffle order, repeat behavior, seed, history, and recovery. A shared package should contain these rules so macOS and iOS cannot diverge. [P6, O3]

### 4.5 Acceptance cases

Test with real protocol fixtures and, later, disposable app-created playlists on the authorized server:

- Empty create, rename, append album in disc/track order, append selection, and restart persistence.
- Reorder a duplicate occurrence by touch, keyboard, and pointer; move to first/last; multi-selection movement.
- Remove only the selected repeated song; undo before send and after acknowledgement.
- Timeout before write, timeout after server commit, 401/403, 404 after external deletion, 429 if returned, and server restart.
- Concurrent iOS/macOS/Plexamp edits, conflict during paginated read, interrupted multi-step reorder, and count mismatch.
- Offline pending operations restored after app termination without duplicate appends.
- Smart playlist membership changes without pretending drag order is persistent.
- Search/filter inside a playlist does not make reorder indices refer to the wrong underlying items.
- Now Playing continues predictably when its source occurrence is removed from the saved playlist.

## 5. Ratings

The official API specifies `PUT /:/rate` with the library provider identifier, the metadata item's `ratingKey`, and a numeric rating from 0 through 10. It notes that GET may respond for compatibility but apps should use PUT. [P3]

The reference client's `RatingMixin` maps 7 to 3.5 stars on a five-star display and sends **`-1`** for resetting a rating. That reset value is outside the official schema's stated range, so qualify it explicitly instead of presenting it as an established official contract. [O4]

- Store the user's rating separately from critic/provider ratings, favorites, and play counts.
- Represent unrated as absent, not zero. Offer an explicit clear action.
- A five-star UI with half-star granularity maps naturally to 0–10, but accessible increment/decrement and keyboard input must be just as precise as pointer input.
- Apply an optimistic rating with pending/error recovery and readback. Do not let stale metadata overwrite a newer pending local rating.
- Verify track, album, and artist rating support per server/account before surfacing each editor.
- If the app introduces a separate “favorite,” define whether it is a local preference or a mapped Plex rating; never silently destroy a nuanced rating to implement a heart.

## 6. Audio architecture: native first, measured capability

### 6.1 Separate four layers

1. **Source selection:** choose a Plex `Media`/`Part`/`Stream` with actual codec, container, channels, sample rate, bit depth, and bitrate where provided.
2. **Delivery decision:** direct original bytes, server remux, or server transcode with a declared target and reason.
3. **Decode/playback:** a platform adapter that actually supports that container/codec/transport tuple.
4. **Output:** device route, engine format, sample-rate conversion, DSP, volume, and route changes.

Begin a decision record comparing:

- **AVPlayer/AVQueuePlayer:** system-managed network media and HLS, interruptions and route integration; prove authentication, precise seek, sample-accurate boundaries, buffering, and reporting on the required files. Merely queueing two items is not proof of true gapless output.
- **AVAudioEngine/AVAudioPlayerNode plus AVAudioFile/AudioToolbox:** control over decoded PCM, scheduling, crossfade and DSP; streaming demux/decode, bounded buffering, clocking, and error handling become app responsibilities.
- **Focused decoder fallback:** a small adapter for specific unsupported library formats, adopted only after the native spike fails the requirement and a license/build/runtime audit succeeds.

Keep network I/O, decoding, artwork, persistence, and actor hops away from real-time render callbacks. No allocation-heavy logging, locks with unbounded contention, network waits, or Swift async calls on the audio render path. Bound decode and prefetch memory and cancel superseded work.

### 6.2 Format and dependency evidence matrix

“Native first” below is a qualification strategy, not certification for every 27.2 playback path.

| Format / container | Evidence and native-first strategy | Fallback to evaluate only if needed |
|---|---|---|
| AAC in M4A/MP4 or ADTS | Apple's historical Core Audio documentation lists AAC; qualify codec profile, container, remote authentication, seeking, and padding behavior on selected OS/device. | Prefer Plex server transcode to a proven target. FFmpeg or FAAD2 adds licensing/build scope; FAAD2's inspected license is GPL, not a blanket permissive default. |
| ALAC in M4A/CAF | Apple documents Apple Lossless in Core Audio. Prove actual sample rates, bit depths, channel layouts, remote access, and gapless. | Apple's open-source ALAC implementation is Apache-2.0; it is a codec implementation, not a complete network player. [A1, C1] |
| MP3 | Apple documents MPEG Layer 3. Prove VBR seeking, ID3 handling, encoder delay/padding, and corrupt-file recovery. | `minimp3` is CC0; `mpg123` is primarily LGPL-2.1 with file-level exceptions. Do not add both without a measured need. [A1, C5, C6] |
| FLAC / Ogg FLAC | Apple's current `kAudioFormatFLAC` exists, but that identifier alone is not proof that AVPlayer accepts every transport/container variant. Test local decode and remote progressive playback separately. | `libFLAC`/`libFLAC++` are BSD-style; FLAC utilities have different GPL licensing. Include only required libraries. [A2, C2] |
| Opus / Ogg Opus | Apple's current `kAudioFormatOpus` exists. This does not establish every demuxer/streaming path. A current third-party engine README asserts native Core Audio Ogg Opus support; treat that as secondary evidence requiring tests. | `libopus` uses BSD-3-Clause with accompanying patent grants; an Ogg file path also needs a demuxer such as `libogg`/`opusfile`, each with its own pinned license review. [A3, C3, C4, C8] |
| Vorbis / Ogg | The companion codec audit observed a `vorb` decoder and Ogg readable types on the macOS 27.2 host. This is positive runtime-enumeration evidence, not local-file decode, remote streaming, gapless, or iOS proof. Do not hardcode native unavailability or advertise support from the `.ogg` extension alone. | `libvorbis` plus `libogg` are BSD-style reference choices only if native qualification finds a real gap. [C4] |
| WAV / AIFF PCM | Apple documents supported PCM variants in these containers. “WAV” is a container, not a promise that its data is uncompressed PCM. Test integer/float, bit depth, endianness, oversized/RF64 variants if present, and channel layouts. | A container library or server conversion only for actual unsupported files. Do not label every WAV as lossless without its codec. [A1] |
| DSD / DSF / DFF | No native support claim established here. Inventory the owner's library first; distinguish DSD decoding, PCM conversion, and DoP passthrough. | SFBAudioEngine advertises DSF/DSDIFF decoding, DoP, and DSD64-to-PCM conversion. Its README supports **file URLs only** for the demonstrated player. Qualification and transitive dependency review are required; it is not a drop-in Plex streaming solution. [C8] |
| WavPack / APE / Musepack and other rare files | Inventory before promising; container, seek, and corrupt-file behavior matter as much as codec coverage. | Prefer a focused, audited adapter or verified server conversion; SFBAudioEngine is an evaluation candidate, not a predetermined dependency. [C8] |

Use AudioToolbox's `kAudioFormatProperty_DecodeFormatIDs` and `kAudioFileGlobalInfo_ReadableTypes` to inspect capabilities, then perform real decode/seek/play tests. Runtime enumeration can narrow options but does not replace transport and gapless testing. Apple's archived format table is historical, not a current iOS 27.2 compatibility table. [A4, A5]

### 6.3 Codec provenance and dependency policy

Open-source codecs should be read, built, integrated, and attributed under their licenses. “Reverse engineer all codecs Plexamp uses” should become an **interoperability and capability audit**:

1. Inventory the actual owner-library formats, containers, bit depths, sample rates, channel counts, and problematic albums.
2. Collect public Plex documentation and any lawfully accessible version-specific notices from the exact Plexamp build being used as a behavioral reference. Do not infer that Plexamp, Plex Media Server, and the Plex transcoder have identical dependencies.
3. Build a golden corpus from owned/licensed or synthetic media: gapless albums, known PCM impulses, malformed metadata, slow streams, and representative real library tracks.
4. Compare externally observable playback behavior and source/delivery metadata. Do not extract credentials, bypass entitlements, defeat DRM, or copy proprietary UI assets.
5. Prefer no third-party decoder if native playback satisfies the measured requirement.
6. For every selected library, record repository, version/commit, checksum, license, component scope, build flags, patches, target architectures, minimum OS, transitive dependencies, source provenance, and notices.
7. Verify memory safety, cancellation, malformed input handling, performance, energy, and maintenance status. “Open source” alone is not a correctness guarantee.

**FFmpeg is not a default “supports everything” button.** Its licensing depends on the enabled components: the project documents LGPL-2.1-or-later as the base, optional GPL components, and nonfree build restrictions. A binary's actual configuration and transitive libraries determine its obligations. Maintain exact source/build provenance and a distribution plan if selected; personal use does not make copied license notices irrelevant. [C7]

SFBAudioEngine's top-level MIT license does not relicense all its dependencies. Its local-file limitation must be respected when evaluating a download/cache-backed approach. [C8]

### 6.4 Delivery/transcoding and entitlements

The official Plex API has `/{transcodeType}/:/transcode/universal/decision` and `.../start.*`, with documented `directPlay`, direct-stream controls, `musicBitrate`, `protocol`, `location`, offsets, client profiles, and related settings. Audio requests use the verified audio transcode type; do not guess suffixes or profiles from video examples. [P4]

- Run the decision request with accurate capabilities. Do not impersonate Plexamp or claim decoder support to force an unplayable direct stream.
- Direct playback should use the selected part's authorized resource. Network URL redirects/ranges, file length changes, token expiry, and signed URL lifetime require tests.
- Negotiate fallback when the actual source is not playable, and disclose the delivered format. Do not silently transcode a “Lossless only” preference to lossy; surface a useful choice or error.
- Distinguish container-only remux from codec conversion. Lossless-to-lossless conversion and downsampling are not identical to delivering original bytes.
- Verify that seek offsets and timeline positions use the expected units; metadata durations commonly use milliseconds, while transcode offsets may use seconds.
- Send correct timeline/progress information and terminate or release server transcode sessions when no longer needed. Account for interruption, background suspension, rapid skips, and app termination.
- Verify feature availability from the actual account/resource/server response and a harmless read/decision request. Handle unsupported or denied features without inventing entitlement state.
- Plex's Downloads support page describes Plex Pass and owner download permission requirements. Keep explicit downloads separate from a bounded playback buffer; do not promise third-party offline behavior solely from that article. [P8]
- Plex's Remote Watch Pass article concerns remote **video** personal media. It is not evidence that the same product is required for music or that a third-party client bypasses any applicable requirement. [P9]
- Sonic analysis is described as a Plex Pass feature for the server administrator. The support article includes older platform/CPU language and says sonic functionality is available in Plexamp; current server/API capability must decide what RevAMPed can legitimately expose. Official nearest/compute-path endpoints are research leads, not proof of feature parity or entitlement. [P7]

### 6.5 Truthful quality presentation

Model quality facts with source and confidence, not a single Boolean:

| User-facing fact | Required evidence |
|---|---|
| `FLAC · 24-bit / 96 kHz` | Actual selected audio stream or verified local header; omit unknown fields. |
| `Lossless source` | A known lossless codec/container interpretation; not filename extension or a high bitrate. |
| `Original` / `Direct` | Verified selected original part/delivery decision and no codec conversion. |
| `Playing AAC · 256 kbps` | Delivered transcode/stream evidence, not source metadata. |
| `Hi-Res source` | A documented product definition using known source bit depth/sample rate, kept separate from output quality. |
| `Bluetooth`, `AirPlay`, `USB DAC` | Current platform route information and supported UI labels. |
| `Bit-perfect` | An explicitly qualified output path with measured assurance that there is no resampling, DSP, gain change, or lossy transport; otherwise do not use the label. |

The compact badge should be beautiful and unobtrusive. A details sheet can show source → delivery → output, why conversion occurred, and what the app can actually verify. With normalization, crossfade, EQ, or visualizer taps enabled, label the processing honestly; decoded PCM can still be derived from a lossless source without being bit-identical to it.

### 6.6 Playback acceptance

- Known gapless adjacent tracks have no inserted samples, dropped samples, click, or unintended fade on the qualified same-format pipeline; verify with recorded/loopback waveform evidence where available, not listening alone.
- Crossfade is an explicit alternative mode and does not erase gapless album intent.
- MP3/AAC delay/padding is handled correctly for the qualified encoder/container corpus.
- Mixed sample rates/channel layouts, rapid skipping, seeking, repeat-one, queue rebuild, and route changes do not crash or play stale audio.
- Background audio, lock-screen controls, interruptions, headset disconnect, calls, AirPlay, Bluetooth, USB DAC, macOS sleep/wake, media keys, and output-device changes are tested on applicable real hardware.
- First-audio latency, underrun count, memory ceiling, CPU, battery/energy, buffer recovery, and handoff behavior have recorded budgets and measurements.
- Losing networking does not erase the queue. Reconnection does not duplicate play-count events or accidentally restart the wrong track.
- Downloaded files have integrity and completeness checks, storage limits, account scoping, safe cleanup, and corrupt-file recovery if offline support is implemented.

## 7. Artwork freshness and album motion

The official API documents image transcoding, metadata refresh, and media metadata fields. Server-side metadata refresh is a mutation and is not the same action as evicting a client image cache. [P5, P10]

### Freshness policy

- Prefer selected Plex `thumb`/`art` resources and stable artist identities; never search external image providers by display name alone and assume the first image is the artist.
- Cache decoded/downsampled images by server/account scope, canonical asset identity, observed metadata revision or image key, dimensions, display scale, and transform. Do not use a token as a cache key or persist a credential-bearing URL.
- Use conditional HTTP revalidation when the actual endpoint supplies suitable validators; do not assume ETag support. Otherwise apply a measured TTL plus metadata-driven invalidation.
- Serve the last valid image while refreshing; retain it after transient network failure. Coalesce identical requests and cancel work for off-screen cells.
- A local “Refresh artwork” first refetches metadata/revalidates the image. A separately named “Refresh Plex metadata” can use the actual server capability and warn in-context about what it changes; browsing must not trigger expensive global refreshes.
- Expose fetched-at/provenance in diagnostics, not in every album tile. Support a reversible local image override with a clear reset-to-Plex action.
- Negative-cache missing art briefly, use an intentional fallback, and avoid endless fetch loops for absent images.
- External enrichment is optional and provider-specific. MusicBrainz identifiers can support identity matching; Cover Art Archive serves release/release-group art, not a guaranteed current artist-portrait catalog. Follow rate limits, attribution, API keys, image rights, and cache terms. [M1, M2]

### Motion honesty

- Use owned/Plex-provided/licensed animated artwork only when actually available. Do not imply access to Apple Music animated-cover assets or scrape them.
- Provide subtle local motion derived from static artwork—e.g. compositional depth, slow gradients, or restrained palette motion—without fabricating an “official animated album cover” claim.
- A sound-reactive visualizer must be backed by real audio analysis if labeled reactive. A decorative animation can remain decorative.
- Reduce Motion freezes nonessential movement; low-power, background, thermal, and off-screen states reduce or stop animation. Text contrast and controls must remain stable through every animation frame in light and dark mode.
- Animation must not compete with playback deadlines or force whole-grid invalidation on every audio meter update.

## 8. Ordered implementation spikes and exit evidence

| Spike | Concrete output | Exit evidence |
|---|---|---|
| S0: toolchain | Version/SDK/runtime inventory and 27.2 availability note | Reproducible selected-toolchain commands; no invented API availability. |
| S1: authentication | JWT PIN + renewal adapter with fixture tests | Hosted login, cancellation, expiration, nonce refresh, revoked token, clock skew, Keychain persistence; no secret leakage. |
| S2: discovery/library | Server/library picker and paged wire fixtures | Owner/shared/managed scope if applicable, LAN/remote/relay, permission denial, real artist/album/track hierarchy. |
| S3: playback capability | Golden corpus and backend decision record | Native local vs authenticated remote matrix, seek, gapless, interruptions, metadata truth, measured resource cost. |
| S4: playlist semantics | Disposable test-playlist protocol report | Empty creation, duplicates, occurrence reorder/remove, ambiguous timeout, external edits, smart rules, ratings clear behavior. |
| S5: quality and entitlements | Capability model and truthful badges | Original vs remux/transcode, missing metadata, route changes, unavailable/premium capabilities handled accurately. |
| S6: artwork | Scoped image cache and refresh report | Stale key, changed image, missing art, logout, offline, cancellation, negative cache, light/dark/Reduce Motion. |
| S7: device qualification | iOS/macOS real-device playback report | Background, lock screen/media keys, route transitions, sleep/wake, long sessions, energy and memory. |

Implement mock/fixture-backed UI and safe protocol scaffolding while account credentials or hardware evidence are unavailable. Do not claim integration success from mocks. Keep unresolved hypotheses in an evidence ledger with the fastest decisive test.

## 9. Citation register

All URLs below were checked on **2026-09-27** unless explicitly marked unresolved. Official documentation can evolve; preserve the checked date and recheck before final API commitments. Deep links refer to sections/operations in the official page that was retrieved and inspected.

### Plex official sources

- **P1 — Authentication and API overview:** https://developer.plex.tv/pms/#section/API-Info/Authenticating-with-Plex
- **P2 — Playlist API:** https://developer.plex.tv/pms/#tag/Playlist/operation/playlistGetItems and https://developer.plex.tv/pms/#tag/Library-Playlists/operation/playlistPutItemsMove and https://developer.plex.tv/pms/#tag/Library-Playlists/operation/playlistPostSlash
- **P3 — Ratings:** https://developer.plex.tv/pms/#tag/Rate/operation/putRate
- **P4 — Playback decision/transcoding:** https://developer.plex.tv/pms/#tag/Transcoder/operation/transcodeDecision and https://developer.plex.tv/pms/#tag/Transcoder/operation/transcodeStart
- **P5 — Media hierarchy and libraries:** https://developer.plex.tv/pms/#section/API-Info/Metadata-Response and https://developer.plex.tv/pms/#tag/Library/operation/libraryGetSections and https://developer.plex.tv/pms/#tag/Library/operation/libraryMetadataPutRefresh
- **P6 — Play queues:** https://developer.plex.tv/pms/#tag/Play-Queue/operation/playQueuePostSlash
- **P7 — Sonic analysis:** https://support.plex.tv/articles/sonic-analysis-music/ — feature/entitlement context; historical platform claims require current verification.
- **P8 — Downloads:** https://support.plex.tv/articles/downloads-overview/ — supported Plex-app behavior; not a complete third-party client contract.
- **P9 — Remote Watch Pass:** https://support.plex.tv/articles/remote-watch-pass-overview/ — explicitly describes remote video personal media.
- **P10 — Image transcoding:** https://developer.plex.tv/pms/#tag/Transcoder/operation/imageTranscode
- **P11 — Plexamp feature context:** https://www.plex.tv/plexamp/ — advertises gapless, loudness leveling, fades, precaching, and selected Plex Pass features; not source code or a decoder inventory.

### Pinned open-source Plex reference

- **O1 — Authentication/discovery:** https://github.com/pushingkarmaorg/python-plexapi/blob/610ffc354e8f705babba0b8c058a1c1c9aab9f9d/plexapi/myplex.py
- **O2 — Playlists:** https://github.com/pushingkarmaorg/python-plexapi/blob/610ffc354e8f705babba0b8c058a1c1c9aab9f9d/plexapi/playlist.py
- **O3 — Base playable identity:** https://github.com/pushingkarmaorg/python-plexapi/blob/610ffc354e8f705babba0b8c058a1c1c9aab9f9d/plexapi/base.py
- **O4 — Rating/reset:** https://github.com/pushingkarmaorg/python-plexapi/blob/610ffc354e8f705babba0b8c058a1c1c9aab9f9d/plexapi/mixins/rating.py
- **O5 — BSD-3-Clause license:** https://github.com/pushingkarmaorg/python-plexapi/blob/610ffc354e8f705babba0b8c058a1c1c9aab9f9d/LICENSE.txt

### Apple audio sources

- **A1 — Archived Core Audio formats:** https://developer.apple.com/library/archive/documentation/MusicAudio/Conceptual/CoreAudioOverview/SupportedAudioFormatsMacOSX/SupportedAudioFormatsMacOSX.html — historical macOS evidence only.
- **A2 — FLAC codec identifier:** https://developer.apple.com/documentation/coreaudiotypes/kaudioformatflac
- **A3 — Opus codec identifier:** https://developer.apple.com/documentation/coreaudiotypes/kaudioformatopus
- **A4 — Decoder enumeration:** https://developer.apple.com/documentation/audiotoolbox/kaudioformatproperty_decodeformatids
- **A5 — Readable file-type enumeration:** https://developer.apple.com/documentation/audiotoolbox/kaudiofileglobalinfo_readabletypes
- **A6 — URL assets:** https://developer.apple.com/documentation/avfoundation/avurlasset — an asset can represent local or remote URLs; actual playability remains a separate check.
- **A7 — Audio files:** https://developer.apple.com/documentation/avfaudio/avaudiofile

### Codec/library source and license references

- **C1 — Apple ALAC:** https://github.com/macosforge/alac/blob/master/LICENSE and https://github.com/macosforge/alac/blob/master/ReadMe.txt — Apache-2.0 reference implementation.
- **C2 — FLAC:** https://xiph.org/flac/license.html — BSD-style reference libraries, GPL utilities distinguished.
- **C3 — Opus:** https://opus-codec.org/license/ — BSD-3-Clause implementation and separate patent grants; opus-tools component exceptions noted.
- **C4 — Vorbis and Ogg:** https://github.com/xiph/vorbis/blob/master/COPYING and https://github.com/xiph/ogg/blob/master/COPYING
- **C5 — minimp3:** https://github.com/lieff/minimp3/blob/master/LICENSE — CC0.
- **C6 — mpg123 / FAAD2:** https://github.com/madebr/mpg123/blob/master/COPYING and https://github.com/knik0/faad2/blob/master/COPYING — review component/version-specific terms before selection.
- **C7 — FFmpeg:** https://ffmpeg.org/legal.html — licensing depends on selected components/build configuration.
- **C8 — SFBAudioEngine:** https://github.com/sbooth/SFBAudioEngine/blob/main/README.md and https://github.com/sbooth/SFBAudioEngine/blob/main/LICENSE.txt — MIT top level, transitive licenses separate, local file URLs only in the documented playback example.

These moving-branch links establish research leads and current license text, not locked build dependencies. Pin a specific reviewed release/commit and archive its corresponding notices before adoption.

### Metadata provider leads

- **M1 — MusicBrainz API:** https://musicbrainz.org/doc/MusicBrainz_API
- **M2 — Cover Art Archive API:** https://musicbrainz.org/doc/Cover_Art_Archive/API

## 10. Completion standard

The intended outcome is a reliable personal player with exceptional native presentation—not a speculative codec list or a polished UI whose server changes are untrustworthy. A feature is complete only when its protocol behavior, state recovery, accessibility, platform integration, appearance, and evidence agree. Mark unsupported, unverified, and unavailable capabilities honestly while continuing all independent work.
