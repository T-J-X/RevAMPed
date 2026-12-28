# PP00 — delegated worker build baseline

Recorded **2026-09-30**, workspace `/Users/terry/Documents/ChatGPT/RevAMPed`.

Worker: `/root/polish_orchestrator/polish_worker_pp00`, delegated by `/root/polish_orchestrator`. This is an agent identity, not a newly created user-owned sidebar chat. Requested configuration: GPT-6.1 Sol / Ultra / Fast; delegated model and effort were `gpt-6.1-sol` / `ultra`, with the host exposing the priority service tier.

## Scope and ownership

This bounded packet verifies current provisional compilation. The worker owns only this report, [iOS build log](../../../artifacts/handover-current-ios-build.log), [Mac build log](../../../artifacts/macos/handover-current-build.log), and the isolated derived-data directories below. Source, project configuration, skills, main handover and assignment queue were read-only. No project generation, fixes, commits, reset, clean, stash, app launch, simulator boot, UI driving, playback, credentials or live Plex requests occurred.

Read root/platform `AGENTS.md` and skill routing, the production handover, active queue, iOS handover audit and toolchain baseline. Activated project-local `swift-development`, `swiftui-specialist` and `swiftui-whats-new-27` entrypoints. Inspected both build wrappers and `bootstrap_skills.py` before execution. The wrappers invoke `xcodebuild` directly; no project-regeneration/launch phase or custom shell build phase was found. The six shared package references are local.

## Results

| Check | Result | Exact scope |
| --- | --- | --- |
| `python3 scripts/bootstrap_skills.py --check` | **PASS**, exit 0 | `OK: 29 skill trees match the lock (offline verification).` No skill changes. |
| Current iOS `Provisional27` build | **PASS**, exit 0 | Compile/link/local-sign app and embedded widgets for arm64 iOS 27.0 Simulator. No tests or installation. |
| Current Mac `Provisional27` build | **PASS**, exit 0 | Compile/link/local-sign native app for arm64 macOS 27.0. No launch or tests. |
| Selected source/build-input fingerprint before versus after builds | **PASS** | 116 selected files; identical aggregate SHA-256 stated below. |
| ArtworkKit fixture suite | Retained **PASS**; **NOT RERUN** | The [September audit](../IOS_POLISH_HANDOVER_AUDIT_2026-09-30.md) reports 27 tests in two suites. The original `artifacts/handover-artwork-tests.log` was absent from the December recovery. Fixture evidence only. |
| iOS/Mac `Release27_2` builds | **NOT RUN** | Outside this provisional startup packet. Available SDKs are 27.0. |
| iOS 27.2 simulator qualification | **BLOCKED** | No installed iOS 27.2 runtime was listed. Physical device availability was not inspected. |
| App/runtime/physical qualification | **NOT RUN** | No visual, accessibility, audio, live authentication, playlist, offline, system-surface, CarPlay or distribution proof. |

Both build logs contain `** BUILD SUCCEEDED **` and recorded exit code 0. No Swift/source errors occurred. These results establish current provisional compilation; they do not establish production readiness or live Plex success.

## Exact toolchain and destination

Observed around **2026-09-30T05:46:22Z**:

| Item | Current observation |
| --- | --- |
| Selected developer directory | `/Applications/Xcode-beta 2.app/Contents/Developer` |
| Xcode | 27.0, build `27A5252f` |
| Swift | 6.4; `swiftlang-6.4.0.33.1`, `clang-2100.3.33.1`; driver 1.168.6 |
| Host | arm64 macOS 27.2, build `26B5091g` |
| Installed relevant SDKs | `iphoneos27.0`, `iphonesimulator27.0`, `macosx27.0` |
| Available iOS runtimes | 26.5 (`23F77`), 27.0 (`24A5423a`), 27.0 (`24A434`) |
| iOS destination | iPhone 18 Pro, `523617F4-0F62-4ABD-9A85-7D67D024E2B3`; available and **Shutdown** before and after builds |
| Device runtime metadata | `com.apple.CoreSimulator.SimRuntime.iOS-27-0`, runtime policy `System` |
| Mac destination | `platform=macOS,arch=arm64` |

The duplicate iOS 27.0 runtime entries share the reported identifier. This compile-only packet records the exact device UUID and SDK/compiler target; it does not assign a runtime build to an unexecuted app session. Both app compiler logs use `-swift-version 6`. Project settings retain `SWIFT_STRICT_CONCURRENCY = complete`; iOS app settings retain explicit `nonisolated` default isolation. Provisional deployment targets remain 27.0, separate from the requested 27.2 release configurations.

Environment commands actually run: `date -u '+%Y-%m-%dT%H:%M:%SZ'`, `xcode-select -p`, `xcodebuild -version`, `xcodebuild -showsdks`, `xcrun swift --version`, `sw_vers`, `xcrun simctl list runtimes -j`, `xcrun simctl list devices available -j`. Read-only Python parsed simulator metadata and selected-file hashes.

## Commands and timing

The wrappers use shared default build directories, so their exact `xcodebuild` equivalents were run with the assigned isolated directories. Working directory was the workspace above. Python `subprocess.run` invoked these argument lists, captured combined stdout/stderr in the assigned logs, and recorded UTC timing plus the actual subprocess exit code. No pipe obscured the build result.

```sh
xcodebuild -project RevAMPed.xcodeproj -scheme RevAMPed-Provisional27 -configuration Provisional27 -destination 'platform=iOS Simulator,id=523617F4-0F62-4ABD-9A85-7D67D024E2B3' -derivedDataPath artifacts/handover-current-ios-derived-data CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- build

xcodebuild -project /Users/terry/Documents/ChatGPT/RevAMPed/apps/macos/RevAMPed.xcodeproj -scheme RevAMPedMac -configuration Provisional27 -destination platform=macOS,arch=arm64 -derivedDataPath /Users/terry/Documents/ChatGPT/RevAMPed/artifacts/macos/handover-current-derived-data build
```

| Build | Start UTC | Finish UTC | Elapsed | Exit |
| --- | --- | --- | --- | --- |
| iOS | `2026-09-30T05:48:57.226339Z` | `2026-09-30T05:49:17.235223Z` | 20.008884 seconds | 0 |
| Mac | `2026-09-30T05:48:57.226378Z` | `2026-09-30T05:49:18.536333Z` | 21.309955 seconds | 0 |

## Diagnostics and claim limits

First iOS diagnostic, [log line 714](../../../artifacts/handover-current-ios-build.log):

```text
/Users/terry/Documents/ChatGPT/RevAMPed/packages/DesignSystem/Sources/DesignSystem/Resources/Prism.xcassets: warning: Could not get trait set for device iPhone19,2 with version 27.0
```

The compiler provided an asset-catalog path, **no source line number**. A second identical warning names `apps/ios/Resources/Assets.xcassets`, at log line 2188. Total: **0 errors, 2 warnings**. This does not establish correct device-specific asset rendering; runtime inspection remains required.

Mac: **0 errors, 0 `warning:` diagnostics**; first source diagnostic is **NONE**. Both builds use `Sign to Run Locally`. Mac ad-hoc signing/hardened-runtime build evidence is local compilation evidence only, not distribution signing, notarization, entitlement or physical-device qualification.

## Source-audit confirmations

These are current-source confirmations, not behavioral passes:

- iOS `ListeningViews.swift:81` and `PlayerViews.swift:72` use `PrismArtworkField`. The player still requests `.preferredColorScheme(.dark)` at line 84; appearance/accessibility review remains open.
- iOS `AppModel.swift:147` checks Home selection before restoring scoped data; the subsequent migration branch requires selection when retained authorization has no active profile. Mac `MacAppModel.swift:106` startup still calls `restoredAccountID()` without the equivalent explicit migration branch. Neither protected live unlock nor secure offline cold launch was tested.
- Mac's shared EQ facade (`MacAppModel.swift:83`) and native backdrop (`MacEqualizerWindowAppearance.swift:18`, `.hudWindow`, with `.behindWindow` at line 19) exist. Their real appearance, interaction and physical DSP output were not exercised.
- `MacVisualizerView` remains a source declaration (`MacVisualizerView.swift:9`) with no caller found under Mac Sources. The Mac project has one app target; no Mac widget target was established. Compilation does not close those integration gates.
- The fresh iOS build produces and embeds `RevAMPedWidgets.appex`; installed widget actions and system-surface behavior remain **NOT RUN**.

## Source/build identity and retained products

Git reports **no commits yet on `codex/ios-foundation`**, with implementation trees untracked. No repository checkpoint was created by this packet.

Before/after selected input fingerprint: **116 files**, SHA-256 `053349e2a5e36f2c17b7b853287f76a33803d3fad9c85e91a4b25aad0698b863`. Selection covers files under `apps/ios`, `apps/macos/Sources`, and `packages` with suffixes `.swift`, `.h`, `.c`, `.m`, `.mm`, `.plist`, `.xcassets`, `.metal`, `.entitlements`, `.json`, `.wav`, excluding `.build`, `.swiftpm`, `xcuserdata`, plus both project files, `project.yml` and both build wrappers. Sorted relative paths are hashed as path + NUL + raw per-file SHA-256 + newline. This is a selected-code fingerprint, **not a complete release identity or full asset manifest**.

| Product within owned derived data | SHA-256 |
| --- | --- |
| iOS `Build/Products/Provisional27-iphonesimulator/RevAMPed.app/RevAMPed` | `1f0288774196afc9b004a0e304bb021e2f867be12f2acb64402fbb201360acf9` |
| iOS implementation `RevAMPed.app/RevAMPed.debug.dylib` | `0f662d71c3ec9f7db0207c4e8e1a25b01c202dfe273e9ec67f6f58440ce40913` |
| Embedded `RevAMPedWidgets.appex/RevAMPedWidgets` | `3613ff0d891f2087bef8febae9a8d4428ac06fb8a78f2d6caa0f46f86def91ca` |
| Mac `Build/Products/Provisional27/RevAMPed.app/Contents/MacOS/RevAMPed` | `57252d6ececfc79fe901aff546daee8024dac0b254b46fedb0aba185be9b0dde` |

Derived-data roots: `artifacts/handover-current-ios-derived-data` and `artifacts/macos/handover-current-derived-data`. These contain runnable entrypoints for a separately assigned runtime driver; this worker did not launch them.

## Handoff

Changed paths are limited to the two assigned build logs, this report and isolated generated build outputs. Parent orchestration independently reviewed both logs. Source edits, further suites, target-runtime qualification and UI driving require their own ready packet/owner. The next independent work remains ownership reconciliation and protected-profile stage/migration correction, with bounded native visual implementation proceeding through its separate lease. All complete first-release feature and physical/runtime gates remain open until their required evidence exists.
