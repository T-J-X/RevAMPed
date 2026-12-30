# Toolchain baseline

## Current cloud checks · 28–30 December 2026

Use the [active board](POLISH_WORK_QUEUE.md) and [reproduction guide](cloud/README.md). Verify the selected host on each resume. Preserve the original record below as a dated observation.

| Capability | Observed in private Linux cloud |
| --- | --- |
| Apple portable code | x86_64 Linux, Swift 6.4.4 in the existing toolchain, Swift Clang 21, GCC 14.2, Python 3.12.14, plutil, Git 2.56.1, gh 2.46.0 and FFmpeg/ffprobe 7.1.5. Root [resolution](../Package.resolved) pins swift-crypto 4.5.2 and swift-asn1 1.8.1. Use an authorized SwiftPM cache and forced resolution. |
| Apple native | No xcodebuild, xcrun, simctl, Apple SDK, Xcode MCP, Instruments or attached Apple hardware. Parsing, sanitizers and synthetic replays are available. |
| Windows | Cached .NET SDK 10.0.405 and x64 Windows reference packs outside the default PATH. [Cross-build](cloud/WINDOWS_REVIEW.md) and headless tests work. No Windows Desktop Runtime, DPAPI or physical player. |
| Android | JDK 21, cached [pinned inputs](../apps/android/tools/cloud.lock) and JNI toolchain. [Two launch studies](cloud/ANDROID_REVIEW.md) use Robolectric API 35. No installed target device, system Gradle or sdkmanager on PATH. |
| Connectors | The GitHub connector returned the branch and open reviews. The GitHub CLI confirmed the signed commit and tree. Git fetched that exact commit into the existing repository. Private Drive supplied the archive. Library accepts the owner handoff. Use current public provider documentation for capability review. No authorized live Plex connection. A design helper or browser does not provide a native SDK. |
| Skills and workers | [Eleven project skills](../skills.md) checked offline, including three separately pinned audio guides and three experience guides. The curated repository contains no active `.codex` role pack. Use actual host capacity, observed here as the lead plus three concurrent workers, and rotate independent tasks. |

The 30 December session exposed GitHub and Library connectors. Its 221 listed host skills included no dedicated FFmpeg or codec skill. The repository supplies the relevant [project guides](../skills.md#active-cloud-inventory). The public FFmpeg Skill and Music Intelligence documents were reviewed as external references. Neither tool was installed. The Linux FFmpeg build exposed the fd protocol and input byte skipping for the [synthetic route checks](cloud/CODECS.md#reference-routes-for-exact-seeking-and-delivery). No Xcode or FFmpeg MCP was exposed. Use the [project audio skill](../.agents/skills/revamped-audio-fidelity/SKILL.md), installed CLI help and [official FFmpeg references](cloud/CODECS.md#exact-transport-comparison) for the portable matrix. SwiftUI, AVFoundation and physical routes still need an authorized Apple host.

The optional [decoder comparison](cloud/CODECS.md#reproduce-the-four-reports) used a hash-checked FFmpeg 7.1.6 source archive and a private copy of Debian NASM 2.16.03-1. Both remain outside the app and the normal cloud checks. No system installation is needed.

The preinstalled Swift toolchain is outside the default Linux `PATH` here. Set `SWIFT_BIN` to its approved executable directory for this shell, then check the commands the runner will inherit.

```sh
case "$SWIFT_BIN" in
    /*) test -x "$SWIFT_BIN/swift" || exit 1 ;;
    *) echo "Set SWIFT_BIN to an absolute toolchain bin directory." >&2; exit 1 ;;
esac
export PATH="$SWIFT_BIN:$PATH"
for tool in swift swiftc clang plutil gcc python3 git ffmpeg ffprobe; do
    command -v "$tool" || exit 1
done
```

Run `swift --version`, `clang --version`, `gcc --version`, `python3 --version` and `python3 -B scripts/bootstrap_skills.py --check-project` before a portable wave. Keep the full historical failure counts in private evidence. Missing packages or permission to a provider must not trigger an unreviewed install, sign-in or paid fallback.

### Native acceptance on a suitable authorized cloud host

Run `xcodebuild -version`, `xcodebuild -showsdks` and `xcrun simctl list devices available`. Set `REVAMPED_SIMULATOR_ID` to the selected installed simulator UUID. Use one private configuration per test target. The build scripts print a new DerivedData directory outside the checkout for each invocation. To choose its parent, set `REVAMPED_DERIVED_DATA_ROOT` to an existing absolute directory outside the checkout.

| Journey | Entry point and evidence |
| --- | --- |
| iPhone and iPad | Run `scripts/build-ios.sh build` and `scripts/build-ios.sh test` with the provisional 27.0 scheme on each selected simulator. Inspect `Test.xcresult` in the printed test directory. Check the executed cases against the [navigation suite](../apps/ios/Tests/NavigationTests.swift), currently 15 methods. A filtered repeat such as `scripts/build-ios.sh test -only-testing:RevAMPedUITests/NavigationTests/testUnauthenticatedDestinationsRemainReachable` covers only that case. |
| Mac | Run `scripts/build_macos.sh Provisional27` on ARM. Quit any running copy of RevAMPed, including a process with no open windows. Paste the single `export REVAMPED_MAC_DERIVED_DATA=…` line from the successful build into Bash and run `scripts/run_macos.sh Provisional27`. Verify the running executable belongs to that directory. Check the [desktop journeys](cloud/MACOS.md#native-gates-remain-open). The Mac scheme has no testables. Record the build and observed behavior separately. |
| CarPlay and audio | Use the [CarPlay checks](cloud/CARPLAY.md) and [boundary tests](cloud/BOUNDARY_REVIEW.md). Keep entitlement, scene, physical vehicle, Lock Screen, VoiceOver and captured audio evidence separate. The 27.2 build, signing and distribution gates remain open. |

`python3 -B tests/verify-native-launchers.py` checks arguments and output isolation with stand-ins for `xcodebuild` and `open`. No Apple SDK or hardware is used. See [acceptance](ACCEPTANCE.md).

## Historical Mac host · September 2026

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
