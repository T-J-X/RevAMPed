import Foundation
import Observation
import Testing
@testable import PlaybackKit

private func profileDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appending(path: "revamped-eq-profiles-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
}

@Test @MainActor func presetsRoundTripDraftRevertRenameDuplicateAndDeleteWithoutLosingAudio() async throws {
    let directory = try profileDirectory(); defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appending(path: "profiles.json")
    let profiles = EqualizerProfiles()
    try await profiles.load(from: url)
    profiles.selectPreset(id: "factory.bass")
    var draft = profiles.settings; draft.gains[0] = 4.5
    profiles.edit(draft)
    #expect(profiles.hasUnsavedChanges)
    profiles.revertChanges()
    #expect(profiles.settings == .bassBoost)
    #expect(!profiles.hasUnsavedChanges)
    profiles.edit(draft)
    let id = try await profiles.savePreset(named: "  Night listening  ")
    #expect(profiles.selectedPresetName == "Night listening")
    #expect(!profiles.hasUnsavedChanges)
    try await profiles.renamePreset(id: id, to: "Evening")
    let copyID = try await profiles.duplicatePreset(id: id, named: "Evening copy")
    #expect(copyID != id)
    #expect(profiles.presets.first { $0.id == copyID }?.settings == draft)
    try await profiles.useCurrentAsDefault()
    let output = EqualizerOutputIdentity.category("wired", name: "Wired headphones")
    profiles.updateOutput(output)
    try await profiles.assignCurrentToOutput()
    try await profiles.deletePreset(id: id)
    #expect(profiles.settings == draft)
    #expect(profiles.selectedPresetID == nil)
    #expect(profiles.assignments.first?.presetID == nil)
    let restored = EqualizerProfiles()
    try await restored.load(from: url, migrating: .bright)
    restored.updateOutput(output)
    #expect(restored.settings == draft)
    #expect(restored.presets.first { $0.id == copyID }?.name == "Evening copy")
    #expect(!restored.presets.contains { $0.id == id })
}

@Test @MainActor func exactOutputCategoryAndSessionPriorityAreExplicitAndPersisted() async throws {
    let directory = try profileDirectory(); defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appending(path: "profiles.json")
    let profiles = EqualizerProfiles()
    try await profiles.load(from: url, migrating: .flat)
    let first = EqualizerOutputIdentity.systemIdentifier("raw-private-uid-first", name: "Headphones A", category: "bluetooth", categoryName: "Bluetooth audio")
    let second = EqualizerOutputIdentity.systemIdentifier("raw-private-uid-second", name: "Headphones B", category: "bluetooth", categoryName: "Bluetooth audio")
    profiles.updateOutput(first)
    profiles.selectPreset(id: "factory.bass")
    try await profiles.assignCurrentToOutput(useCategory: true)
    #expect(profiles.effectiveSource == "Output category profile")
    profiles.selectPreset(id: "factory.vocal")
    try await profiles.assignCurrentToOutput()
    #expect(profiles.effectiveSource == "This output’s profile")
    profiles.updateOutput(second)
    #expect(profiles.settings == .bassBoost)
    profiles.selectPreset(id: "factory.bright")
    profiles.updateOutput(first)
    #expect(profiles.settings == .bright)
    #expect(profiles.hasSessionOverride)
    profiles.clearSessionOverride()
    #expect(profiles.settings == .vocal)
    let restored = EqualizerProfiles()
    try await restored.load(from: url)
    restored.updateOutput(first)
    #expect(restored.settings == .vocal)
    try await restored.removeOutputAssignment(id: first.id)
    #expect(restored.settings == .bassBoost)
    restored.updateOutput(.systemDefault)
    #expect(restored.settings == .flat)
    let saved = try String(contentsOf: url, encoding: .utf8)
    #expect(!saved.contains("raw-private-uid"))
    #expect(!first.id.contains("raw-private-uid"))
    #expect(EqualizerOutputIdentity.systemIdentifier("", name: "Unidentified", category: "wired", categoryName: "Wired headphones").scope == .category)
}

@Test @MainActor func savedPresetEditsUpdateReferencesAndProtectFactories() async throws {
    let directory = try profileDirectory(); defer { try? FileManager.default.removeItem(at: directory) }
    let profiles = EqualizerProfiles(); try await profiles.load(from: directory.appending(path: "profiles.json"))
    profiles.selectPreset(id: "factory.vocal")
    await #expect(throws: EqualizerProfileError.factoryPreset) { try await profiles.saveChangesToSelectedPreset() }
    await #expect(throws: EqualizerProfileError.factoryPreset) { try await profiles.deletePreset(id: "factory.vocal") }
    let id = try await profiles.savePreset(named: "Focus")
    try await profiles.useCurrentAsDefault()
    profiles.updateOutput(.category("speaker", name: "Built-in speaker"))
    try await profiles.assignCurrentToOutput()
    var edited = profiles.settings; edited.preampDB = -7
    profiles.edit(edited)
    try await profiles.saveChangesToSelectedPreset()
    #expect(!profiles.hasUnsavedChanges)
    #expect(profiles.presets.first { $0.id == id }?.settings.preampDB == -7)
    profiles.clearSessionOverride()
    #expect(profiles.settings.preampDB == -7)
    profiles.updateOutput(.systemDefault)
    #expect(profiles.settings.preampDB == -7)
    await #expect(throws: EqualizerProfileError.duplicateName) { try await profiles.savePreset(named: "FOCUS") }
    await #expect(throws: EqualizerProfileError.invalidName) { try await profiles.savePreset(named: "\n") }
}

@Test @MainActor func updatingThenDeletingAPresetRetainsTheLatestRevertPoint() async throws {
    let directory = try profileDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let profiles = EqualizerProfiles()
    try await profiles.load(from: directory.appending(path: "profiles.json"))
    profiles.selectPreset(id: "factory.vocal")
    let id = try await profiles.savePreset(named: "Listening")
    var edited = profiles.settings
    edited.preampDB = -7
    profiles.edit(edited)
    try await profiles.saveChangesToSelectedPreset()
    try await profiles.deletePreset(id: id)
    #expect(!profiles.hasUnsavedChanges)
    #expect(profiles.selectedPresetID == nil)
    profiles.edit(.bright)
    profiles.revertChanges()
    #expect(profiles.settings == edited)
}

@Test @MainActor func outputAssignmentRejectsAReusedDisplayAfterARouteRoundTrip() async throws {
    let directory = try profileDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appending(path: "profiles.json")
    let profiles = EqualizerProfiles()
    try await profiles.load(from: url)
    let original = try Data(contentsOf: url)
    let first = EqualizerOutputIdentity.systemIdentifier("a", name: "Speakers", category: "usb", categoryName: "USB")
    let second = EqualizerOutputIdentity.systemIdentifier("b", name: "Speakers", category: "usb", categoryName: "USB")
    profiles.updateOutput(first)
    let displayed = profiles.outputGeneration
    profiles.selectPreset(id: "factory.bass")
    for output in [second, first] {
        profiles.updateOutput(output)
        await #expect(throws: EqualizerProfileError.outputChanged) {
            try await profiles.assignCurrentToOutput(expectedOutputGeneration: displayed)
        }
        #expect(profiles.assignments.isEmpty)
        #expect(try Data(contentsOf: url) == original)
    }
    try await profiles.assignCurrentToOutput(expectedOutputGeneration: profiles.outputGeneration)
    #expect(profiles.assignments.first?.id == first.id)
    #expect(profiles.settings == .bassBoost)
}

@Test @MainActor func selectionGenerationFencesOldGesturesWithoutBreakingDraftEdits() async throws {
    let directory = try profileDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let profiles = EqualizerProfiles()
    try await profiles.load(from: directory.appending(path: "profiles.json"), migrating: .flat)
    profiles.selectPreset(id: "factory.bass")
    let first = profiles.selectionGeneration
    let route = profiles.outputGeneration
    for increment in [1.0, 2.0, -1.5] {
        var draft = profiles.settings
        draft.gains[0] += increment
        profiles.edit(draft)
        #expect(profiles.selectionGeneration == first)
    }
    profiles.selectPreset(id: "factory.vocal")
    profiles.selectPreset(id: "factory.bass")
    #expect(first != profiles.selectionGeneration)
    #expect(profiles.outputGeneration == route)
    let selected = profiles.selectionGeneration
    profiles.revertChanges()
    #expect(profiles.selectionGeneration != selected)
    let saved = try await profiles.savePreset(named: "Desk")
    let previous = profiles.selectionGeneration
    try await profiles.renamePreset(id: saved, to: "Desk II")
    #expect(profiles.selectionGeneration == previous)
    try await profiles.deletePreset(id: saved)
    #expect(profiles.selectionGeneration != previous)
    #expect(profiles.settings == .bassBoost)
    let cleared = profiles.selectionGeneration
    profiles.clearSessionOverride()
    #expect(profiles.selectionGeneration != cleared)
    #expect(profiles.settings == .flat)
}

@Test @MainActor func unresolvedRouteForgetsAssignmentUntilItIsProvedAgain() async throws {
    let directory = try profileDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let profiles = EqualizerProfiles()
    try await profiles.load(from: directory.appending(path: "profiles.json"), migrating: .flat)
    let output = EqualizerOutputIdentity.systemIdentifier("a", name: "A", category: "usb", categoryName: "USB")
    profiles.updateOutput(output)
    profiles.selectPreset(id: "factory.bass")
    try await profiles.assignCurrentToOutput()
    let old = profiles.outputGeneration
    profiles.updateOutput(.systemDefault)
    #expect(profiles.settings == .flat)
    #expect(!profiles.hasSessionOverride)
    await #expect(throws: EqualizerProfileError.noOutput) {
        try await profiles.assignCurrentToOutput()
    }
    profiles.updateOutput(output)
    #expect(profiles.settings == .bassBoost)
    await #expect(throws: EqualizerProfileError.outputChanged) {
        try await profiles.assignCurrentToOutput(expectedOutputGeneration: old)
    }
    profiles.selectPreset(id: "factory.vocal")
    profiles.updateOutput(.systemDefault)
    #expect(profiles.settings == .vocal)
    profiles.updateOutput(output)
    #expect(profiles.settings == .vocal)
    profiles.clearSessionOverride()
    #expect(profiles.settings == .bassBoost)
    #expect(profiles.assignments.count == 1)
}

@Test @MainActor func categorySaveReevaluatesTheNewOutputWithoutReplacingANewerPreview() async throws {
    for preview in [false, true] {
        let directory = try profileDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let profiles = EqualizerProfiles()
        try await profiles.load(from: directory.appending(path: "profiles.json"), migrating: .flat)
        let first = EqualizerOutputIdentity.systemIdentifier("a", name: "A", category: "usb", categoryName: "USB")
        let second = EqualizerOutputIdentity.systemIdentifier("b", name: "B", category: "usb", categoryName: "USB")
        profiles.updateOutput(first)
        profiles.selectPreset(id: "factory.vocal")
        try await profiles.assignCurrentToOutput()
        #expect(!profiles.hasSessionOverride)
        // Synchronous observation changes the route after the target has been
        // captured, with no sleeps or assumptions about file system latency.
        withObservationTracking {
            _ = profiles.isSaving
        } onChange: {
            MainActor.assumeIsolated {
                profiles.updateOutput(second)
                if preview { profiles.selectPreset(id: "factory.bright") }
            }
        }
        try await profiles.assignCurrentToOutput(useCategory: true)
        #expect(profiles.output == second)
        #expect(profiles.settings == (preview ? EqualizerSettings.bright : .vocal))
        #expect(profiles.hasSessionOverride == preview)
        profiles.clearSessionOverride()
        #expect(profiles.settings == .vocal)
    }
}

@Test @MainActor func malformedOutputScopeCannotWidenAnAssignment() async throws {
    let directory = try profileDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appending(path: "profiles.json")
    let profiles = EqualizerProfiles()
    try await profiles.load(from: url)
    profiles.updateOutput(.category("speaker", name: "Speaker"))
    try await profiles.assignCurrentToOutput()
    let valid = try Data(contentsOf: url)
    var document = try #require(JSONSerialization.jsonObject(with: valid) as? [String: Any])
    var rows = try #require(document["assignments"] as? [[String: Any]])
    rows[0]["scope"] = "systemIdentifier"
    document["assignments"] = rows
    let mismatched = try JSONSerialization.data(withJSONObject: document)
    try mismatched.write(to: url)
    let reopened = EqualizerProfiles()
    await #expect(throws: EqualizerProfileError.invalidDocument) { try await reopened.load(from: url) }
    #expect(!reopened.isLoaded && reopened.assignments.isEmpty)
    #expect(try Data(contentsOf: url) == mismatched)
}

@Test @MainActor func corruptAndNewerProfileDocumentsArePreserved() async throws {
    let directory = try profileDirectory(); defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appending(path: "profiles.json")
    let bad = Data("not valid JSON".utf8); try bad.write(to: url)
    let profiles = EqualizerProfiles()
    await #expect(throws: EqualizerProfileError.invalidDocument) { try await profiles.load(from: url) }
    #expect(!profiles.isLoaded)
    #expect(try Data(contentsOf: url) == bad)
    await #expect(throws: EqualizerProfileError.notLoaded) { try await profiles.savePreset(named: "Cannot save") }
    try FileManager.default.removeItem(at: url)
    try await profiles.load(from: url)
    let valid = try Data(contentsOf: url)
    var object = try #require(JSONSerialization.jsonObject(with: valid) as? [String: Any])
    object["version"] = 999
    let future = try JSONSerialization.data(withJSONObject: object); try future.write(to: url)
    let another = EqualizerProfiles()
    await #expect(throws: EqualizerProfileError.unsupportedVersion) { try await another.load(from: url) }
    #expect(try Data(contentsOf: url) == future)
}

@Test @MainActor func failedAtomicSaveLeavesPublishedAndLastSavedPresetIntact() async throws {
    let directory = try profileDirectory(); defer { try? FileManager.default.removeItem(at: directory) }
    let folder = directory.appending(path: "settings")
    let url = folder.appending(path: "profiles.json")
    let profiles = EqualizerProfiles(); try await profiles.load(from: url)
    let id = try await profiles.savePreset(named: "Retained")
    let original = try Data(contentsOf: url)
    let backup = directory.appending(path: "preserved-settings")
    try FileManager.default.moveItem(at: folder, to: backup)
    try Data("blocks directory creation".utf8).write(to: folder)
    await #expect(throws: EqualizerProfileError.writeFailed) { try await profiles.renamePreset(id: id, to: "Must not appear") }
    #expect(profiles.presets.first { $0.id == id }?.name == "Retained")
    #expect(profiles.persistenceError != nil)
    #expect(!profiles.isSaving)
    #expect(try Data(contentsOf: backup.appending(path: "profiles.json")) == original)
}

#if canImport(AVFoundation)
@Test @MainActor func profileSelectionDrivesTheExistingPlaybackAuthority() async throws {
    let directory = try profileDirectory(); defer { try? FileManager.default.removeItem(at: directory) }
    let playback = PlaybackController()
    try await playback.equalizerProfiles.load(from: directory.appending(path: "profiles.json"), migrating: .vocal)
    #expect(playback.equalizerSettings == .vocal)
    playback.equalizerProfiles.selectPreset(id: "factory.bright")
    #expect(playback.equalizerSettings == .bright)
    playback.updateEqualizer(.bassBoost)
    #expect(playback.equalizerProfiles.settings == .bassBoost)
    #expect(playback.equalizerProfiles.hasUnsavedChanges)
    playback.equalizerProfiles.revertChanges()
    #expect(playback.equalizerSettings == .bright)
    playback.equalizerProfiles.clearSessionOverride()
    #expect(playback.equalizerSettings == .vocal)
}

#endif

@Test @MainActor func concurrentPresetSavesAreCommittedOrExplicitlyBusyWithoutLostSuccesses() async throws {
    let directory = try profileDirectory(); defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appending(path: "profiles.json")
    let profiles = EqualizerProfiles(); try await profiles.load(from: url)
    let results = await withTaskGroup(of: Result<String, EqualizerProfileError>.self) { group in
        for index in 0..<12 {
            group.addTask {
                do { return .success(try await profiles.savePreset(named: "Preset \(index)")) }
                catch { return .failure(error as? EqualizerProfileError ?? .writeFailed) }
            }
        }
        var results: [Result<String, EqualizerProfileError>] = []
        for await result in group { results.append(result) }
        return results
    }
    var successful: Set<String> = []
    for result in results {
        switch result {
        case .success(let id): successful.insert(id)
        case .failure(let error): #expect(error == .busy)
        }
    }
    #expect(!successful.isEmpty)
    #expect(Set(profiles.presets.filter { !$0.isFactory }.map(\.id)) == successful)
    let restored = EqualizerProfiles(); try await restored.load(from: url)
    #expect(Set(restored.presets.filter { !$0.isFactory }.map(\.id)) == successful)
}
