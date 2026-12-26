# Toolchain baseline

Observed locally on **2026-09-27**. This is environment evidence, not a claim that app code has been compiled or tested.

| Item | Observed value |
|---|---|
| Working directory | `/Users/terry/RevAMPed` |
| Host architecture | `arm64` |
| Host OS | macOS **27.2**, build **26B5091g** |
| Selected developer directory | `/Applications/Xcode-beta 2.app/Contents/Developer` |
| Xcode | **27.0**, build **27A5252f** |
| Swift | **6.4**, `swiftlang-6.4.0.33.1`, `clang-2100.3.33.1` |
| iPhoneOS SDK | **27.0** |
| iPhoneSimulator SDK | **27.0** |
| macOS SDK | **27.0** |
| iOS simulator runtimes | **26.5** (`23F77`); **27.0** (`24A5423a`); **27.0** (`24A434`) |
| iOS 27.2 runtime | Not present in the reported installed runtimes |
| Requested release targets | iOS **27.2**, macOS **27.2** |

## Interpretation

- macOS 27.2 runtime validation can take place on this host, once the Mac app exists.
- SDK 27.2-specific declarations have not been verified. An OS version does not establish the SDK version.
- No iOS 27.2 simulator or physical iPhone was established by this inspection.
- There are two iOS 27.0 runtime entries. Select a known available simulator by exact device UUID and record the runtime/build; do not use an ambiguous name-only destination.
- Xcode project settings must distinguish final deployment requirements from provisional build/test configurations. If a 27.0-compatible development target is needed for available simulators, make it explicit and separate from the 27.2 release configuration. Never silently lower the requested final target.
- Do not set an invented `SDKROOT` such as an unavailable `iphoneos27.2`. Discover installed SDK identifiers. Verify supported deployment-target settings through a real build.
- An iOS 27.2 release gate remains open until it is exercised on an appropriate runtime/device. Recheck the toolchain when the available installation changes.

## Reproduction commands

```sh
xcode-select -p
xcodebuild -version
xcodebuild -showsdks
xcrun swift --version
xcrun simctl list runtimes
xcrun simctl list devices available
sw_vers
```

Tool access is also evidence-based: this session had command-line execution, not a verified live Xcode MCP connection. Use MCP only if the running environment actually exposes it. `xcodebuild`, `xcrun`, and Instruments tooling are legitimate fallbacks; do not claim GUI interaction from a CLI build.

## Things not inspected yet

Apple developer-team membership, signing certificates, CarPlay entitlement/profiles, connected iPhones, external DACs, real CarPlay hardware, Plex account/server details, and the user's library have not been queried or changed. Their absence from this report is not proof of availability or unavailability.
