---
name: revamped-plex-integration
description: Implement or investigate RevAMPed Plex authentication, server discovery, library APIs, ratings, artwork access, and authorized protocol interoperability. Use for Plex adapter work and real-server integration evidence.
---

# RevAMPed Plex integration

Read `docs/PLEX_AND_AUDIO_RESEARCH.md` and the relevant part of `docs/ARCHITECTURE.md` from the repository root. Treat researched observations as dated evidence, not eternal server contracts.

## Establish the actual interface

- Prefer current official Plex docs; compare a pinned open-source client only when it clarifies behaviour. Current research identifies a newer JWT PIN flow. Recheck its signing, refresh and compatibility details rather than copying a legacy token tutorial.
- Record client version, server version, account/permission class, endpoint, request/response schema, and unknowns. Never capture real tokens in fixtures or logs.
- Public API contracts outrank a convenience wrapper's restrictions. The existing research found empty-playlist and duplicate-occurrence mismatches in a third-party helper.
- Scope IDs to account and server. Authorization for one server/host must not leak to another host, redirect, image provider, or account.
- Use system browser sign-in and Keychain. Cancellation, refresh collisions, expiry, revocation and account switching need observable tests.

## Reverse-engineer interoperability, not guesses

When documentation is incomplete, define a specific behavioural question, inspect public source, and use read-only requests or a designated disposable test playlist on the user's authorized server. Capture sanitized requests/responses and compare expected intent with actual state. Do not claim to know Plexamp's internal implementation merely because another client uses a library.

Separate observation, inference, hypothesis and verified capability. A wrapper method, a successful HTTP response, and correct persisted server state are different evidence. Destructive probes do not belong on the user's valuable playlists.

## Adapter boundaries

- Normalize XML/JSON into typed domain values; retain unknown states and partial failures.
- Cancel obsolete search/discovery requests, bound parallelism, paginate, and coalesce refreshes.
- Probe secure direct/remote/relay reachability and preserve a known-good connection; avoid global TLS bypasses.
- Verify read/write permissions and service entitlements. Feature absence gets a useful UI state, not a private-endpoint workaround invented from memory.
- Ratings preserve `nil`/unrated separately from numerical zero. Verify the 0–10 to half-star mapping and clear/reset behaviour before writes.
- Artist imagery uses stable identity, authorized providers, provenance, refresh validators and user override precedence. A refresh attempt cannot guarantee a current portrait.
- Downloads require a proved authorized media delivery path and resumability evidence; an HTTP cache is not an offline feature.

## Done evidence

Provide sanitized fixtures, tested server/version information, expected error states, actual read-after-write evidence for permitted mutations, and remaining capability gaps. Do not label fixture-only integration as live Plex support.
