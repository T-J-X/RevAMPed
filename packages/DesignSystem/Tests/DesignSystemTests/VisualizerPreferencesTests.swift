import Foundation
import RevAMPedDomain
import Testing
@testable import DesignSystem

@Suite @MainActor struct VisualizerPreferencesTests {
    private let personA = PrismVisualizerPreferences.scopeID(authorizationAccountID: "fixture-account", profileID: "fixture-profile")
    private let personB = PrismVisualizerPreferences.scopeID(authorizationAccountID: "other-fixture-account", profileID: "fixture-profile")

    private func colors(_ red: Double = 0.92) -> PrismVisualizerColors {
        PrismVisualizerColors(primary: ArtworkColor(red: red, green: 0.16, blue: 0.39),
                              secondary: ArtworkColor(red: 0.21, green: 0.74, blue: 0.88),
                              accent: ArtworkColor(red: 0.81, green: 0.43, blue: 0.98))
    }

    private func isolated(_ body: (UserDefaults, String) throws -> Void) throws {
        let suite = "RevAMPed.VisualizerPreferencesTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(defaults, suite)
    }

    private func key(_ scope: String) -> String { PrismVisualizerPreferences.storagePrefix + scope }

    private func object(_ defaults: UserDefaults, scope: String) throws -> [String: Any] {
        let data = try #require(defaults.data(forKey: key(scope)))
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func seeded(_ defaults: UserDefaults) throws -> [String: Any] {
        let preferences = PrismVisualizerPreferences(defaults: defaults)
        preferences.switchScope(personA)
        #expect(preferences.setStyle(.prismTide, context: preferences.contextID))
        return try object(defaults, scope: personA)
    }

    @Test nonisolated func personScopeHasAnIndependentStableDigestAndUnambiguousFields() {
        let scope = PrismVisualizerPreferences.scopeID(authorizationAccountID: "fixture-account", profileID: "fixture-profile")
        // Computed independently with Python hashlib and big-endian UInt64 byte lengths.
        #expect(scope == "df31c91bf0f743cea65857d02a237b2cd16412d0ee1b122a8492120219a1b3b4")
        #expect(scope != PrismVisualizerPreferences.scopeID(authorizationAccountID: "fixture-profile", profileID: "fixture-account"))
        #expect(PrismVisualizerPreferences.scopeID(authorizationAccountID: "a:b", profileID: "c")
                != PrismVisualizerPreferences.scopeID(authorizationAccountID: "a", profileID: "b:c"))
        #expect(PrismVisualizerPreferences.scopeID(authorizationAccountID: "é人", profileID: "profile")
                != PrismVisualizerPreferences.scopeID(authorizationAccountID: "é", profileID: "人profile"))
        #expect(PrismVisualizerPreferences.scopeID(authorizationAccountID: "Account", profileID: "1")
                != PrismVisualizerPreferences.scopeID(authorizationAccountID: "account", profileID: "1"))
        #expect(PrismVisualizerPreferences.scopeID(authorizationAccountID: " account", profileID: "1")
                != PrismVisualizerPreferences.scopeID(authorizationAccountID: "account", profileID: "1"))
    }

    @Test nonisolated func deviceScopeHasAnIndependentStableDigestAndCanonicalUUIDIdentity() throws {
        let libraryID = try #require(UUID(uuidString: "11111111-2222-3333-4444-555555555555"))
        let scope = PrismVisualizerPreferences.deviceScopeID(libraryID: libraryID)
        // Computed independently with Python hashlib and a big-endian UInt64 UTF-8 byte length.
        #expect(scope == "5cffe59480d720682fb0d9ba6842386b13cbb37a736736cbf1112c2a2bd8c506")
        #expect(scope.count == 64 && scope.allSatisfy { "0123456789abcdef".contains($0) })
        #expect(scope == PrismVisualizerPreferences.deviceScopeID(libraryID: libraryID))
        let otherLibraryID = try #require(UUID(uuidString: "11111111-2222-3333-4444-555555555556"))
        #expect(scope != PrismVisualizerPreferences.deviceScopeID(libraryID: otherLibraryID))
        let uppercase = try #require(UUID(uuidString: "AABBCCDD-1122-3344-5566-778899AABBCC"))
        let lowercase = try #require(UUID(uuidString: "aabbccdd-1122-3344-5566-778899aabbcc"))
        #expect(PrismVisualizerPreferences.deviceScopeID(libraryID: uppercase)
                == PrismVisualizerPreferences.deviceScopeID(libraryID: lowercase))
        #expect(scope != PrismVisualizerPreferences.scopeID(
            authorizationAccountID: libraryID.uuidString.lowercased(), profileID: libraryID.uuidString.lowercased()))
    }

    @Test func deviceAndVerifiedPersonScopesRestoreTheirOwnMoodAndPlaylistPalettes() throws {
        try isolated { defaults, suite in
            let libraryID = try #require(UUID(uuidString: "11111111-2222-3333-4444-555555555555"))
            let device = PrismVisualizerPreferences.deviceScopeID(libraryID: libraryID)
            let moodID = UUID()
            let playlist = PrismVisualizerPlaylistKey.local(UUID())
            let deviceMood = PrismVisualizerMood(id: moodID, name: "Device mood", colors: colors(0.27))
            let personMood = PrismVisualizerMood(id: moodID, name: "Person mood", colors: colors(0.64))
            let preferences = PrismVisualizerPreferences(defaults: defaults)
            preferences.switchScope(device)
            let deviceContext = preferences.contextID
            #expect(preferences.canEdit && preferences.persistenceIssue == nil)
            #expect(defaults.persistentDomain(forName: suite)?.isEmpty ?? true)
            #expect(preferences.saveMood(deviceMood, context: deviceContext))
            #expect(preferences.selectMood(moodID, context: deviceContext))
            #expect(preferences.setPlaylistColors(colors(0.31), for: playlist, context: deviceContext))
            #expect(preferences.selectPlaylist(playlist, context: deviceContext))
            #expect(preferences.setColorSource(.playlist, context: deviceContext))
            #expect(preferences.setStyle(.iridescentWake, context: deviceContext))
            let deviceBytes = try #require(defaults.data(forKey: key(device)))

            preferences.switchScope(personA)
            #expect(preferences.style == .luminousSilk && preferences.colorSource == .artwork)
            #expect(!preferences.moods.contains { $0.id == moodID })
            #expect(preferences.colors(forPlaylist: playlist) == nil && preferences.selectedPlaylistKey == nil)
            #expect(!preferences.setPlaylistColors(colors(0.99), for: playlist, context: deviceContext))
            #expect(preferences.saveMood(personMood, context: preferences.contextID))
            #expect(preferences.selectMood(moodID, context: preferences.contextID))
            #expect(preferences.setPlaylistColors(colors(0.78), for: playlist, context: preferences.contextID))
            #expect(preferences.selectPlaylist(playlist, context: preferences.contextID))
            #expect(preferences.setColorSource(.mood, context: preferences.contextID))
            #expect(preferences.setStyle(.moltenTopography, context: preferences.contextID))
            let personBytes = try #require(defaults.data(forKey: key(personA)))
            #expect(defaults.data(forKey: key(device)) == deviceBytes)

            let reopened = PrismVisualizerPreferences(defaults: try #require(UserDefaults(suiteName: suite)))
            reopened.switchScope(device)
            #expect(reopened.style == .iridescentWake && reopened.colorSource == .playlist)
            #expect(reopened.selectedMood == deviceMood && reopened.selectedPlaylistKey == playlist)
            #expect(reopened.colors(forPlaylist: playlist) == colors(0.31) && reopened.overrideColors == colors(0.31))
            reopened.switchScope(personA)
            #expect(reopened.style == .moltenTopography && reopened.colorSource == .mood)
            #expect(reopened.selectedMood == personMood && reopened.overrideColors == personMood.colors)
            #expect(reopened.selectedPlaylistKey == playlist && reopened.colors(forPlaylist: playlist) == colors(0.78))
            #expect(defaults.data(forKey: key(device)) == deviceBytes)
            #expect(defaults.data(forKey: key(personA)) == personBytes)
        }
    }

    @Test func initializingReadingAndSwitchingScopeWriteNothingAndNilCannotEdit() throws {
        try isolated { defaults, suite in
            let preferences = PrismVisualizerPreferences(defaults: defaults)
            let initialContext = preferences.contextID
            #expect(preferences.scopeID == nil && !preferences.canEdit)
            #expect(preferences.moods.isEmpty && preferences.selectedMood == nil)
            #expect(preferences.overrideColors == nil)
            #expect(!preferences.setStyle(.polarFlame, context: initialContext))
            #expect(!preferences.saveMood(PrismVisualizerMood(name: "Fixture", colors: colors()), context: initialContext))
            #expect(!preferences.reset(context: initialContext))
            preferences.switchScope(nil)
            #expect(preferences.contextID == initialContext)
            preferences.switchScope(personA)
            #expect(preferences.canEdit)
            #expect(preferences.moods.map(\.name) == ["Focus", "Energy", "Night", "Warm", "Calm", "Dream"])
            #expect(Set(preferences.moods.map(\.id)).count == 6)
            #expect(preferences.colorSource == .artwork && preferences.overrideColors == nil)
            let scopedContext = preferences.contextID
            #expect(scopedContext != initialContext)
            preferences.switchScope(personA)
            #expect(preferences.contextID == scopedContext)
            _ = preferences.selectedMood
            _ = preferences.colors(forPlaylist: .local(UUID()))
            #expect(defaults.persistentDomain(forName: suite)?.isEmpty ?? true)
            preferences.switchScope(nil)
            #expect(preferences.contextID != scopedContext)
            #expect(preferences.scopeID == nil && preferences.moods.isEmpty)
            #expect(preferences.selectedMoodID == nil && preferences.selectedPlaylistKey == nil)
            #expect(preferences.style == .luminousSilk && preferences.colorSource == .artwork)
            #expect(defaults.persistentDomain(forName: suite)?.isEmpty ?? true)
        }
    }

    @Test func actualUserDefaultsRelaunchRestoresStyleEditedStartersDeletedStartersAndCustomSwatches() throws {
        try isolated { defaults, suite in
            let preferences = PrismVisualizerPreferences(defaults: defaults)
            preferences.switchScope(personA)
            let context = preferences.contextID
            let focus = try #require(preferences.moods.first { $0.name == "Focus" })
            let energy = try #require(preferences.moods.first { $0.name == "Energy" })
            let edited = PrismVisualizerMood(id: focus.id, name: "  Deep Focus  ", colors: colors(0.38))
            #expect(preferences.saveMood(edited, context: context))
            #expect(preferences.removeMood(energy.id, context: context))
            let custom = PrismVisualizerMood(name: "Focus", colors: colors())
            let sameName = PrismVisualizerMood(name: "Focus", colors: colors(0.51))
            #expect(preferences.saveMood(custom, context: context))
            #expect(preferences.saveMood(sameName, context: context))
            #expect(preferences.selectMood(custom.id, context: context))
            #expect(preferences.setColorSource(.mood, context: context))
            #expect(preferences.setStyle(.iridescentWake, context: context))
            let persisted = try #require(defaults.data(forKey: key(personA)))

            let relaunched = PrismVisualizerPreferences(defaults: try #require(UserDefaults(suiteName: suite)))
            #expect(relaunched.scopeID == nil && relaunched.moods.isEmpty)
            relaunched.switchScope(personA)
            #expect(relaunched.style == .iridescentWake && relaunched.colorSource == .mood)
            #expect(relaunched.selectedMood == custom && relaunched.overrideColors == custom.colors)
            #expect(relaunched.moods.first { $0.id == focus.id }?.name == "Deep Focus")
            #expect(relaunched.moods.first { $0.id == focus.id }?.colors == edited.colors)
            #expect(!relaunched.moods.contains { $0.id == energy.id })
            #expect(relaunched.moods.filter { $0.name == "Focus" }.map(\.id) == [custom.id, sameName.id])
            #expect(defaults.data(forKey: key(personA)) == persisted)
        }
    }

    @Test func peopleAndNilLockIsolateIdenticalPlaylistKeysAndNeverTransferDrafts() throws {
        try isolated { defaults, _ in
            let preferences = PrismVisualizerPreferences(defaults: defaults)
            let playlist = PrismVisualizerPlaylistKey.plex(serverID: "fixture-server", ratingKey: "77")
            preferences.switchScope(personA)
            #expect(preferences.setPlaylistColors(colors(), for: playlist, context: preferences.contextID))
            #expect(preferences.selectPlaylist(playlist, context: preferences.contextID))
            #expect(preferences.setColorSource(.playlist, context: preferences.contextID))
            #expect(preferences.setStyle(.neonDelta, context: preferences.contextID))
            let bytesA = defaults.data(forKey: key(personA))
            preferences.switchScope(personB)
            #expect(preferences.style == .luminousSilk && preferences.colorSource == .artwork)
            #expect(preferences.colors(forPlaylist: playlist) == nil && preferences.selectedPlaylistKey == nil)
            #expect(preferences.setPlaylistColors(colors(0.32), for: playlist, context: preferences.contextID))
            #expect(preferences.selectPlaylist(playlist, context: preferences.contextID))
            #expect(preferences.setColorSource(.playlist, context: preferences.contextID))
            let bytesB = defaults.data(forKey: key(personB))
            preferences.switchScope(nil)
            #expect(!preferences.canEdit && preferences.moods.isEmpty && preferences.selectedMood == nil)
            #expect(preferences.colors(forPlaylist: playlist) == nil && preferences.overrideColors == nil)
            #expect(!preferences.setPlaylistColors(colors(), for: playlist, context: preferences.contextID))
            preferences.switchScope(personA)
            #expect(preferences.style == .neonDelta && preferences.overrideColors == colors())
            #expect(defaults.data(forKey: key(personA)) == bytesA)
            #expect(defaults.data(forKey: key(personB)) == bytesB)
            preferences.switchScope(personB)
            #expect(preferences.overrideColors == colors(0.32))
        }
    }

    @Test func typedPlaylistIdentitySeparatesLocalPlexServersAndSameNameDestinationsOnRelaunch() throws {
        try isolated { defaults, suite in
            let preferences = PrismVisualizerPreferences(defaults: defaults)
            preferences.switchScope(personA)
            let localID = UUID()
            // Native destinations can all display "Road Trip"; names never enter this key.
            let keys: [PrismVisualizerPlaylistKey] = [
                .local(localID), .plex(serverID: "server-one", ratingKey: localID.uuidString),
                .plex(serverID: "server-two", ratingKey: localID.uuidString),
                .plex(serverID: "server-one", ratingKey: "another-playlist")
            ]
            for (index, key) in keys.enumerated() {
                #expect(preferences.setPlaylistColors(colors(Double(index) / 10), for: key, context: preferences.contextID))
            }
            #expect(preferences.selectPlaylist(keys[2], context: preferences.contextID))
            #expect(preferences.setColorSource(.playlist, context: preferences.contextID))
            let relaunched = PrismVisualizerPreferences(defaults: try #require(UserDefaults(suiteName: suite)))
            relaunched.switchScope(personA)
            for (index, key) in keys.enumerated() {
                #expect(relaunched.colors(forPlaylist: key) == colors(Double(index) / 10))
            }
            #expect(relaunched.selectedPlaylistKey == keys[2] && relaunched.overrideColors == colors(0.2))
            let saved = try object(defaults, scope: personA)
            let records = try #require(saved["playlistPalettes"] as? [[String: Any]])
            #expect(records.count == 4)
            #expect(!String(decoding: try #require(defaults.data(forKey: key(personA))), as: UTF8.self).contains("Road Trip"))
        }
    }

    @Test func allMutatorsRejectAnEditorContextAfterSwitchAwayAndBackWithoutChangingEitherPerson() throws {
        try isolated { defaults, _ in
            let preferences = PrismVisualizerPreferences(defaults: defaults)
            preferences.switchScope(personA)
            let stale = preferences.contextID
            let moodID = try #require(preferences.moods.first?.id)
            let playlist = PrismVisualizerPlaylistKey.local(UUID())
            #expect(preferences.setPlaylistColors(colors(), for: playlist, context: stale))
            let bytesA = defaults.data(forKey: key(personA))
            preferences.switchScope(personB)
            #expect(preferences.setStyle(.polarFlame, context: preferences.contextID))
            let bytesB = defaults.data(forKey: key(personB))
            preferences.switchScope(personA)
            let current = preferences.contextID
            #expect(current != stale)
            #expect(!preferences.setStyle(.sonarBloom, context: stale))
            #expect(!preferences.setColorSource(.mood, context: stale))
            #expect(!preferences.selectMood(nil, context: stale))
            #expect(!preferences.saveMood(PrismVisualizerMood(id: moodID, name: "Old Draft", colors: colors(0.2)), context: stale))
            #expect(!preferences.removeMood(moodID, context: stale))
            #expect(!preferences.selectPlaylist(playlist, context: stale))
            #expect(!preferences.setPlaylistColors(colors(0.2), for: playlist, context: stale))
            #expect(!preferences.removePlaylistColors(for: playlist, context: stale))
            #expect(!preferences.reset(context: stale))
            #expect(preferences.contextID == current && preferences.style == .luminousSilk)
            #expect(preferences.moods.first?.name == "Focus" && preferences.colors(forPlaylist: playlist) == colors())
            #expect(preferences.persistenceIssue == nil)
            #expect(defaults.data(forKey: key(personA)) == bytesA && defaults.data(forKey: key(personB)) == bytesB)
        }
    }

    @Test func deletingSelectedMoodAndPlaylistKeepsIntentWithHonestRelaunchFallback() throws {
        try isolated { defaults, suite in
            let preferences = PrismVisualizerPreferences(defaults: defaults)
            preferences.switchScope(personA)
            let selected = try #require(preferences.selectedMood)
            #expect(preferences.setColorSource(.mood, context: preferences.contextID))
            #expect(preferences.overrideColors == selected.colors)
            #expect(preferences.removeMood(selected.id, context: preferences.contextID))
            #expect(preferences.selectedMoodID == selected.id && preferences.selectedMood == nil)
            #expect(preferences.colorSource == .mood && preferences.overrideColors == nil)
            let relaunched = PrismVisualizerPreferences(defaults: try #require(UserDefaults(suiteName: suite)))
            relaunched.switchScope(personA)
            #expect(relaunched.colorSource == .mood && relaunched.overrideColors == nil)
            #expect(relaunched.selectedMoodID == selected.id && !relaunched.moods.contains { $0.id == selected.id })
            let playlist = PrismVisualizerPlaylistKey.plex(serverID: "fixture-server", ratingKey: "unset")
            #expect(relaunched.selectPlaylist(playlist, context: relaunched.contextID))
            #expect(relaunched.setColorSource(.playlist, context: relaunched.contextID))
            #expect(relaunched.overrideColors == nil)
            #expect(relaunched.setPlaylistColors(colors(), for: playlist, context: relaunched.contextID))
            #expect(relaunched.overrideColors == colors())
            #expect(relaunched.removePlaylistColors(for: playlist, context: relaunched.contextID))
            #expect(relaunched.selectedPlaylistKey == playlist && relaunched.colorSource == .playlist)
            #expect(relaunched.overrideColors == nil)
            #expect(relaunched.setPlaylistColors(colors(0.37), for: playlist, context: relaunched.contextID))
            #expect(relaunched.overrideColors == colors(0.37))
            #expect(relaunched.setColorSource(.artwork, context: relaunched.contextID))
            #expect(relaunched.overrideColors == nil && relaunched.colors(forPlaylist: playlist) == colors(0.37))
        }
    }

    @Test func corruptUnknownWrongTypedAndOversizedStoredValuesRemainUntouchedUntilCurrentReset() throws {
        let payloads: [Any] = [
            Data("{\"version\":1,".utf8), Data([0xff, 0x00, 0xfe]),
            Data("{\"version\":9,\"style\":\"future-composition\"}".utf8),
            "wrong-typed-preferences", ["version": 1],
            Data(repeating: 0x20, count: PrismVisualizerPreferences.maximumSnapshotBytes + 1)
        ]
        for payload in payloads {
            try isolated { defaults, suite in
                defaults.set(payload, forKey: key(personA))
                let before = try #require(defaults.persistentDomain(forName: suite)) as NSDictionary
                let preferences = PrismVisualizerPreferences(defaults: defaults)
                #expect(preferences.persistenceIssue == nil)
                preferences.switchScope(personB)
                #expect(preferences.setStyle(.satinDunes, context: preferences.contextID))
                let otherBytes = defaults.data(forKey: key(personB))
                let staleContext = preferences.contextID
                preferences.switchScope(personA)
                #expect(preferences.persistenceIssue != nil && !preferences.canEdit && preferences.overrideColors == nil)
                let moodID = try #require(preferences.moods.first?.id)
                let context = preferences.contextID
                #expect(!preferences.setStyle(.polarFlame, context: context))
                #expect(!preferences.setColorSource(.mood, context: context))
                #expect(!preferences.selectMood(nil, context: context))
                #expect(!preferences.saveMood(PrismVisualizerMood(name: "New", colors: colors()), context: context))
                #expect(!preferences.removeMood(moodID, context: context))
                #expect(!preferences.selectPlaylist(.local(UUID()), context: context))
                #expect(!preferences.setPlaylistColors(colors(), for: .local(UUID()), context: context))
                #expect(!preferences.removePlaylistColors(for: .local(UUID()), context: context))
                #expect(!preferences.reset(context: staleContext))
                #expect((defaults.object(forKey: key(personA)) as? NSObject) == (before[key(personA)] as? NSObject))
                preferences.switchScope(nil)
                #expect(preferences.persistenceIssue == nil && preferences.moods.isEmpty)
                preferences.switchScope(personA)
                #expect(preferences.persistenceIssue != nil)
                #expect((defaults.object(forKey: key(personA)) as? NSObject) == (before[key(personA)] as? NSObject))
                #expect(preferences.reset(context: preferences.contextID))
                #expect(preferences.canEdit && preferences.persistenceIssue == nil)
                #expect(preferences.moods.map(\.name) == ["Focus", "Energy", "Night", "Warm", "Calm", "Dream"])
                #expect(preferences.style == .luminousSilk && preferences.colorSource == .artwork)
                #expect(defaults.data(forKey: key(personB)) == otherBytes)
                let restored = PrismVisualizerPreferences(defaults: defaults)
                restored.switchScope(personA)
                #expect(restored.canEdit && restored.moods == preferences.moods)
            }
        }
    }

    @Test func malformedDecodedCollectionsAreQuarantinedWithoutLossyRepair() throws {
        try isolated { defaults, _ in
            let valid = try seeded(defaults)
            let moods = try #require(valid["moods"] as? [[String: Any]])
            let playlist = PrismVisualizerPlaylistKey.plex(serverID: "fixture-server", ratingKey: "77")
            let encodedKey = try JSONSerialization.jsonObject(with: JSONEncoder().encode(playlist))
            let encodedColors = try JSONSerialization.jsonObject(with: JSONEncoder().encode(colors()))
            let record: [String: Any] = ["key": encodedKey, "colors": encodedColors]
            var cases: [[String: Any]] = []
            var duplicateMoods = valid; duplicateMoods["moods"] = [moods[0], moods[0]]; cases.append(duplicateMoods)
            var duplicateKeys = valid; duplicateKeys["playlistPalettes"] = [record, record]; cases.append(duplicateKeys)
            var emptyName = moods[0]; emptyName["name"] = ""; var empty = valid; empty["moods"] = [emptyName]; cases.append(empty)
            var whitespaceName = moods[0]; whitespaceName["name"] = " Focus "; var whitespace = valid; whitespace["moods"] = [whitespaceName]; cases.append(whitespace)
            var longName = moods[0]; longName["name"] = String(repeating: "a", count: 81); var long = valid; long["moods"] = [longName]; cases.append(long)
            var unknownStyle = valid; unknownStyle["style"] = "future-composition"; cases.append(unknownStyle)
            var unknownSource = valid; unknownSource["colorSource"] = "future-source"; cases.append(unknownSource)
            var many = valid
            many["moods"] = (0...PrismVisualizerPreferences.maximumMoods).map { index -> [String: Any] in
                var mood = moods[0]; mood["id"] = UUID().uuidString; mood["name"] = "Mood \(index)"; return mood
            }
            cases.append(many)
            var invalidKey = record
            invalidKey["key"] = ["plex": ["serverID": "", "ratingKey": "77"]]
            var invalid = valid; invalid["playlistPalettes"] = [invalidKey]; cases.append(invalid)
            for malformed in cases {
                let bytes = try JSONSerialization.data(withJSONObject: malformed, options: [.sortedKeys])
                defaults.set(bytes, forKey: key(personA))
                let preferences = PrismVisualizerPreferences(defaults: defaults)
                preferences.switchScope(personA)
                #expect(!preferences.canEdit && preferences.persistenceIssue != nil)
                #expect(!preferences.setStyle(.gravityInk, context: preferences.contextID))
                #expect(defaults.data(forKey: key(personA)) == bytes)
            }
        }
    }

    @Test func invalidInputsAndFullMoodCapacityPreserveTheExistingSnapshot() throws {
        try isolated { defaults, _ in
            var full = try seeded(defaults)
            let originalMoods = try #require(full["moods"] as? [[String: Any]])
            full["moods"] = (0..<PrismVisualizerPreferences.maximumMoods).map { index -> [String: Any] in
                var mood = originalMoods[0]; mood["id"] = UUID().uuidString; mood["name"] = "Mood \(index)"; return mood
            }
            defaults.set(try JSONSerialization.data(withJSONObject: full), forKey: key(personA))
            let preferences = PrismVisualizerPreferences(defaults: defaults)
            preferences.switchScope(personA)
            #expect(preferences.canEdit && preferences.moods.count == 100)
            let before = defaults.data(forKey: key(personA))
            for name in ["", " \n ", "Bad\nName", String(repeating: "a", count: 81), String(repeating: "👩‍🎨", count: 80)] {
                #expect(!preferences.saveMood(PrismVisualizerMood(name: name, colors: colors()), context: preferences.contextID))
            }
            #expect(!preferences.saveMood(PrismVisualizerMood(name: "Beyond capacity", colors: colors()), context: preferences.contextID))
            #expect(!preferences.selectMood(UUID(), context: preferences.contextID))
            for invalid in [PrismVisualizerPlaylistKey.plex(serverID: "https://fixture.invalid", ratingKey: "1"),
                            .plex(serverID: "server", ratingKey: " "),
                            .plex(serverID: String(repeating: "s", count: 257), ratingKey: "1"),
                            .plex(serverID: "server", ratingKey: String(repeating: "1", count: 129))] {
                #expect(!preferences.selectPlaylist(invalid, context: preferences.contextID))
                #expect(!preferences.setPlaylistColors(colors(), for: invalid, context: preferences.contextID))
            }
            #expect(preferences.persistenceIssue == nil && defaults.data(forKey: key(personA)) == before)
            let first = try #require(preferences.moods.first)
            #expect(preferences.saveMood(PrismVisualizerMood(id: first.id, name: "Revised", colors: colors(0.31)), context: preferences.contextID))
            #expect(preferences.moods.count == 100 && preferences.moods.first?.name == "Revised")
        }
    }

    @Test func fullPlaylistCapacityAllowsUpdateButRejectsAppendAndTooManyDecodedRecords() throws {
        try isolated { defaults, _ in
            var full = try seeded(defaults)
            let encodedColors = try JSONSerialization.jsonObject(with: JSONEncoder().encode(colors()))
            full["playlistPalettes"] = try (0..<PrismVisualizerPreferences.maximumPlaylistPalettes).map { index -> [String: Any] in
                let playlist = PrismVisualizerPlaylistKey.plex(serverID: "server", ratingKey: "\(index)")
                return ["key": try JSONSerialization.jsonObject(with: JSONEncoder().encode(playlist)), "colors": encodedColors]
            }
            defaults.set(try JSONSerialization.data(withJSONObject: full), forKey: key(personA))
            let preferences = PrismVisualizerPreferences(defaults: defaults)
            preferences.switchScope(personA)
            #expect(preferences.canEdit)
            let before = defaults.data(forKey: key(personA))
            #expect(!preferences.setPlaylistColors(colors(), for: .local(UUID()), context: preferences.contextID))
            #expect(defaults.data(forKey: key(personA)) == before)
            let existing = PrismVisualizerPlaylistKey.plex(serverID: "server", ratingKey: "0")
            #expect(preferences.setPlaylistColors(colors(0.11), for: existing, context: preferences.contextID))
            #expect(preferences.colors(forPlaylist: existing) == colors(0.11))
            var tooMany = full
            var records = try #require(full["playlistPalettes"] as? [[String: Any]])
            let overflowKey = try JSONSerialization.jsonObject(with: JSONEncoder().encode(PrismVisualizerPlaylistKey.local(UUID())))
            records.append(["key": overflowKey, "colors": encodedColors]); tooMany["playlistPalettes"] = records
            let bytes = try JSONSerialization.data(withJSONObject: tooMany)
            defaults.set(bytes, forKey: key(personA))
            let rejected = PrismVisualizerPreferences(defaults: defaults)
            rejected.switchScope(personA)
            #expect(!rejected.canEdit && rejected.persistenceIssue != nil)
            #expect(defaults.data(forKey: key(personA)) == bytes)
        }
    }

    @Test func storedRGBUsesSharedNormalizationAndSnapshotContainsOnlyDecorativePreferences() throws {
        try isolated { defaults, _ in
            var saved = try seeded(defaults)
            var moods = try #require(saved["moods"] as? [[String: Any]])
            var moodColors = try #require(moods[0]["colors"] as? [String: Any])
            moodColors["primary"] = ["red": -4, "green": 7, "blue": 0.3]
            moods[0]["colors"] = moodColors; saved["moods"] = moods
            let data = try JSONSerialization.data(withJSONObject: saved)
            defaults.set(data, forKey: key(personA))
            let preferences = PrismVisualizerPreferences(defaults: defaults)
            preferences.switchScope(personA)
            #expect(preferences.canEdit)
            #expect(preferences.moods[0].colors.primary == ArtworkColor(red: 0, green: 1, blue: 0.3))
            #expect(defaults.data(forKey: key(personA)) == data)
            #expect(preferences.setColorSource(.mood, context: preferences.contextID))
            let object = try object(defaults, scope: personA)
            #expect(Set(object.keys).isSubset(of: ["version", "style", "colorSource", "moods", "selectedMoodID", "selectedPlaylistKey", "playlistPalettes"]))
            #expect(object["style"] as? String == "prismTide")
            let text = String(decoding: try #require(defaults.data(forKey: key(personA))), as: UTF8.self)
            for absent in ["quality", "isActive", "enabled", "artworkRevision", "source", "fixture-account", "fixture-profile", "http"] {
                #expect(!text.contains("\"\(absent)\""))
            }
        }
    }

    @Test func externalStorageChangeIsNotOverwrittenByAnAlreadyOpenEditor() throws {
        try isolated { defaults, _ in
            let preferences = PrismVisualizerPreferences(defaults: defaults)
            preferences.switchScope(personA)
            #expect(preferences.setStyle(.ribbonNebula, context: preferences.contextID))
            let corrupt = Data("{\"version\":99}".utf8)
            defaults.set(corrupt, forKey: key(personA))
            #expect(!preferences.setStyle(.glassCurrent, context: preferences.contextID))
            #expect(preferences.persistenceIssue != nil && !preferences.canEdit)
            #expect(preferences.style == .ribbonNebula && preferences.overrideColors == nil)
            #expect(defaults.data(forKey: key(personA)) == corrupt)
            #expect(preferences.reset(context: preferences.contextID))
            #expect(preferences.canEdit && preferences.style == .luminousSilk)
        }
    }

    @Test func malformedScopeFailsClosedAndCannotAddressAnArbitraryDefaultsKey() throws {
        try isolated { defaults, suite in
            let preferences = PrismVisualizerPreferences(defaults: defaults)
            preferences.switchScope(personA)
            #expect(preferences.setStyle(.orbitLoom, context: preferences.contextID))
            let before = try #require(defaults.persistentDomain(forName: suite)) as NSDictionary
            preferences.switchScope("not-a-generated-person-scope")
            #expect(preferences.scopeID == nil && !preferences.canEdit && preferences.moods.isEmpty)
            #expect(!preferences.reset(context: preferences.contextID))
            #expect((try #require(defaults.persistentDomain(forName: suite)) as NSDictionary) == before)
            preferences.switchScope(personA)
            #expect(preferences.style == .orbitLoom)
        }
    }
}
