# macOS App Intents — U05-M evidence

Date: 2026-09-27. Owner: `foundation_audit`; integration owner: root.

## Implemented catalog

[MacPlaybackIntents.swift](../../apps/macos/Sources/Integrations/MacPlaybackIntents.swift) declares three native app actions and three App Shortcuts:

| Intent type | Action | Unavailable behavior |
|---|---|---|
| `MacPausePlaybackIntent` | Set the existing listening session to paused | Throws a localized error when no current queue occurrence exists |
| `MacResumePlaybackIntent` | Request resume through the existing playback controller; already playing/preparing is a no-op | Throws a localized error when no current queue occurrence exists; dialog reports a request rather than claiming audible output |
| `MacNextTrackIntent` | Advance the existing queue using the current occurrence as a precondition | Throws localized errors for no current track, changed occurrence, or no following entry |

Each declared phrase includes the framework's application-name token and has a short title and SF Symbol. These are source catalog declarations. No spoken phrase, Siri recognition, Spotlight indexing, or installed Shortcuts invocation has been verified by this packet.

## Execution and dependency contract

All actions declare `supportedModes = .foreground` and `allowedExecutionTargets = .main`. They execute in the main application process and use `@Dependency private var model: MacAppModel`. Only `perform()` is isolated to `@MainActor`; the intent types are not. No action creates a player, queue, account, or mutable singleton.

The app initializer must register the same model instance that is assigned to its `@State` property:

```swift
import AppIntents

init() {
    let appModel = MacAppModel()
    model = appModel
    AppDependencyManager.shared.add(dependency: appModel)
}
```

Root owns this glue in `RevAMPedMacApp.swift`. Registration must remain in app initialization, before an intent can resolve the dependency; moving it into view appearance risks a fatal unregistered-dependency access on a cold invocation. No separate extension target is required for this app-hosted catalog. The Xcode target's synchronized `Sources` group includes the integration source.

`MacAppModel` supplies `intentPause() async throws`, `intentResume() async throws`, and `intentNext(expectedCurrentEntryID: UUID) async throws`. All are main-actor methods on the existing app authority. Its `MacPlaybackActionError` receives `CustomLocalizedStringResourceConvertible` conformance in the integration source, because `LocalizedError` alone does not establish useful App Intents error presentation.

The actions await existing app startup, check task cancellation before dispatch, and reject a missing current track. Pause and resume set a desired state rather than toggling. Next validates the captured occurrence and following-entry availability before changing the queue. There are no parameter prompts, foreground-continuation requests, or `restartPerform` calls after any command.

`start()` stores one startup task and all callers await its completion. This prevents a cold foreground intent from seeing an empty queue while a library window is still restoring the same listening session. Independent read-only review identified the original early-return race; the shared-core owner corrected it and the final source was reinspected.

The next-entry precondition fences a stale command; it is not a durable invocation identifier. Arbitrary replay of a newly constructed Next intent is a new relative command and can advance again. Exactly-once behavior across process failure is not claimed. Future intents that introduce prompting/restart paths or remote writes must carry durable command identity before committing those effects.

## Verified SDK declarations

Observed toolchain: Xcode 27.0 (`27A5252f`), Swift 6.4, macOS SDK 27.0, arm64 macOS 27.2 host (`26B5091g`). Release target remains 27.2; the SDK evidence is specifically 27.0.

Verified the public macOS interface at:

```text
/Applications/Xcode-beta 2.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX27.0.sdk/System/Library/Frameworks/AppIntents.framework/Versions/A/Modules/AppIntents.swiftmodule/arm64e-apple-macos.swiftinterface
```

| Declaration | Interface lines | Observed availability |
|---|---|---|
| `AppIntent.supportedModes` | 3106–3107 | `anyAppleOS 26.0` |
| `IntentModes.foreground` | 3249–3259 | `anyAppleOS 26.0` |
| `AppIntent.allowedExecutionTargets` | 3111–3112 | `anyAppleOS 27.0` |
| `IntentExecutionTargets.main` | 3570–3578 | `anyAppleOS 27.0` |
| `AppDependencyManager.add` | 340–349 | macOS 13.0 and later; dependency must be Sendable |
| `AppShortcutsProvider` | 10727–10737 | macOS 13.0 and later |

These declarations support the Mac implementation directly. No iOS-only execution type, deprecated `openAppWhenRun`, or private symbol is used. The app's main-actor model is safely transferable as the dependency. This packet does not add entities or widget configuration intents; the routed entity/configuration guidance was read to avoid using those types as action services.

## Validation and remaining gates

- **PASS:** `python3 scripts/bootstrap_skills.py --check` — all 29 vendored skill trees match the lock.
- **PASS:** `xcrun swiftc -swift-version 6 -strict-concurrency=complete -target arm64-apple-macosx27.0 -typecheck` against the actual integration source and a temporary minimal model-contract stub. This validates the installed App Intents signatures, localization conformance, Sendable/actor checking, and shortcut-builder syntax. It does not prove full app linkage or system invocation.
- **PASS, static:** independent bounded contract review of app dependency registration, process/actor execution, localized no-current/end-of-queue errors, and shared startup awaiting. Runtime proof remains separate.
- **PASS, integrated build:** root ran `scripts/build_macos.sh` (`Provisional27`, deployment 27.0, actual SDK 27.0) and launched the resulting `.app` on macOS 27.2. [Build log](../../artifacts/macos/build-provisional.log) records `ExtractAppIntentsMetadata` for `RevAMPedMac` and `BUILD SUCCEEDED`. This compiles the real model and packages, rather than the isolated contract stub.
- **PASS, metadata extraction:** [parsed app artifact](../../artifacts/macos/app-intents-metadata.json) records all three intent action types and all three App Shortcuts, generated by Xcode tools `27A5252f`. Artifact inspected by this packet. Extraction establishes declarations, not invocation or Siri recognition.
- **NOT RUN:** invocation of any action from installed Shortcuts/Siri. The running app's successful launch does not close this gate.
- **OPEN:** install/register the built app and confirm all three actions appear in Shortcuts; invoke each against a real existing listening session and compare the same queue in multiple app windows.
- **OPEN:** cold invocation with no queue, end-of-queue, stale occurrence, paused/playing/preparing states, cancellation, offline unavailable audio, revoked authentication, and account changes through actual system entrypoints.
- **OPEN:** invoke the declared App Shortcuts through supported Siri/Spotlight surfaces and record observed recognition/dialog behavior. Source phrase extraction alone is insufficient.
- **OPEN, FE13:** broader required listening/library automation needs a defined entity catalog, stable account/server identities, authenticated/offline resolution, and ambiguity evidence. The three current playback actions are an implemented subset of FE13, not its completion.

Skills used: local Swift development, App Intents specialist, and App Intents SDK 27 guidance; routed execution, dependencies, entities, configuration intents, results/errors, shortcut phrases, and execution-mode references. No signing, entitlement, publishing, or remote-library mutation was performed in this packet.
