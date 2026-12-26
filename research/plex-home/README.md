# Plex Home and effective profile authorization

Packet C02.3; public evidence checked 2026-09-27. This packet serves full regular Plex accounts in Plex Home, including a full account protected by a four-digit Home PIN. It does not infer managed-account status from the `restricted` flag. [Source excerpts](SOURCE_EXCERPTS.md) and [retrieval hashes](sources.json) preserve the documentation evidence.

## Confirmed protocol and product facts

- Official Plex support describes regular accounts in a Home, optional profile PIN protection, and PIN prompts on switching or opening a previously protected profile. Automatic sign-in without the profile PIN is an explicit per-app preference; RevAMPed has not implemented that preference.
- Home membership and library access are separate invitations. A full Home member can also have shares from outside that Home. PlexKit resource decoding accepts nonowned servers and uses each returned `accessToken`; it never borrows an owner token for a missing member grant. Existing `includeHttps`, `includeRelay`, and `includeIPv6` flags are the documented discovery flags.
- Official JWT guidance says to use the token in `X-Plex-Token` for PMS requests. Device proof remains part of the modern device authorization and refresh flow. No additional ordinary PMS request device proof or Home/library JWT scope is documented. Documented JWT scope entries select account-profile data.
- No documented JWT-to-legacy exchange was found. `/api/v2/auth/jwk` migrates in the opposite direction; its old token expires after migration refresh. PMS `/security/token` produces same-access delegation tokens for authenticated callers. `/security/resources` requires admin or admin-derived authorization. Neither is a supported route around an unauthenticated PMS rejection.

## Home interoperability evidence and limit

[python-plexapi `myplex.py` at commit `610ffc354e8f705babba0b8c058a1c1c9aab9f9d`](https://github.com/pkkid/python-plexapi/blob/610ffc354e8f705babba0b8c058a1c1c9aab9f9d/plexapi/myplex.py) uses `GET https://plex.tv/api/home/users`, then `POST /api/home/users/{numericID}/switch`, receiving an `authenticationToken`. Its implementation carries a protected profile's PIN in a **query parameter**. That proves neither official long-term support nor form-body parsing.

RevAMPed's explicitly requested adapter sends a PIN **only in a transient HTTPS form body**. There is no query-PIN retry or automatic Home exchange following PMS401. **Live form-body compatibility is NOT RUN by this packet.** A 401/403/422 is the generic `homeUnlockRejected`, not proof of an incorrect PIN or unsupported request encoding. A 404/405/415/501 is reported as unsupported. Native UI must retain a useful retry/locked state; a fixture response does not establish working live unlock.

Directory responses are bounded, reject entity declarations, and require explicit protection metadata. A selected token is verified against the account user endpoint before its profile ID becomes the effective `MediaID.account`. Verification and resource calls use fixed account origins. Server credentials are sent only after the existing HTTPS server-identity verification.

## Authority and restoration

The existing secure device record retains bootstrap account identity, device signing key and bootstrap credentials. Selecting Home mode adds a migration-safe optional `requiresHomeSelection` flag. Profile tokens, profile server grants and submitted PINs are never persisted by this adapter. Safe session metadata contains only authorization account ID, verified profile ID, display name and protection state.

`requireHomeProfileSelection()` invalidates catalog generations, clears verified server endpoints and effective credentials, cancels owned refresh work, and saves lock intent. It fails closed in memory if saving the flag fails. Consumers must show that storage error; cross-launch persistence cannot be claimed after a failed secure write.

`restoredAuthorizationAccountID()` permits a retained account to display the picker without a new device-link PIN. `restoredAccountID()` throws `homeProfileSelectionRequired` while locked. Servers, catalog, playlists, media and artwork all use that effective gate. Selecting the protected bootstrap owner takes the same PIN path as any protected member. Submitted selection failures remain locked; expired effective credentials cannot refresh silently into bootstrap authority. Late resource rejection and old catalog responses cannot invalidate or publish over a newer profile.

**OPEN release gate:** protected-profile offline cold unlock. This initial implementation requires explicit online selection after relaunch. Retaining device authorization is not permission to show the prior protected profile's downloads. Composition must stop playback, cancel transfers/artwork work, and clear prior-profile UI and cache authority before entering selection. The service cannot revoke a request already handed to another subsystem.

## Live server finding and next proof

Mac's sanitized 06:42/06:57 reports show account and resources HTTP200, matching saved account identity, correct token/client headers and server time within 60 seconds. The selected owned server's resource credential equals the account JWT. Both `/library/sections` and `/library/sections/all` return HTTP401 at the verified local HTTPS origin on PMS `1.43.4.10903-e5521bd8c`. Home discovery returns HTTP200; no switch result was available for this packet.

Canonical section-path correction is retained but did not resolve that live rejection. Home PIN protection does not establish why PMS rejected the JWT. The bounded next proof is an explicit user-selected native profile unlock, verified returned identity, selected-profile resources, and one canonical sections read. Report only status and counts; never PINs, tokens, credential URLs or raw server logs. No automatic repeated device authorization or legacy downgrade is justified by current evidence.

## Validation

`swift test --package-path packages/PlexKit` exercises synthetic protocol fixtures without live credentials or Keychain access. C02.3 includes cold gates for every read/authorization entry point, protected owner selection, exact ASCII PIN validation, secret persistence and query checks, denial/unsupported responses, wrong verified identity, cancellation and overlapping selection, expired profile authority, stale catalog/resource responses, malformed directory input, shared full-account resources and secure-write failure.

Native app build and user-driven live profile selection belong to the platform owners. Tests establish these implementation boundaries, not live Plex compatibility or release completion.
