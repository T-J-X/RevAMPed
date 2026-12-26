# Native system integrations — U05.1

These sources implement app-side command routing and native presentation. They do not establish Siri activation, installed widget behavior, a CarPlay entitlement, or physical vehicle qualification.

## Composition

In `App.init`, configure `IntegrationBridge.shared` with current-account closures and call `registerAppDependencies()` before an intent can resolve its `@Dependency`. Every command must reach the existing playback coordinator. `isAuthorized` means the current local library scope is permitted, including an authorized offline session; it must not require a successful network request.

Supply the optional `ensureReady` closure with the app's coalesced async local-store restoration. Commands and entity queries await `bridge.prepare()` before inspecting authorization or resolving music. Do not depend on the first SwiftUI view's `.task` for a cold Shortcuts launch. Restoration must preserve account epochs and must not silently start playback.

The `IntegrationTrack` and `IntegrationPlaylist` identifiers must encode stable account/server/library identity, without credentials. The bridge checks a selected identifier against the current catalog again before invoking its command. The app must also cancel or invalidate an in-flight prepare operation when the account changes. Pausing and resuming are explicit commands, never a toggle. The app closure must throw on a failed operation instead of returning false success.

Call `notifyLibraryChanged()` after catalog, downloads, playlist, authorization, or queue changes. This updates an attached CarPlay scene without polling the playhead. After catalog, playlist, or account changes also call `RevAMPedShortcuts.updateAppShortcutParameters()` to refresh dynamic shortcut choices. Queries expose only the current authorized catalog and bounded suggestions.

## App Intents

Six App Shortcuts are declared: play a track, play a playlist, resume, pause, next track, and open the offline library. `perform()` explicitly awaits the main-actor bridge. Every intent declares foreground execution and the main app execution target, because it operates on that process's queue and navigation. No App Intent source is compiled into the widget extension. These type names, entity IDs, and phrases form a persistent contract for saved Shortcuts.

The installed SDK declares `supportedModes`/`.foreground` at iOS 26 and `allowedExecutionTargets`/`.main` at iOS 27. The provisional target is iOS 27.0; the final iOS 27.2 gate remains separate.

## CarPlay target configuration

The app Info.plist scene manifest must contain the following configuration under `UIApplicationSceneManifest` → `UISceneConfigurations`:

```xml
<key>CPTemplateApplicationSceneSessionRoleApplication</key>
<array>
    <dict>
        <key>UISceneConfigurationName</key>
        <string>RevAMPed CarPlay</string>
        <key>UISceneClassName</key>
        <string>CPTemplateApplicationScene</string>
        <key>UISceneDelegateClassName</key>
        <string>$(PRODUCT_MODULE_NAME).CarPlaySceneDelegate</string>
    </dict>
</array>
```

The approved audio capability is `com.apple.developer.carplay-audio` with boolean `true`; its use on a device requires Apple's entitlement approval and a matching provisioning profile. A plist or unsigned simulator build cannot grant this entitlement. Do not silently mark the release CarPlay gate complete.

The scene uses `CPTabBarTemplate`, `CPListTemplate`, and `CPNowPlayingTemplate.shared`. Now Playing depends on the app's existing MediaPlayer metadata and remote-command integration. The installed SDK imports the non-navigation disconnect callback as `templateApplicationScene(_:didDisconnectInterfaceController:)`; the shorter `didDisconnect:` spelling does not implement that optional requirement. Browsing currently offers bounded tracks, playlists, and ready offline tracks; rich artwork collections and real head-unit flows remain qualification work.

## Widget target configuration

Embed `RevAMPedWidgets` as a WidgetKit app extension whose sources are only `apps/ios/Extensions/Widgets/`. Its Info.plist uses `NSExtensionPointIdentifier = com.apple.widgetkit-extension`. Register the `revamped` URL scheme in the app and route exact `revamped://downloads` and `revamped://listen` destinations to native navigation. These links carry no account identity, action token, or credentials and do not auto-play music.

The initial widget is an offline-library launch widget for small, medium, and rectangular accessory families. It shows no private account metadata and claims no live playback status. No App Group is currently assumed. Current-track/artwork snapshots, revocation clearing, timeline-budget behavior, and protected-data behavior need a separately configured and tested sharing contract before a now-playing widget can be claimed.

## Evidence

- PASS: locked project skills checked offline with `python3 scripts/bootstrap_skills.py --check`.
- PASS: Swift 6 typechecking against the active iPhoneSimulator27.0 SDK, including `-warnings-as-errors` for bridge/App Intents/CarPlay sources and the widget source.
- PASS: `zsh apps/ios/Integrations/Tests/run-bridge-checks.sh` runs injected command checks on the macOS host for empty queue, offline-only availability, revocation, stale scoped IDs, observer lifetime, and cold restoration before navigation/commands. These tests do not play audio or invoke system intents.
- SDK: Xcode 27.0, build 27A5252f, selected at `/Applications/Xcode-beta 2.app/Contents/Developer`.
- NOT RUN here: app metadata extraction, system invocation, extension installation, physical locked-device audio, or CarPlay/head-unit presentation. The integration owner records whole-target build and runtime evidence separately.
