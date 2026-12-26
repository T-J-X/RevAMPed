# macOS consumer review of shared PlexKit

Reviewed 2026-09-27, read-only against the actively authored iOS-owned package. No shared sources or tests were edited. File/line references describe the snapshot read, not a frozen commit. Scope: `Credentials.swift`, `SecureTransport.swift`, `WireModels.swift`, and the subsequently published `PlexClient.swift`. No account credentials, PINs, or private server responses were accessed.

## Findings

### P2 — A stable count does not establish a consistent paged playlist snapshot

- **Location:** `packages/PlexKit/Sources/PlexKit/PlexClient.swift:398` (`allMetadata`) and `:160` (`playlistEntries`).
- **Trigger:** Another client reorders a playlist without changing its occurrence count while RevAMPed fetches multiple pages. For example, page one is read as `[A,B]`; the other client changes the playlist from `[A,B,C,D]` to `[B,A,D,C]`; page two then arrives as `[D,C]`.
- **Consequence:** RevAMPed returns `[A,B,D,C]`, a combination that was neither the old nor the new order. Total count and unique occurrence IDs both pass. The API/documentation calls this authoritative, and a consumer cannot tell that the result needs reconciliation before becoming the base of edits.
- **Recommended fix:** Add a bounded consistency verification pass for playlist reads, using available update hints plus ordered occurrence identity/order comparison; reject/retry the mixed snapshot when changes are detected. Do not treat `updatedAt` alone as an atomic revision. If consistency cannot be established, retain the last acknowledged snapshot and return an explicit refresh/conflict state.
- **Confidence:** High; source checks only offsets, sizes, totals, and final occurrence uniqueness. No atomic server snapshot is claimed by the documented Plex surface.

### P2 — Sanitize resource paths before they enter Codable metadata

- **Location:** `packages/PlexKit/Sources/PlexKit/WireModels.swift:122` and `:137` (`PlexWire.track`).
- **Trigger:** A metadata response contains a `Part.key` or `thumb` value with a credential-bearing query, for example `/library/parts/1/file?X-Plex-Token=fixture-secret`, or an absolute URL with user information. `identifier` only checks length/control characters; artwork is copied without even that validation.
- **Consequence:** The value is accepted into `MediaPart.path` or `Track.artworkPath`. Both are members of Codable domain values intended for catalog/queue persistence, so the normalizer can move a credential from a wire response into ordinary on-disk metadata. `SecureOrigin.resolve` rejects secret query parameters at fetch time, but that occurs after the persistence boundary. It also makes such a track appear available until loading fails.
- **Recommended fix:** Introduce a resource-path normalization boundary before constructing domain values. Reject credential query parameters, user information and fragments; constrain media keys to server-relative paths and explicitly classify any supported external artwork URL. Keep authenticated URLs solely in short-lived authorization values. A sanitized fixture should prove that neither `Part.key` nor artwork can introduce credentials into an encoded Track.
- **Confidence:** High; reproduced against the compiled package with synthetic metadata. `JSONEncoder().encode(track)` retained the fixture secret in ordinary metadata. No live server response with this shape was observed.

### P2 — Preserve an explicit zero rating separately from missing ratings

- **Location:** `packages/PlexKit/Sources/PlexKit/WireModels.swift:126` (`PlexWire.track`), with the same representational restriction in `packages/RevAMPedDomain/Sources/RevAMPedDomain/Models.swift` (`Rating`).
- **Trigger:** Plex returns a present numeric `userRating` of `0`.
- **Consequence:** The mapper produces `nil`, making zero indistinguishable from an absent/unrated field. This contradicts the repository's explicit nil-versus-zero rating invariant and prevents a read/modify/write path from preserving the wire state faithfully.
- **Recommended fix:** Coordinate the shared Rating contract with its owner so `0...10` can be represented while absence remains `nil`; preserve zero in the normalizer. Keep any server-version-specific interpretation of zero or reset values explicit and separately qualified.
- **Confidence:** High; a compiled-package fixture with a present `userRating: 0` returned `track.rating == nil`. Actual owner-server clear/reset behavior remains NOT RUN; the official rate schema permits 0–10, while the pinned helper's `-1` reset is a separate compatibility question.

## Resolved during review

The initial sign-in cancellation/overlapping-begin finding is **resolved in source** on reinspection: `PlexClient.swift:44` creates a separate `signInGeneration`, `:50` checks it after PIN creation, and `:100`/`:233` invalidate it on cancellation/sign-out. This prevents a cancelled or superseded begin from publishing a late PIN. A regression test of those interleavings has not yet been observed; do not forward the original issue as still open.

## Review limits

The observed transport refuses redirects, validates HTTPS origins and maps underlying URLSession failures to messages without raw request URLs. The credential store restricts queries to RevAMPed's own service/account and stores the device key and session in a non-synchronizing Keychain item. The client verifies initial account identity through the authenticated HTTPS user endpoint, coalesces token refresh work, uses resource-specific credentials, and checks an account generation before accepting most suspended results. These observations are source inspection, not runtime security qualification. JWT expiry parsing is explicitly an unverified scheduling hint rather than a claim of cryptographic signature verification.

## Validation actually run

- **PASS:** `swift build --package-path packages/PlexKit --scratch-path /tmp/revamped-macos-plex-review-build` on the macOS host. Isolated scratch output avoided the package owner's build directory.
- **PASS (reproduction):** A temporary synthetic fixture executable imported the compiled package with `@testable import PlexKit`, normalized a Track, then encoded it with JSONEncoder. Output: `encoded_metadata_contains_fixture_secret=true` and `present_zero_rating_becomes_nil=true`. The fixture used only the literal string `fixture-secret`, with no network or Keychain operation. Shared test/source files were not changed.
- **NOT RUN:** Package test suite (test sources were not yet published at this pass), controlled playlist concurrent-edit reproduction, and live Plex authentication/server requests.
