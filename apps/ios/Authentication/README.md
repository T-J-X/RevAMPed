# Plex Home profile interface

`HomeProfileView(model:contextID:)` appears only in Settings → Connected Services. The five tabs and explicit device-library selection stay available while a profile is locked. AppModel clears or hides the previous profile’s content before setting `requiresProfileSelection`. Dismissing Settings leaves that lock in place. These views do not own authentication or cache access.

The chooser uses safe `PlexHomeMember` metadata and explicit Select/Unlock actions. Protected profiles open a native SecureField form. An exact four-ASCII-digit validator enables submission; unsupported characters are rejected rather than transformed. The secure field clears immediately on submission and on cancellation, leaving the scene active state, dismissal, or successful authorization. The PIN is only passed in memory to `AppModel.unlockHomeProfile`; this layer never persists, prints, copies or places it in a URL. Clearing a Swift String is not a guarantee of cryptographic memory zeroization.

Every pending selection has a cancellable view-owned task and checks cancellation before entering the model. Cancellation calls the model only while the gate is still required; successful selection can continue its account restoration after the gate disappears. The model must independently invalidate/cancel obsolete network generations. Unlocking requires server authorization, including for previously downloaded music; there is no local PIN verification fallback.

Use native sheet/form controls and the shared Prism background. The chooser bounds width on iPad; row controls stack at accessibility text sizes, names wrap, and frequent buttons have at least a 44 pt touch height. No custom glass stacking, ambient animation or synthetic profile identities are introduced.

## Integration

- Add `apps/ios/Authentication` to the app target, excluding `Tests` and `README.md` from app sources/resources.
- Import `PlexKit` at the composition layer for the declared facade; this directory imports it itself.
- Keep the Settings navigation stack outside the library identity boundary. Reset the music stacks, player, queue and protected profile controls when the profile or library changes. Only an explicit unlock through AppModel may reveal that person’s music. Use the current library presentation ID to fence cancellation of old PIN attempts.
- The backend remains responsible for sanitized `profileError`, retries, server reachability, account isolation and revocation.

## Historical validation before the cloud navigation change

Skill integrity: 29 vendored skill trees verified. The three Swift source files pass frontend parsing and isolated iOS 27 simulator typechecking with Swift 6 strict concurrency and warnings as errors. That check uses the actual DesignSystem module and a temporary declared-facade/PlexHomeMember stub; it is not an integrated app build. The standalone validator check passes 13 synthetic cases, including non-ASCII numeral rejection, whitespace/control characters and exact length.

```sh
cp apps/ios/Authentication/Tests/HomePINValidationChecks.swift.fixture /tmp/revamped-home-pin-checks.swift
swiftc -swift-version 6 apps/ios/Authentication/HomePINValidation.swift /tmp/revamped-home-pin-checks.swift -o /tmp/revamped-home-pin-checks
/tmp/revamped-home-pin-checks
```

Integrated compilation, rendered large-type verification, cancellation interaction and live Plex Home unlocking require separate root/backend evidence. Do not use a real PIN in automated fixtures, diagnostics or screenshots.

UI identifiers: `home.profiles`, `home.profiles.reload`, `home.profiles.signout`, `home.profile.pin`, `home.profile.unlock`, `home.profile.back`, `home.profile.error`. Profiles themselves retain their real names as accessibility labels; do not record private Home rosters in public artifacts.
