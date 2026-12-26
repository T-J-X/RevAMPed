import Foundation
import PlaybackKit

/// The Mac UI uses the shared preset identity and its sole persistence authority.
typealias MacEqualizerPreset = EqualizerPreset

enum MacEqualizerPreferenceError: Error, LocalizedError {
    case unreadableLegacy, unsupportedLegacyVersion, migrationConflict

    var errorDescription: String? {
        switch self {
        case .unreadableLegacy: "Previous equalizer preferences could not be migrated. The original preferences are preserved."
        case .unsupportedLegacyVersion: "Previous equalizer preferences use an unsupported version. The original preferences are preserved."
        case .migrationConflict: "Previous equalizer presets could not all be migrated. Saved presets and the original preferences are preserved."
        }
    }
}

/// Legacy defaults are read only. A completion marker prevents deleted imported presets from
/// reappearing; all ongoing settings, presets and output assignments live in the shared document.
@MainActor
enum MacEqualizerMigration {
    static let settingsKey = "revamped.mac.equalizer.settings"
    static let presetsKey = "revamped.mac.equalizer.presets"
    static let completionKey = "revamped.mac.equalizer.sharedMigration.v1"

    static func load(into profiles: EqualizerProfiles, from file: URL,
                     defaults: UserDefaults = .standard) async throws {
        let completed = defaults.bool(forKey: completionKey)
        let legacy = completed ? Snapshot() : try readLegacy(defaults)
        try await profiles.load(from: file, migrating: legacy.settings)
        guard !completed else { return }
        // Migration runs before account/queue restoration. Any temporary imported draft is
        // cleared so the saved global/output choice is the effective setting afterward.
        defer { profiles.clearSessionOverride() }
        for preset in legacy.presets {
            let name = try importName(for: preset, existing: profiles.presets)
            if let existing = profiles.presets.first(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }),
               !existing.isFactory, existing.settings.normalized == preset.settings.normalized { continue }
            profiles.edit(preset.settings)
            _ = try await profiles.savePreset(named: name)
        }
        defaults.set(true, forKey: completionKey)
    }

    private static func importName(for preset: LegacyPreset, existing: [EqualizerPreset]) throws -> String {
        // Stable collision resolution also makes an interrupted, partially committed import
        // retry without adding the same legacy custom preset twice.
        for attempt in 0...128 {
            let suffix = attempt == 0 ? "" : (attempt == 1 ? " (Imported)" : " (Imported \(attempt))")
            let candidate = String(preset.name.prefix(80 - suffix.count)) + suffix
            guard let match = existing.first(where: { $0.name.localizedCaseInsensitiveCompare(candidate) == .orderedSame }) else {
                return candidate
            }
            if !match.isFactory, match.settings.normalized == preset.settings.normalized { return candidate }
        }
        throw MacEqualizerPreferenceError.migrationConflict
    }

    private static func readLegacy(_ defaults: UserDefaults) throws -> Snapshot {
        var snapshot = Snapshot()
        if let data = try data(for: settingsKey, in: defaults) {
            guard let envelope = try? JSONDecoder().decode(SettingsEnvelope.self, from: data) else {
                throw MacEqualizerPreferenceError.unreadableLegacy
            }
            snapshot.settings = envelope.settings.normalized
        }
        if let data = try data(for: presetsKey, in: defaults) {
            guard let envelope = try? JSONDecoder().decode(PresetsEnvelope.self, from: data),
                  envelope.presets.count <= 64,
                  Set(envelope.presets.map(\.id)).count == envelope.presets.count else {
                throw MacEqualizerPreferenceError.unreadableLegacy
            }
            let forbidden = CharacterSet.controlCharacters.union(.newlines)
            snapshot.presets = try envelope.presets.filter { !$0.isFactory }.map { preset in
                let name = preset.name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard (1...80).contains(name.count), preset.name.unicodeScalars.allSatisfy({ !forbidden.contains($0) }) else {
                    throw MacEqualizerPreferenceError.unreadableLegacy
                }
                return LegacyPreset(id: preset.id, name: name, settings: preset.settings.normalized, isFactory: false)
            }
        }
        return snapshot
    }

    private static func data(for key: String, in defaults: UserDefaults) throws -> Data? {
        guard let raw = defaults.object(forKey: key) else { return nil }
        guard let data = raw as? Data,
              let header = try? JSONDecoder().decode(VersionHeader.self, from: data) else {
            throw MacEqualizerPreferenceError.unreadableLegacy
        }
        guard header.version == 1 else { throw MacEqualizerPreferenceError.unsupportedLegacyVersion }
        return data
    }

    private struct Snapshot { var settings: EqualizerSettings?; var presets: [LegacyPreset] = [] }
    private struct VersionHeader: Decodable { let version: Int }
    private struct SettingsEnvelope: Decodable { let version: Int; let settings: EqualizerSettings }
    private struct PresetsEnvelope: Decodable { let version: Int; let presets: [LegacyPreset] }
    private struct LegacyPreset: Decodable {
        let id: UUID
        let name: String
        let settings: EqualizerSettings
        let isFactory: Bool
    }
}
