# RevAMPed for Mac · C06 cloud verification

The Mac app continues in the original SwiftUI scenes and synchronized Sources group. It uses the app’s single PlaybackController, LibraryStore, PlexClient and artwork store. No changes to Xcode membership, bundle identity, assets, signing, providers, or external services were needed in this lane.

## What changed

| Entry point | Behavior | Source under Sources |
| --- | --- | --- |
| App menu, command search and empty library | Connected Services opens the native Settings window on its matching tab. Add Music opens the existing device import utility. | App/RevAMPedMacApp.swift, App/MacCommandCatalog.swift, Views/MacCommandSearchView.swift, Views/MacLibraryView.swift |
| Settings → Connected Services | Plex browser authorization, reconnect, person selection, protected PIN, server and library choices, cancellation and confirmed removal live here. Closing a picker leaves a protected library locked. A dormant connection does not own local playback. | App/MacServicePolicy.swift, App/MacAppModel.swift, Views/MacSettingsView.swift, Views/MacPlexProfileFlow.swift, Views/MacPlexProfilePicker.swift |
| Listen and Favourites | Real covers, fallback ribbon, favourite toggle, daily recommendations, reasons, queue replacement confirmation, Play Next, Add to Queue, and the existing Add to Playlist workflow. With insufficient signals the original collection spotlight remains. | App/MacDailyListening.swift, App/MacPrivateListening.swift, Views/MacDailyShelf.swift, Views/MacBrowseDestinations.swift, Views/MacVisuals.swift |
| Settings → Playback | History starts off. Pause hides its contribution to picks immediately. Explicit clear and JSON export check the active library session. Export uses a native Save panel and anonymous per-file recording identifiers. | Views/MacSettingsView.swift, App/MacPrivateListening.swift, App/MacAppModel.swift |
| Downloads, Now Playing, Mini Player and Up Next | Selection, keyboard and menu commands carry per-occurrence download intent. Saved-copy artwork stays cache-only. Sleep timers use the shared controller’s deadline or target occurrence. Reused menu commands must still match the library, playback command, occurrence and timer revision. | Views/MacCollectionViews.swift, Views/MacDownloadedPlaylistViews.swift, Views/MacNowPlayingView.swift, Views/MacPlayerViews.swift, Views/MacVisualizerPaletteControls.swift, App/MacTransportModel.swift, App/MacAppModel.swift |

The daily adapter takes a single registered device catalogue or a verified Plex person, server and library. It considers scoped favourites, strong ratings and eligible local listening history. With no such signals it can use the current recording or explicit playlists. It excludes queued tracks, respects a downloaded-only filter and ranks through shared PersonalDiscovery. A recommendation confers no source permissions. The playback resolver must still admit each occurrence. Automatic lyrics lookup is suppressed for downloaded-only playback. Only Plex has a connection UI in this implementation.

## Executed in Linux

The [wave 5 receipt](CloudEvidence/mac-wave-05.json) records Swift 6.4.4 on Linux, 57 production files parsed in both DEBUG and release modes, a syntax pass for the Home fixture, ten static source checks, and 14 passing Swift Testing cases in two suites. The three portable Mac files and both suites also passed a separate Swift 6 warnings-as-errors type check and an independently linked test run against the cloud build’s production package objects.

- [MacListeningTests.swift](Portable/MacListeningTests.swift) exercises restoration admission, connection states, device lifetime, recommendation scopes and seeds, duplicate queue occurrences, unavailable saved editions, history-only selection, timer rounding, and stale command identity.
- [MacPrivateListeningTests.swift](Portable/MacPrivateListeningTests.swift) exercises LibraryStore using synthetic metadata and private, newly created temporary directories. It verifies profile and registry isolation, retirement, consent, pause, clear, export and durable favourites.
- [verify-cloud.py](verify-cloud.py) checks the app’s source wiring. Its static checks inspect source text. They cannot establish SwiftUI type correctness, rendering, credential-store behavior or playback. Test-library freshness is a modification-time check. Source and binary digests are retained separately.

For a fresh wave from the repository root, use a fresh receipt path and the same SwiftPM scratch location for the build and bin-path lookup. The standard commands in the prepared Linux toolchain are

~~~sh
receipt_dir="$(mktemp -d)"
swift test --filter 'MacListeningTests|MacPrivateListeningTests'
python3 apps/macos/Tests/verify-cloud.py --wave 6 \
  --bin-path "$(swift build --show-bin-path)" \
  --receipt "$receipt_dir/revamped-mac-wave-06.json"
~~~

The cloud execution used the coordinator’s prebuilt SwiftPM runner with the Swift Testing entry point. Omitting the bin path records the portable suites as unrun. The verifier never starts the Apple application. Its receipt omits paths to music, identities, URLs, credentials, raw diagnostics and listening records. It refuses to overwrite an existing receipt.

## Native qualification remains open

| Owner | Required evidence before release |
| --- | --- |
| Mac integration | Build Provisional27 and Release27_2 using a suitable Apple SDK. Exercise the app menu, Command Search and empty library with Settings previously closed, already open and reopened. Confirm there is only one person picker, owned by Connected Services. Verify closure, cancellation, browser failure, repeated reconnect and failed removal with isolated provider fixtures. |
| Mac profile QA | Execute [MacHomeProfileLockChecks.swift.fixture](MacHomeProfileLockChecks.swift.fixture) through a reviewed native fixture driver. Retain the older two failing artwork cases in the [historical diagnosis](../../../docs/polish/handoffs/P01-mac-home-lock-native-failure-diagnosis-2026-09-30.md). The current fixture expects a locked empty presentation with no automatic directory lookup. It adds dormant-device, stale removal, failure/retry, cached-artwork and timer assertions. This source pass supplies no new native verdict. |
| Mac playback and offline QA | Verify a local import, active queue, source acquisition, output routing and lock-screen commands during cancelled browser authorization or dormant disconnection. Test repeated songs, missing original, partial albums, cache miss, network-disabled relaunch, system media keys and timer expiry through the actual player. A cold Plex launch still requires authorized person selection. No protected offline unlock claim is made. |
| Mac UX and privacy QA | Check personal recommendations and empty states with real fixture artwork at narrow and wide sizes. Test keyboard navigation, VoiceOver, RTL, light and dark appearance, Increase Contrast, Reduce Transparency, Reduce Motion, hidden and inactive windows, and energy use. Exercise cancel, denied write, clear confirmation and profile retirement during Save. |

No account was used. No music, private library, HTTP provider request, native application, device, Apple deployment, or production update was involved.

## Apple API references

Connected Services uses [OpenSettingsAction](https://developer.apple.com/documentation/swiftui/opensettingsaction) and [TabView selection](https://developer.apple.com/documentation/swiftui/tabview). Functional controls follow [Applying Liquid Glass to custom views](https://developer.apple.com/documentation/swiftui/applying-liquid-glass-to-custom-views). The live count uses [TimelineView](https://developer.apple.com/documentation/swiftui/timelineview). Explicit history export uses [NSSavePanel](https://developer.apple.com/documentation/appkit/nssavepanel).
