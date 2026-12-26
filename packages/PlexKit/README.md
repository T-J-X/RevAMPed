# PlexKit

Native Plex protocol adapter for the provisional iOS/macOS 27.0 baseline. Uses Foundation, CryptoKit, Security and `RevAMPedDomain`; no third-party dependency.

## Public entry points

`PlexClient` is an actor. Construct it once for the application account and share it through composition.

- `restoredAccountID()` returns effective account/profile identity without a network request. In locked Home mode it throws `PlexError.homeProfileSelectionRequired`. This is not a claim that remote access is still valid.
- `beginSignIn()` returns `PINAuthorization` (`id`, `code`, `browserURL`, `expiresAt`). Open its URL using the system browser. The caller owns a cancellable poll task; `pollSignIn(_:)` checks once and returns the authenticated account ID or `nil` while waiting. Poll no faster than once per second. `cancelSignIn()` invalidates the attempt. Actor-entry cancellation is checked before credential restoration, device creation or PIN-state changes.
- `servers()` discovers account-authorized resources. `libraries(server:)` verifies a secure endpoint against the server machine identifier and returns music sections from canonical `/library/sections`.
- `tracks(server:library:start:count:)` returns `TrackPage` (`items`, `total`, `nextOffset`). Default page size is 100; maximum requested size is 500. Continue with the returned offset. Failed or incomplete pages must not erase retained catalog data.
- `playlists(server:library:)` and `playlistEntries(playlist:)` return bounded complete reads. Entries retain `playlistItemID`; duplicate track keys remain independent occurrences. A server response without occurrence IDs cannot currently be safely materialized.
- `mediaRequest(track:download:)` returns a short-lived in-memory `AuthorizedRequest`. Streaming requires the server's affirmative Original/direct-play decision. Downloads use the server's explicit `download=1` path and can still be denied when the actual transfer begins.
- `artworkRequest(track:)` returns a header-authorized metadata image request or `nil` when the track has no artwork.
- `signOut()` deletes Keychain credentials and invalidates pending results. Composition must also stop playback, cancel transfers, and clear account-scoped UI/cache state.

Consumers must reject redirects themselves when executing an `AuthorizedRequest`, constrain the initial origin, enforce resource limits, redact request URLs/headers, and keep these requests out of persistence, exports and logs. PlexKit's strict transport applies to its own requests, not to consumers' networking sessions.

### Explicit Plex Home profiles

`PlexHomeMember: Identifiable, Sendable, Equatable` exposes a string `id`, `title`, `isProtected`, and optional `isRestricted`/`isAdministrator` wire facts. `PlexProfileSession` exposes safe `authorizationAccountID`, `profileID`, `displayName`, and `isProtected`; neither value contains credentials.

- `restoredAuthorizationAccountID()` returns retained bootstrap identity for a locked picker. It must not authorize catalog/cache restoration.
- `homeSelectionRequired()` reports a persisted Home mode without a currently unlocked profile. `requireHomeProfileSelection()` locks effective authority and persists that intent before selection. A failed secure write leaves this process locked and must be shown as a storage error.
- `homeMembers()` loads safe metadata using bootstrap authority at the allowlisted `plex.tv` Home endpoint. A full regular account can be PIN protected; `restricted` does not identify an account type.
- `selectHomeMember(id:pin:)` explicitly selects a loaded directory member. Protected profiles require exactly four ASCII digits in a transient form body. The returned token is verified at the account user endpoint before profile/cache identity changes. Owner profiles have the same protection requirement. There is no automatic exchange on a server rejection or query-PIN fallback.
- `cancelHomeSelection()` invalidates a pending attempt. `activeProfileSession()` returns only the verified in-memory metadata. A failed submitted selection stays locked; stale results cannot revive the prior profile.

Selected profile credentials and server grants are memory-only. The existing secure bootstrap record gains only an optional, migration-safe `requiresHomeSelection` flag. Cold Home launches require explicit online selection before any servers, catalog, playlists, media or artwork access; protected-profile offline cold unlock remains an **OPEN** release gate. Composition must stop playback, cancel work and clear prior-profile UI/cache authority before selection, including work consuming an already-issued authorized request.

**Interoperability limit:** the pinned public client demonstrates the Home endpoint and query-PIN semantics, not form-body parsing. Live body-PIN compatibility remains **NOT RUN**. `homeUnlockRejected` deliberately does not diagnose a wrong PIN or an unsupported encoding from 401/403/422 alone; `homeUnlockUnsupported` identifies actual 404/405/415/501 responses. See [Home evidence and limits](../../research/plex-home/README.md).

## Protocol and security decisions

The official [Plex API](https://developer.plex.tv/pms/) was fetched and inspected on 2026-09-27 (published API version 1.2.3). This is protocol-documentation evidence, not a live account/server test.

- [JWT authentication](https://developer.plex.tv/pms/#section/API-Info/Authenticating-with-Plex): Ed25519 device JWK, strong hosted PIN, seven-day account JWT, five-minute nonce refresh. A single device-only Keychain record holds the device private key, client/key identifiers and account/server tokens. Refresh is coalesced. JWT expiry is an unverified scheduling hint; account identity comes from the authenticated HTTPS user endpoint.
- [Identity](https://developer.plex.tv/pms/#operation/getIdentity): `/identity` is documented without authentication. Its machine identifier must match the selected resource before a server token is sent. Only HTTPS candidates are used; TLS validation is not overridden. Local direct candidates precede remote direct, then relay.
- **Section-path discrepancy (2026-09-27):** the published 1.2.3 OpenAPI paths list `/library/sections/all`, but the same official authentication prose demonstrates `/library/sections`. [python-plexapi `server.py` at commit `610ffc354e8f705babba0b8c058a1c1c9aab9f9d`](https://github.com/pkkid/python-plexapi/blob/610ffc354e8f705babba0b8c058a1c1c9aab9f9d/plexapi/server.py) requests `/library/sections/`. This client chooses canonical `/library/sections` through the existing verified-origin authorization path. A section's track query remains `/library/sections/{id}/all`. No live success is inferred from this documentation or fixture evidence.
- **Account versus server rejection:** a server HTTP 401/498 rediscoveries resource-specific credentials once through the current account session, then retries the read. A second server rejection throws `PlexError.serverAccessRejected`, not `MusicError.authenticationRequired`; callers should preserve the account and offer server-access recovery or another server, never automatically start a PIN flow for this error. A server rejection alone does not force an account JWT refresh. Normal expiry or an actual account-service rejection still drives the existing refresh flow; account-service rejection remains an account authentication error. No credentials are deleted by either read failure.
- [Pagination](https://developer.plex.tv/pms/#section/API-Info/Pagination): honor returned size/offset/total, reject inconsistent pages and preserve partial-read errors. Complete playlist reads are capped at 50,000 entries and 200 pages. Count changes or duplicated occurrence IDs are rejected; equal-count concurrent reorder detection is not yet a complete consistency protocol.
- [Direct parts](https://developer.plex.tv/pms/#operation/libraryGetPartsPartChangestampFilename): the returned `Part.key` is the resource, not `Part.file`. Metadata paths are checked before attaching credentials. Streaming uses the [decision operation](https://developer.plex.tv/pms/#operation/transcodeDecision); the Generic client profile is not forcibly overridden with `hasMDE`. An unsupported or transcode-only decision fails clearly.
- All internal requests refuse every redirect. Account and metadata bodies are bounded to 8 MiB, server identity to 128 KiB. Sessions are ephemeral, have no cookies or response cache, and bound request/resource timeouts. Network errors are converted to safe app messages.

## Verification boundary

`swift test --package-path packages/PlexKit` runs deterministic protocol/security fixtures without real credentials or Keychain writes. `swift build --package-path packages/PlexKit` validates the selected host compiler. The app integration owner validates actual iOS destinations.

C02.2 validation: **34 tests in 4 suites PASS** on 2026-09-27. Added fixtures cover canonical sections on the verified HTTPS origin with resource-specific authorization, bounded server-token rediscovery/retry, repeated 401/498 without forced account refresh or a new PIN, genuine account-service rejection, and cancellation before actor entry preserving an existing PIN and device/account credentials. The Mac report of sections rejection was inferred from sanitized HTTP sequencing; this packet performs no live-account request, credential access, new authorization or server mutation. Its live recovery result remains **NOT RUN**.

C02.3 adds full-account shared/Home resource fixtures and explicit profile authority boundary tests. Latest Mac evidence reports account/resources HTTP200 but both section paths HTTP401, so C02.2 is not claimed as a live auth fix. Native user-driven profile unlock and its subsequent PMS read remain separate verification steps.

Still unverified or outside this packet: real PIN authorization and refresh; actual server versions, LAN/remote/relay access and permissions; server-specific decoder/profile negotiation; server conversion and lower-quality downloads; live stream/download/range behavior; playback timeline reporting; playlist mutations and durable outbox; smart-playlist occurrence materialization; ratings write/clear semantics; multi-page consistency under equal-count concurrent edits. A successful request creation does not prove decoded playback, downloaded-byte integrity or hardware audio fidelity.
