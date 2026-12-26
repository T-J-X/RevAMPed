# Mac foundation environment — 2026-09-27

Status: environment PASS; application/runtime qualification pending. No release completeness claim.

| Field | Observed |
|---|---|
| Checkout | `/Users/terry/Documents/ChatGPT/RevAMPed` (uncommitted initial pack) |
| Host | arm64 macOS 27.2, build 26B5091g |
| Developer directory | `/Applications/Xcode-beta 2.app/Contents/Developer` |
| Xcode | 27.0, 27A5252f |
| Swift | 6.4, swiftlang-6.4.0.33.1, clang-2100.3.33.1 |
| Build SDK | macOS 27.0 |
| Requested release minimum | macOS 27.2 |
| Provisional27 development minimum | macOS 27.0; executes on this 27.2 host |
| Release27_2 minimum | macOS 27.2; uses installed SDKROOT=macosx |
| Application bundle | com.terry.RevAMPed.mac, version 0.1 (1) |
| Local signing | Ad hoc, App Sandbox, outbound network client; no distribution identity assumed |
| Tool access | CLI available; no Xcode MCP or cross-chat tools exposed |

Commands actually run: `xcode-select -p`, `xcodebuild -version`, `xcodebuild -showsdks`, `xcrun swift --version`, `sw_vers`, native architecture/destination discovery, `python3 scripts/bootstrap_skills.py --check`, SwiftUI typecheck with Swift6 strict concurrency at target `arm64-apple-macosx27.2`, `plutil -lint` on the project/plists, and `xcodebuild -list -project apps/macos/RevAMPed.xcodeproj`.

All 29 locked skill trees matched. Native project listing resolved all six local package products and the RevAMPedMac scheme; output retained at `artifacts/macos/project-list.txt`. No existing Xcode project or app source existed at initial inspection; an independent iOS workstream subsequently created shared packages. Ownership was reconciled before Mac agents wrote any shared implementation. See `docs/MACOS_COORDINATION.md`.

SDKSettings lists maximum deployment 27.0.99. The explicit 27.2 SwiftUI typecheck passed, but the release build may report a deployment-range warning; it must be retained, not misreported as a 27.2 SDK build. No presumed 27.2-only APIs are used.

Native screen capture and Accessibility permission preflights returned true. No permissions were changed. Mac UI/physical audio evidence is separate from this environment check. Plex account/server, hardware routes, signed distribution, and paired iOS/CarPlay qualification remain unestablished.
