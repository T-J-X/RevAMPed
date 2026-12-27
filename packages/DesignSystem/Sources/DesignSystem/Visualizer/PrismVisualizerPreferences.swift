#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
import Observation
import RevAMPedDomain

/// The explicitly chosen source of decorative visualizer colours.
public enum PrismVisualizerColorSource: String, CaseIterable, Codable, Sendable {
    case artwork, mood, playlist

    /// The source label shown by native colour controls.
    public var displayName: String {
        switch self {
        case .artwork: "Artwork"
        case .mood: "Mood"
        case .playlist: "Playlist"
        }
    }
}

/// A saved three-swatch palette; its name is presentation rather than identity.
public struct PrismVisualizerMood: Codable, Hashable, Sendable, Identifiable {
    /// Stable identity retained when renaming or editing this mood.
    public let id: UUID
    /// A user-facing name; saving trims it and validates its bounds.
    public let name: String
    /// Explicit decorative sRGB colours, without artwork-extraction provenance.
    public let colors: PrismVisualizerColors

    /// Creates a new mood, or an edited value by supplying an existing mood's ID.
    public init(id: UUID = UUID(), name: String, colors: PrismVisualizerColors) {
        self.id = id
        self.name = name
        self.colors = colors
    }
}

/// A playlist identity inside the current verified person's preferences.
public enum PrismVisualizerPlaylistKey: Codable, Hashable, Sendable {
    case local(UUID)
    case plex(serverID: String, ratingKey: String)
}

/// Person-scoped visualizer choices. Renderer enablement and quality remain transient.
@MainActor @Observable
public final class PrismVisualizerPreferences {
    /// The opaque verified-person scope, or nil while locked/unverified.
    public private(set) var scopeID: String?
    /// Capture this when opening controls/editors and supply it on every commit.
    public private(set) var contextID = UUID()
    /// The saved composition, independent of renderer enablement.
    public private(set) var style: PrismVisualizerStyle = .luminousSilk
    /// Source intent survives deletion or absence of its selected custom palette.
    public private(set) var colorSource: PrismVisualizerColorSource = .artwork
    /// This person's saved moods; empty while scope is nil.
    public private(set) var moods: [PrismVisualizerMood] = []
    /// Selected identity, which may refer to a deleted mood until explicitly changed.
    public private(set) var selectedMoodID: UUID?
    /// Explicit playlist selection; a queue's origin is never inferred here.
    public private(set) var selectedPlaylistKey: PrismVisualizerPlaylistKey?
    /// A safe readable recovery explanation, without stored content or credentials.
    public private(set) var persistenceIssue: String?

    private var playlistPalettes: [PlaylistPalette] = []
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var loadedData: Data?

    nonisolated static let storagePrefix = "com.revamped.visualizer.preferences.v1."
    nonisolated static let maximumMoods = 100
    nonisolated static let maximumPlaylistPalettes = 500
    nonisolated static let maximumSnapshotBytes = 256 * 1_024

    /// Inject a separate UserDefaults suite for bounded fixtures or isolated studies.
    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Hashes exact verified account/profile identifiers; callers must never supply secrets or URLs.
    /// The versioned UTF-8 fields are length-framed; this is identity, not authentication/encryption.
    nonisolated public static func scopeID(authorizationAccountID: String, profileID: String) -> String {
        var canonical = Data("RevAMPed.PrismVisualizerPreferences.person.v1\0".utf8)
        for field in [authorizationAccountID, profileID] {
            let bytes = Data(field.utf8)
            var length = UInt64(bytes.count).bigEndian
            withUnsafeBytes(of: &length) { canonical.append(contentsOf: $0) }
            canonical.append(bytes)
        }
        return SHA256.hash(data: canonical).map { String(format: "%02x", $0) }.joined()
    }

    /// Hashes a genuine device-library identity in a namespace separate from verified Plex people.
    /// The canonical lowercase UUID is length-framed; this adds no authentication state.
    nonisolated public static func deviceScopeID(libraryID: UUID) -> String {
        var canonical = Data("RevAMPed.PrismVisualizerPreferences.device.v1\0".utf8)
        let bytes = Data(libraryID.uuidString.lowercased().utf8)
        var length = UInt64(bytes.count).bigEndian
        withUnsafeBytes(of: &length) { canonical.append(contentsOf: $0) }
        canonical.append(bytes)
        return SHA256.hash(data: canonical).map { String(format: "%02x", $0) }.joined()
    }

    /// Clears visible person data synchronously before loading a generated scope ID.
    /// Init/scope changes never write; malformed scope IDs fail closed to nil.
    public func switchScope(_ scopeID: String?) {
        let nextScope = scopeID.flatMap { Self.validScopeID($0) ? $0 : nil }
        guard nextScope != self.scopeID else { return }
        clearPersonState()
        contextID = UUID()
        self.scopeID = nextScope
        guard let nextScope else { return }

        apply(Self.defaultSnapshot)
        guard let stored = defaults.object(forKey: Self.storagePrefix + nextScope) else { return }
        guard let data = stored as? Data else {
            persistenceIssue = Self.unreadableIssue
            return
        }
        loadedData = data
        guard data.count <= Self.maximumSnapshotBytes else {
            persistenceIssue = "Saved visualizer preferences exceed the supported size. Reset this profile’s visualizer preferences to recover."
            return
        }
        do {
            let decoder = JSONDecoder()
            let header = try decoder.decode(VersionHeader.self, from: data)
            guard header.version == 1 else {
                persistenceIssue = "Saved visualizer preferences use an unsupported version. Reset this profile’s visualizer preferences to recover."
                return
            }
            let snapshot = try decoder.decode(Snapshot.self, from: data)
            guard Self.valid(snapshot) else {
                persistenceIssue = Self.unreadableIssue
                return
            }
            apply(snapshot)
        } catch {
            persistenceIssue = Self.unreadableIssue
        }
    }

    /// Ordinary edits require a verified scope and readable saved preferences.
    public var canEdit: Bool { scopeID != nil && persistenceIssue == nil }

    /// The selected saved mood, or nil for an absent/deleted selection.
    public var selectedMood: PrismVisualizerMood? {
        guard let selectedMoodID else { return nil }
        return moods.first { $0.id == selectedMoodID }
    }

    /// Only genuine custom selections override artwork. Nil means artwork/neutral fallback.
    public var overrideColors: PrismVisualizerColors? {
        guard scopeID != nil, persistenceIssue == nil else { return nil }
        switch colorSource {
        case .artwork: return nil
        case .mood: return selectedMood?.colors
        case .playlist:
            guard let selectedPlaylistKey else { return nil }
            return colors(forPlaylist: selectedPlaylistKey)
        }
    }

    /// Returns this person's saved playlist colours, never a guessed queue palette.
    public func colors(forPlaylist key: PrismVisualizerPlaylistKey) -> PrismVisualizerColors? {
        guard scopeID != nil, persistenceIssue == nil else { return nil }
        return playlistPalettes.first { $0.key == key }?.colors
    }

    /// Saves a composition only when the captured person context is current.
    @discardableResult public func setStyle(_ style: PrismVisualizerStyle, context: UUID) -> Bool {
        edit(context: context) { $0.style = style }
    }

    /// Chooses source intent without silently creating/selecting custom colours.
    @discardableResult public func setColorSource(_ source: PrismVisualizerColorSource, context: UUID) -> Bool {
        edit(context: context) { $0.colorSource = source }
    }

    /// Selects an existing mood or clears selection; source intent is unchanged.
    @discardableResult public func selectMood(_ id: UUID?, context: UUID) -> Bool {
        guard id == nil || moods.contains(where: { $0.id == id }) else { return false }
        return edit(context: context) { $0.selectedMoodID = id }
    }

    /// Inserts/updates a mood by UUID. Duplicate names are allowed; invalid names are refused.
    @discardableResult public func saveMood(_ mood: PrismVisualizerMood, context: UUID) -> Bool {
        let name = mood.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.validName(name) else { return false }
        let saved = PrismVisualizerMood(id: mood.id, name: name, colors: mood.colors)
        return edit(context: context) { snapshot in
            if let index = snapshot.moods.firstIndex(where: { $0.id == mood.id }) {
                snapshot.moods[index] = saved
            } else {
                snapshot.moods.append(saved)
            }
        }
    }

    /// Removes one mood; a missing selected palette keeps explicit fallback intent.
    @discardableResult public func removeMood(_ id: UUID, context: UUID) -> Bool {
        guard moods.contains(where: { $0.id == id }) else { return false }
        return edit(context: context) { $0.moods.removeAll { $0.id == id } }
    }

    /// Selects a playlist even before custom colours exist, or clears the selection.
    @discardableResult public func selectPlaylist(_ key: PrismVisualizerPlaylistKey?, context: UUID) -> Bool {
        guard key.map(Self.validPlaylistKey) ?? true else { return false }
        return edit(context: context) { $0.selectedPlaylistKey = key }
    }

    /// Saves colours for the exact local UUID or Plex server/playlist pair.
    @discardableResult public func setPlaylistColors(_ colors: PrismVisualizerColors,
                                                    for key: PrismVisualizerPlaylistKey, context: UUID) -> Bool {
        guard Self.validPlaylistKey(key) else { return false }
        return edit(context: context) { snapshot in
            let palette = PlaylistPalette(key: key, colors: colors)
            if let index = snapshot.playlistPalettes.firstIndex(where: { $0.key == key }) {
                snapshot.playlistPalettes[index] = palette
            } else {
                snapshot.playlistPalettes.append(palette)
            }
        }
    }

    /// Removes only this playlist's override, retaining source/selection fallback intent.
    @discardableResult public func removePlaylistColors(for key: PrismVisualizerPlaylistKey, context: UUID) -> Bool {
        guard playlistPalettes.contains(where: { $0.key == key }) else { return false }
        return edit(context: context) { $0.playlistPalettes.removeAll { $0.key == key } }
    }

    /// Explicit recovery/reset affects only the current scope and rebuilds the six starters.
    /// A current context is required even when corrupt/unknown saved bytes prevent ordinary edits.
    @discardableResult public func reset(context: UUID) -> Bool {
        guard context == contextID, let scopeID else { return false }
        return persist(Self.defaultSnapshot, scopeID: scopeID)
    }

    private func edit(context: UUID, change: (inout Snapshot) -> Void) -> Bool {
        guard context == contextID, canEdit, let scopeID else { return false }
        let stored = defaults.object(forKey: Self.storagePrefix + scopeID)
        guard (stored == nil && loadedData == nil) || (stored as? Data == loadedData && stored is Data) else {
            persistenceIssue = "Saved visualizer preferences changed outside this session. Reopen this profile or reset its visualizer preferences before editing."
            return false
        }
        var snapshot = currentSnapshot
        change(&snapshot)
        guard Self.valid(snapshot) else { return false }
        return persist(snapshot, scopeID: scopeID)
    }

    private func persist(_ snapshot: Snapshot, scopeID: String) -> Bool {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            let data = try encoder.encode(snapshot)
            guard data.count <= Self.maximumSnapshotBytes else { return false }
            defaults.set(data, forKey: Self.storagePrefix + scopeID)
            loadedData = data
            apply(snapshot)
            persistenceIssue = nil
            return true
        } catch {
            return false
        }
    }

    private var currentSnapshot: Snapshot {
        Snapshot(version: 1, style: style, colorSource: colorSource, moods: moods,
                 selectedMoodID: selectedMoodID, selectedPlaylistKey: selectedPlaylistKey,
                 playlistPalettes: playlistPalettes)
    }

    private func apply(_ snapshot: Snapshot) {
        style = snapshot.style
        colorSource = snapshot.colorSource
        moods = snapshot.moods
        selectedMoodID = snapshot.selectedMoodID
        selectedPlaylistKey = snapshot.selectedPlaylistKey
        playlistPalettes = snapshot.playlistPalettes
    }

    private func clearPersonState() {
        scopeID = nil
        style = .luminousSilk
        colorSource = .artwork
        moods = []
        selectedMoodID = nil
        selectedPlaylistKey = nil
        playlistPalettes = []
        persistenceIssue = nil
        loadedData = nil
    }

    private static func validScopeID(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private static func validName(_ value: String) -> Bool {
        !value.isEmpty && value.count <= 80 && value.utf8.count <= 320
            && value == value.trimmingCharacters(in: .whitespacesAndNewlines)
            && value.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) }
    }

    private static func validPlaylistKey(_ key: PrismVisualizerPlaylistKey) -> Bool {
        switch key {
        case .local: true
        case .plex(let serverID, let ratingKey):
            validOpaqueID(serverID, maximumBytes: 256) && validOpaqueID(ratingKey, maximumBytes: 128)
        }
    }

    private static func validOpaqueID(_ value: String, maximumBytes: Int) -> Bool {
        !value.isEmpty && value.utf8.count <= maximumBytes
            && !value.contains("://")
            && value.unicodeScalars.allSatisfy {
                !CharacterSet.whitespacesAndNewlines.contains($0) && !CharacterSet.controlCharacters.contains($0)
            }
    }

    private static func valid(_ snapshot: Snapshot) -> Bool {
        snapshot.version == 1
            && snapshot.moods.count <= maximumMoods
            && snapshot.playlistPalettes.count <= maximumPlaylistPalettes
            && Set(snapshot.moods.map(\.id)).count == snapshot.moods.count
            && snapshot.moods.allSatisfy { validName($0.name) }
            && Set(snapshot.playlistPalettes.map(\.key)).count == snapshot.playlistPalettes.count
            && snapshot.playlistPalettes.allSatisfy { validPlaylistKey($0.key) }
            && (snapshot.selectedPlaylistKey.map(validPlaylistKey) ?? true)
    }

    private static var defaultSnapshot: Snapshot {
        let moods = starterMoods
        return Snapshot(version: 1, style: .luminousSilk, colorSource: .artwork, moods: moods,
                        selectedMoodID: moods.first?.id, selectedPlaylistKey: nil, playlistPalettes: [])
    }

    private static let unreadableIssue = "Saved visualizer preferences are unreadable. Reset this profile’s visualizer preferences to recover."

    private static let starterMoods: [PrismVisualizerMood] = [
        starter(1, "Focus", (0.16, 0.30, 0.94), (0.09, 0.75, 0.82), (0.70, 0.42, 1.00)),
        starter(2, "Energy", (1.00, 0.18, 0.34), (1.00, 0.49, 0.10), (0.94, 0.90, 0.16)),
        starter(3, "Night", (0.22, 0.10, 0.54), (0.08, 0.28, 0.68), (0.81, 0.25, 0.94)),
        starter(4, "Warm", (1.00, 0.37, 0.19), (0.98, 0.64, 0.20), (0.85, 0.22, 0.47)),
        starter(5, "Calm", (0.08, 0.67, 0.61), (0.20, 0.45, 0.90), (0.65, 0.91, 0.45)),
        starter(6, "Dream", (0.62, 0.27, 0.95), (0.96, 0.42, 0.75), (0.25, 0.80, 0.96))
    ]

    private static func starter(_ index: Int, _ name: String, _ primary: (Double, Double, Double),
                                _ secondary: (Double, Double, Double), _ accent: (Double, Double, Double)) -> PrismVisualizerMood {
        let id = UUID(uuid: (0x71, 0x4a, 0x66, 0xc0, 0xb8, 0x20, 0x4e, 0x79,
                             0xa3, 0xd6, 0x4c, 0x66, 0x00, 0x00, 0x00, UInt8(index)))
        return PrismVisualizerMood(id: id, name: name, colors: PrismVisualizerColors(
            primary: ArtworkColor(red: primary.0, green: primary.1, blue: primary.2),
            secondary: ArtworkColor(red: secondary.0, green: secondary.1, blue: secondary.2),
            accent: ArtworkColor(red: accent.0, green: accent.1, blue: accent.2)))
    }

    private struct VersionHeader: Decodable { let version: Int }

    private struct PlaylistPalette: Codable, Equatable {
        let key: PrismVisualizerPlaylistKey
        let colors: PrismVisualizerColors
    }

    private struct Snapshot: Codable {
        let version: Int
        var style: PrismVisualizerStyle
        var colorSource: PrismVisualizerColorSource
        var moods: [PrismVisualizerMood]
        var selectedMoodID: UUID?
        var selectedPlaylistKey: PrismVisualizerPlaylistKey?
        var playlistPalettes: [PlaylistPalette]
    }
}
