# CarPlay · RevAMPed first release

**Cloud verification · 26 December 2026 · Linux x86-64 · Swift 6.4.4**

CarPlay remains a required first-release surface. The portable bridge and offline eligibility checks pass. **C01 is blocked** and the native portions of C02–C07 remain open. This report describes the [scene](../../apps/ios/Integrations/CarPlay/CarPlaySceneDelegate.swift), [bridge](../../apps/ios/Integrations/IntegrationBridge.swift) and [phone playback owner](../../apps/ios/Composition/AppModel.swift) after the earlier design review. Earlier SDK results in the restored project belong to their original snapshots.

## Driver experience

| Destination | What a person can choose |
| --- | --- |
| Listen | Up to six recently played songs, six favourites and a short list of songs from the loaded library. Recent requires active permission for private history. Favourites also work with history off. |
| Downloads | Saved playlists with the number of available occurrences, followed by downloaded songs. Partial playlists play only the disclosed available portion in the saved order, including repeats. Playlists with no available songs are disabled. A device-library session never shows another source’s downloads. |
| Playlists | Current library playlists, including device playlists within their current session. An empty playlist is disabled. |
| Now Playing | The system player for the existing queue. A successful selection can open it. Connecting to the car never initiates playback. |

The scene uses Apple templates, system symbols and localized text. The vehicle controls appearance, focus and motion. Account setup stays in **Settings → Connected Services** on iPhone. The car provides a parked-only reminder and recovery choices. It never exposes an account form or prompts for a protected profile PIN. See [Apple’s CarPlay design guidance](https://developer.apple.com/design/human-interface-guidelines/carplay).

The scene fits the reported tab, section and item limits. It folds missing tabs into Listen and combines extra sections while preserving each action. A merged row still identifies recent, favourite or downloaded music. Each template has at most 100 items across all sections. Under tighter limits the available choices share that budget. On a change, only lists whose rows or session changed receive replacement sections. Unchanged queue availability, playback position and metering do not trigger periodic catalogue rebuilds. See [tab templates](https://developer.apple.com/documentation/carplay/cptabbartemplate), [list templates](https://developer.apple.com/documentation/carplay/cplisttemplate) and [the total item limit](https://developer.apple.com/documentation/carplay/cplisttemplate/maximumitemcount).

## Selection and failure behaviour

- Personal rows come from confirmed favourite identities and qualifying plays in the active library. Future dates, missing device files, other people, other servers and other libraries are excluded. Ranking runs away from the main actor while the car has an observer. A catalogue change, opt-out, profile switch or disconnect retires stale results. No car history store, external history request or analytics upload is added.
- A tap must still match its current source, presentation and device session after bootstrap. An encoded media ID is only a lookup key. The app resolves the exact row in the active account and uses the existing playback command authority. Repeated selections and old connections cannot present another person’s result.
- Saved playlists have a separate offline action. The app checks the current download read, account, collection identity, provenance, occurrence IDs, track order, retained parts and available set, then verifies the first local file before replacing the queue. It checks cancellation, the command claim, unchanged queue and current presentation again before dispatch. A mismatch requires a fresh choice. A server playlist with the same identifier cannot substitute.
- Each available occurrence goes into the existing queue with `downloadedOnly` policy. The normal resolver must still verify and lease each file when needed. A check at selection cannot establish future file availability. A protected profile without current access stays closed. Playback with expired credentials, a cold protected launch or an unreachable server still requires native evidence.
- The app completes list selections on success, error and cancellation. It presents short in-car failures and offers Downloads when present. No raw service error, token or file path reaches an alert. See [selection handlers](https://developer.apple.com/documentation/carplay/cpselectablelistitem/handler), [the system player](https://developer.apple.com/documentation/carplay/cpnowplayingtemplate) and [alerts](https://developer.apple.com/documentation/carplay/cpalerttemplate).

## Verification record

An isolated, single-job host package compiled the real bridge and intent catalogue against the project’s built portable modules with complete concurrency checking and warnings treated as errors. Test input consisted of synthetic metadata and newly generated 100 ms mono PCM silence files in temporary stores. No service session, library recordings or remote artwork were used.

| Wave | Result | Evidence and limit |
| --- | --- | --- |
| CP-01 | PASS | Seven existing browser-selection tests on the isolated host. |
| CP-02 | PASS | Fourteen tests across two suites with the initial selection and layout coverage. |
| CP-03 | FAIL | Sixteen methods ran. Two assertions in one case expected removal of a manual retention reference to delete a shared original. The playlist still legitimately retained it. |
| CP-04 | PASS | Sixteen methods. The corrected fixture separates manual release, playlist removal and a physically missing file. The production retention policy was preserved. |
| CP-05 | PASS | Eighteen methods, serial. Includes exact ID resolution and retiring a pending 50,000-song catalogue. |
| CP-06 | PASS | Eighteen methods, parallel. Eleven new and seven existing methods, 32 cases with test arguments expanded. The layout test independently covers 240 limit combinations. |
| CP-07 | PASS | [Standalone synthetic stress probe](../../tests/LinuxAdapters/LongCatalogue.swift) of the real bridge, included in `scripts/verify-apple-adapters.py`, 100,000 songs, 10,000 album names and 25,000 history entries. The final song appeared as a favourite, the projected song list held at 100 and one selection callback ran. This measures correctness only. |
| CP-08 | PASS | The original unmodified `IntegrationBridgeChecks.swift.fixture` entry point passed 61 named assertions in the host harness. |
| CP-09 | PASS · syntax only | The app model, scene, bridge and intent catalogue parsed with and without `DEBUG`. Only the portable bridge and catalogue received a host type check. Apple frameworks were unavailable. |

The [new tests](../../tests/ListeningBridgeTests/CarPlayLibraryTests.swift) and [existing browser tests](../../tests/ListeningBridgeTests/BrowserSelectionTests.swift) run from the root package. Use the same scratch directory for the package and [adapter runner](../../scripts/verify-apple-adapters.py). The standalone stress probe was a separate cloud exercise. These commands run the bridge coverage in the project.

```sh
swift test --no-parallel --filter 'CarPlayLibraryTests|BrowserSelectionTests'
swift test --filter 'CarPlayLibraryTests|BrowserSelectionTests'
python3 scripts/verify-apple-adapters.py --scratch-path .build
```

For further waves record the source digest, platform, OS and SDK versions, build mode, vehicle or simulator class, test-case ID, expected result, observed result, count and disposition. Keep fixture labels synthetic. Omit account and media identifiers, server addresses, library names, listening details, paths, tokens, headers and signed URLs.

## Remaining qualification

The [iOS scene manifest](../../apps/ios/Resources/Info.plist) names the template application scene and delegate. The checked project includes the source file and references simulator-only entitlements. That file contains no CarPlay audio entitlement. Apple requires approval, a capable App ID and matching provisioning. See [CarPlay development setup](https://developer.apple.com/documentation/carplay/preparing-your-ios-app-for-carplay-development) and the [audio entitlement](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.carplay-audio). No signing or entitlement changes were made.

| [Gate](../ACCEPTANCE.md) | Evidence still required |
| --- | --- |
| C01 · BLOCKED | Confirm approved `com.apple.developer.carplay-audio`, signed app, profile and allowed templates. Build with the actual target SDK. |
| C02 · OPEN | Launch the real scene from iOS on the requested 27.2 runtime. Exercise compact and wide displays, touch and rotary focus, spoken labels, light and dark appearance, reduced motion, partial rows and constrained section counts. Record simulator scope separately. |
| C03 · OPEN | Confirm the car, phone, Lock Screen, headset and Siri agree on queue occurrence, elapsed time, transport and metadata. Verify the shared Now Playing transition after preparation, including failure to acquire audio. |
| C04 · OPEN | Test physical connect, disconnect and reconnect while idle, playing, interrupted, locked and backgrounded. Cancel a pending tap, switch profiles and confirm visible titles clear without autoplay. A locked phone and a locked Plex profile are distinct states. |
| C05 · OPEN | With an authorized test profile and saved synthetic originals, disable connectivity and make the server unreachable. Verify cold and warm launch, repeated songs, skip and missing-file recovery, with zero stream fallback. |
| C06 · OPEN | Check actual route changes, navigation prompts, calls, voice interruptions and permanent focus loss against the listener’s previous pause decision. |
| C07 · OPEN | Check vehicle-visible recovery for an expired session, timeouts, a missing first or later file, a partial playlist and a removed download. Confirm selection progress finishes and every choice remains safe to operate. |
