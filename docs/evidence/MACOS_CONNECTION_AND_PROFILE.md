# Mac Plex connection and Home profile evidence

Date: 2026-09-27. Native host macOS 27.2; Xcode 27.0/SDK 27.0. Shared PlexKit remains owned by the iOS workstream; coordination is in `docs/MACOS_COORDINATION.md`.

## Observed live connection

The user's Plex Web screenshot shows a populated Music library with 218 albums on PLEX_ATLAS. An empty server/library is not an explanation for the app's failure.

The Mac preserves its linked account after a server denial. Rebuilt app restoration was observed without another browser authorization. The selected server is now an actionable current-server retry rather than a disabled row. These UI changes do not resolve the server rejection.

An isolated native probe under `.build/macos-auth-probe` used RevAMPed's own retained session and the identity-verified secure local origin. It made bounded read-only requests and returned fixed labels, statuses, counts and booleans only. No new PIN, profile switch, remote library mutation or secret output occurred.

At approximately 06:42 local, both `/library/sections/all` and `/library/sections` returned HTTP 401. The selected resource credential was present, JWT-shaped and equal to the account credential. The resource was marked owned. Canonical path correction is therefore not a diagnosed live fix.

At approximately 06:57 local:

| Observation | Result |
|---|---|
| Account service `/api/v2/user` | HTTP 200; identity matched saved principal |
| Resource discovery | HTTP 200; selected resource and access grant present |
| Outgoing PMS token header | Matched the returned resource credential |
| Outgoing PMS client identifier | Matched the registered device identifier |
| Identity-verified secure local `/library/sections` | HTTP 401 |
| PMS response Date | Within 60 seconds of device time |
| Home profile discovery `/api/home/users` | HTTP 200 |

The report's `Home: false` was a comparison of the resource's optional `home` flag. Absence also produced false; it is not evidence that the account lacks Plex Home. No directory names, IDs, response bodies or credentials were exported.

Unauthenticated local PMS identity reported version `1.43.4.10903-e5521bd8c` and claimed status. This version alone does not prove functioning JWT verification. Account authentication works; PMS JWT acceptance and explicit effective-profile access still require qualification.

## Home flow implementation and limits

The user requests their own PIN-protected Plex Home profile. The four-digit Home PIN is distinct from the browser device-link code. The app must not automatically exchange profiles following PMS 401 or borrow another family member's identity.

The shared C02.3 contract separates retained device/bootstrap authorization from the selected profile's in-memory credential. A successful switch verifies the effective account identity before changing the scoped library. Home mode remains locked on cold launch. Offline protected-profile unlocking remains OPEN.

Mac presentation has profile cards, a native secure field, sanitized errors, retry and cancellation. A singleton window is shared by library, Settings and command search. Closing a pending attempt cancels it; stale completion cannot update visible identity. Playback and prior-profile projections must clear before selection; durable scoped data remains stored for later authorized restoration.

## Validation status

- PASS: isolated diagnostic native build (`artifacts/macos/build-auth-probe.log`) and observations above.
- PASS: standalone strict Swift 6/macOS SDK typecheck for `MacPlexProfilePicker.swift`.
- IN PROGRESS: shared Home adapter fixture validation and integrated Mac build/presentation.
- NOT RUN: real profile PIN submission/unlock, selected-profile library browsing or playback.
- OPEN: native 27.2 deployment build with the installed SDK, which supports deployment targets only through 27.0.x.

Do not interpret a UI implementation, successful Home discovery or a provisional build as successful protected-profile playback.
