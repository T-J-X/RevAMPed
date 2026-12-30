#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
import Observation

/// The supported scope of an output assignment, never inferred from a friendly name.
public enum EqualizerOutputScope: String, Codable, Sendable { case systemDefault, category, systemIdentifier }

/// System identifiers are hashed locally and never exposed as display labels.
public struct EqualizerOutputIdentity: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let displayName: String
    public let scope: EqualizerOutputScope
    public let categoryID: String?
    public let categoryName: String?
    public var scopeDescription: String {
        switch scope {
        case .systemDefault: "No specific output identified; using the global default."
        case .category: "Applies to all outputs of this type. The system does not identify this accessory separately."
        case .systemIdentifier: "Matches this system-assigned output identifier. If it changes, the category or global default applies."
        }
    }
    public static let systemDefault = Self(id: "system-default", displayName: "System output", scope: .systemDefault, categoryID: nil, categoryName: nil)
    public static func category(_ key: String, name: String) -> Self {
        Self(id: "category:\(hash(key))", displayName: name, scope: .category, categoryID: nil, categoryName: nil)
    }
    /// Supply only an identifier returned by the platform, such as AVAudioSession port UID or Core Audio device UID.
    public static func systemIdentifier(_ uid: String, name: String, category key: String, categoryName: String) -> Self {
        guard !uid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .category(key, name: categoryName) }
        return Self(id: "output:\(hash(key + "\u{0}" + uid))", displayName: name, scope: .systemIdentifier,
                    categoryID: category(key, name: categoryName).id, categoryName: categoryName)
    }
    private static func hash(_ value: String) -> String { SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined() }
}

/// A saved preset is immutable through selection; edits remain a separate live draft.
public struct EqualizerPreset: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public var name: String
    public var settings: EqualizerSettings
    public let isFactory: Bool
    public static let factory: [Self] = [
        .init(id: "factory.flat", name: "Flat", settings: .flat, isFactory: true),
        .init(id: "factory.bass", name: "Bass boost", settings: .bassBoost, isFactory: true),
        .init(id: "factory.vocal", name: "Vocal", settings: .vocal, isFactory: true),
        .init(id: "factory.bright", name: "Bright", settings: .bright, isFactory: true)
    ]
}

/// Assignments retain a settings snapshot even if their named preset is later removed.
public struct EqualizerOutputAssignment: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public var outputName: String
    public var scope: EqualizerOutputScope
    public var presetID: String?
    public var settings: EqualizerSettings

    fileprivate var hasMatchingScope: Bool {
        let prefix: String
        switch scope {
        case .category: prefix = "category:"
        case .systemIdentifier: prefix = "output:"
        case .systemDefault: return false
        }
        let suffix = id.utf8.dropFirst(prefix.utf8.count)
        return id.hasPrefix(prefix) && suffix.count == 64 &&
            suffix.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

/// User-action errors are sanitized and leave the last durable document intact.
public enum EqualizerProfileError: Error, Equatable, Sendable, LocalizedError {
    case outputChanged
    case notLoaded, busy, invalidName, duplicateName, missingPreset, factoryPreset, noOutput, limitReached, invalidDocument, unsupportedVersion, readFailed, writeFailed
    public var errorDescription: String? {
        switch self {
        case .notLoaded: "Saved equalizer settings are not ready yet."
        case .busy: "Wait for the current equalizer save to finish."
        case .invalidName: "Use a preset name with 1–80 characters."
        case .duplicateName: "A preset already uses that name. Choose another name."
        case .missingPreset: "That preset is no longer available."
        case .factoryPreset: "Factory presets cannot be changed. Save a custom copy instead."
        case .outputChanged: "The audio output changed. Review the current output before saving."
        case .noOutput: "The system has not identified an output. Use the global default instead."
        case .limitReached: "The local limit of 128 presets or output assignments has been reached."
        case .invalidDocument: "Saved equalizer settings could not be read. The existing file has been preserved."
        case .unsupportedVersion: "These equalizer settings were saved by a newer version of the app."
        case .readFailed: "Saved equalizer settings could not be opened."
        case .writeFailed: "Equalizer changes could not be saved. Your previous saved settings are intact."
        }
    }
}

private struct EqualizerSelection: Codable, Equatable, Sendable {
    var presetID: String?
    var settings: EqualizerSettings
}

private struct EqualizerProfileDocument: Codable, Sendable {
    var version = 1
    var defaultSelection: EqualizerSelection
    var presets: [EqualizerPreset] = []
    var assignments: [EqualizerOutputAssignment] = []
    func validated() throws -> Self {
        guard version == 1 else { throw EqualizerProfileError.unsupportedVersion }
        let names = (EqualizerPreset.factory + presets).map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).folding(options: .caseInsensitive, locale: .current) }
        guard presets.count <= 128, assignments.count <= 128,
              Set(names).count == names.count,
              Set(presets.map(\.id)).count == presets.count, Set(assignments.map(\.id)).count == assignments.count,
              presets.allSatisfy({ !$0.isFactory && $0.id.hasPrefix("custom.") && !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.name.count <= 80 && !$0.name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) }),
              assignments.allSatisfy(\.hasMatchingScope) else { throw EqualizerProfileError.invalidDocument }
        var result = self
        result.defaultSelection.settings = defaultSelection.settings.normalized
        for index in result.presets.indices { result.presets[index].settings = result.presets[index].settings.normalized }
        for index in result.assignments.indices { result.assignments[index].settings = result.assignments[index].settings.normalized }
        let ids = Set(EqualizerPreset.factory.map(\.id) + result.presets.map(\.id))
        if let id = result.defaultSelection.presetID, !ids.contains(id) { result.defaultSelection.presetID = nil }
        for index in result.assignments.indices {
            if let id = result.assignments[index].presetID, !ids.contains(id) { result.assignments[index].presetID = nil }
        }
        return result
    }
}

/// File work runs on its own actor. Atomic replacement commits one complete document.
private actor EqualizerProfileStorage {
    let url: URL
    init(url: URL) { self.url = url }
    func load() throws -> EqualizerProfileDocument? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            guard (attributes[.size] as? NSNumber)?.intValue ?? Int.max <= 512 * 1024 else { throw EqualizerProfileError.invalidDocument }
            let data = try Data(contentsOf: url)
            return try JSONDecoder().decode(EqualizerProfileDocument.self, from: data).validated()
        } catch let error as EqualizerProfileError { throw error }
        catch is DecodingError { throw EqualizerProfileError.invalidDocument }
        catch { throw EqualizerProfileError.readFailed }
    }
    func save(_ document: EqualizerProfileDocument) throws {
        do {
            let data = try JSONEncoder().encode(document.validated())
            guard data.count <= 512 * 1024 else { throw EqualizerProfileError.limitReached }
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch let error as EqualizerProfileError { throw error }
        catch { throw EqualizerProfileError.writeFailed }
    }
}

/// One controller-owned library governs saved choices and their effective precedence.
/// The live editor override is deliberately session-scoped; explicit defaults/assignments persist.
@MainActor @Observable
public final class EqualizerProfiles {
    public private(set) var presets = EqualizerPreset.factory
    public private(set) var assignments: [EqualizerOutputAssignment] = []
    public private(set) var selectedPresetID: String?
    public private(set) var settings = EqualizerSettings()
    public private(set) var output = EqualizerOutputIdentity.systemDefault
    /// A returned device can carry different settings even when its UID is unchanged.
    public private(set) var outputGeneration = UUID()
    /// A draft gesture may continue across its own edits, never across a new selection.
    public private(set) var selectionGeneration = UUID()
    public private(set) var effectiveSource = "Global default"
    public private(set) var persistenceError: String?
    public private(set) var isSaving = false
    public private(set) var isLoaded = false
    public var selectedPresetName: String? { presets.first { $0.id == selectedPresetID }?.name }
    public var hasSessionOverride: Bool { sessionOverride != nil }
    public var hasUnsavedChanges: Bool {
        let saved = presets.first { $0.id == selectedPresetID }?.settings ?? baseline.settings
        return settings != saved
    }
    @ObservationIgnored var applySettings: (@MainActor (EqualizerSettings) -> Void)?
    @ObservationIgnored private var document = EqualizerProfileDocument(defaultSelection: .init(settings: .init()))
    @ObservationIgnored private var baseline = EqualizerSelection(settings: .init())
    @ObservationIgnored private var sessionOverride: EqualizerSelection?
    @ObservationIgnored private var storage: EqualizerProfileStorage?
    @ObservationIgnored private var editRevision: UInt64 = 0

    public init() {}

    /// Loads once from an app-owned file; migration is used only if no document exists.
    public func load(from url: URL, migrating legacy: EqualizerSettings? = nil) async throws {
        guard !isSaving else { throw EqualizerProfileError.busy }
        guard !isLoaded else { return }
        guard url.isFileURL else { throw EqualizerProfileError.readFailed }
        isSaving = true; defer { isSaving = false }
        do {
            let store = EqualizerProfileStorage(url: url)
            let existing = try await store.load()
            let loaded = existing ?? EqualizerProfileDocument(defaultSelection: .init(settings: (legacy ?? settings).normalized))
            if existing == nil { try await store.save(loaded) }
            storage = store; document = loaded; isLoaded = true; persistenceError = nil
            publishDocument(); applyEffectiveSelection()
        } catch {
            persistenceError = error.localizedDescription
            throw error
        }
    }
    /// Previews a draft without changing any saved preset or output assignment.
    public func edit(_ settings: EqualizerSettings) {
        editRevision &+= 1
        self.settings = settings.normalized
        sessionOverride = .init(presetID: selectedPresetID, settings: self.settings)
        effectiveSource = "Session override"
        applySettings?(self.settings)
    }
    /// A selected preset becomes a session override; saving a default/assignment is explicit.
    public func selectPreset(id: String) {
        guard let preset = presets.first(where: { $0.id == id }) else { return }
        editRevision &+= 1
        baseline = .init(presetID: id, settings: preset.settings)
        sessionOverride = baseline; applyEffectiveSelection()
    }
    public func revertChanges() {
        editRevision &+= 1
        let restored = presets.first { $0.id == selectedPresetID }.map { EqualizerSelection(presetID: $0.id, settings: $0.settings) } ?? baseline
        sessionOverride = restored; applyEffectiveSelection()
    }
    public func clearSessionOverride() { editRevision &+= 1; sessionOverride = nil; applyEffectiveSelection() }
    public func updateOutput(_ identity: EqualizerOutputIdentity) {
        guard output != identity else { return }
        outputGeneration = UUID()
        output = identity; applyEffectiveSelection()
    }
    /// Saves a new named preset; edits made during the write remain an unsaved draft.
    @discardableResult public func savePreset(named name: String) async throws -> String {
        let title = try validateName(name)
        guard document.presets.count < 128 else { throw EqualizerProfileError.limitReached }
        let preset = EqualizerPreset(id: "custom.\(UUID().uuidString.lowercased())", name: title, settings: settings, isFactory: false)
        var candidate = document; candidate.presets.append(preset)
        let revision = editRevision
        let route = outputGeneration
        try await persist(candidate)
        if editRevision == revision, outputGeneration == route {
            baseline = .init(presetID: preset.id, settings: preset.settings)
            sessionOverride = baseline; applyEffectiveSelection()
        }
        return preset.id
    }
    /// Commits edits to the selected custom preset and updates assignments referencing it.
    public func saveChangesToSelectedPreset() async throws {
        guard let id = selectedPresetID, let index = document.presets.firstIndex(where: { $0.id == id }) else { throw EqualizerProfileError.factoryPreset }
        let savedSettings = settings
        var candidate = document; candidate.presets[index].settings = savedSettings
        if candidate.defaultSelection.presetID == id { candidate.defaultSelection.settings = savedSettings }
        for index in candidate.assignments.indices where candidate.assignments[index].presetID == id { candidate.assignments[index].settings = savedSettings }
        try await persist(candidate)
        if baseline.presetID == id { baseline.settings = savedSettings }
        if !hasSessionOverride { applyEffectiveSelection() }
    }
    public func renamePreset(id: String, to name: String) async throws {
        let title = try validateName(name, excluding: id)
        guard let index = document.presets.firstIndex(where: { $0.id == id }) else { throw presetMutationError(id) }
        var candidate = document; candidate.presets[index].name = title
        try await persist(candidate)
    }
    @discardableResult public func duplicatePreset(id: String, named name: String) async throws -> String {
        let title = try validateName(name)
        guard let preset = presets.first(where: { $0.id == id }) else { throw EqualizerProfileError.missingPreset }
        guard document.presets.count < 128 else { throw EqualizerProfileError.limitReached }
        let copy = EqualizerPreset(id: "custom.\(UUID().uuidString.lowercased())", name: title, settings: preset.settings, isFactory: false)
        var candidate = document; candidate.presets.append(copy)
        try await persist(candidate); return copy.id
    }
    /// Removing a named preset never removes the effective audio settings or output profiles.
    public func deletePreset(id: String) async throws {
        guard document.presets.contains(where: { $0.id == id }) else { throw presetMutationError(id) }
        var candidate = document; candidate.presets.removeAll { $0.id == id }
        if candidate.defaultSelection.presetID == id { candidate.defaultSelection.presetID = nil }
        for index in candidate.assignments.indices where candidate.assignments[index].presetID == id { candidate.assignments[index].presetID = nil }
        try await persist(candidate)
        if selectedPresetID == id {
            selectionGeneration = UUID()
            baseline.presetID = nil; sessionOverride?.presetID = nil; selectedPresetID = nil
        }
    }
    public func useCurrentAsDefault() async throws {
        var candidate = document
        candidate.defaultSelection = .init(presetID: selectedPresetID, settings: settings)
        try await persist(candidate)
        if !hasSessionOverride { applyEffectiveSelection() }
    }
    /// Category assignment is an explicit broader choice when a system identifier is available.
    public func assignCurrentToOutput(useCategory: Bool = false, expectedOutputGeneration: UUID? = nil) async throws {
        if let expectedOutputGeneration, expectedOutputGeneration != outputGeneration {
            throw EqualizerProfileError.outputChanged
        }
        guard output.scope != .systemDefault else { throw EqualizerProfileError.noOutput }
        let id = useCategory ? output.categoryID ?? output.id : output.id
        let name = useCategory ? output.categoryName ?? output.displayName : output.displayName
        let scope: EqualizerOutputScope = useCategory ? .category : output.scope
        let assignment = EqualizerOutputAssignment(id: id, outputName: name, scope: scope, presetID: selectedPresetID, settings: settings)
        var candidate = document
        if let index = candidate.assignments.firstIndex(where: { $0.id == id }) { candidate.assignments[index] = assignment }
        else { guard candidate.assignments.count < 128 else { throw EqualizerProfileError.limitReached }; candidate.assignments.append(assignment) }
        let revision = editRevision
        let route = outputGeneration
        try await persist(candidate)
        if editRevision == revision, outputGeneration == route { sessionOverride = nil }
        // A category assignment can also apply to the new device. Respect
        // any preview made while the file was being written.
        if !hasSessionOverride { applyEffectiveSelection() }
    }
    public func removeOutputAssignment(id: String) async throws {
        var candidate = document; candidate.assignments.removeAll { $0.id == id }
        try await persist(candidate); applyEffectiveSelection()
    }
    private func persist(_ candidate: EqualizerProfileDocument) async throws {
        guard let storage, isLoaded else { throw EqualizerProfileError.notLoaded }
        guard !isSaving else { throw EqualizerProfileError.busy }
        isSaving = true; defer { isSaving = false }
        do {
            try await storage.save(candidate)
            document = candidate; persistenceError = nil; publishDocument()
        } catch { persistenceError = error.localizedDescription; throw error }
    }
    private func publishDocument() { presets = EqualizerPreset.factory + document.presets; assignments = document.assignments }
    private func applyEffectiveSelection() {
        selectionGeneration = UUID()
        let selected: EqualizerSelection
        if let sessionOverride { selected = sessionOverride; effectiveSource = "Session override" }
        else if let assignment = assignments.first(where: { $0.id == output.id }) {
            selected = .init(presetID: assignment.presetID, settings: assignment.settings)
            effectiveSource = assignment.scope == .category ? "Output category profile" : "This output’s profile"
        } else if let category = output.categoryID, let assignment = assignments.first(where: { $0.id == category }) {
            selected = .init(presetID: assignment.presetID, settings: assignment.settings); effectiveSource = "Output category profile"
        } else { selected = document.defaultSelection; effectiveSource = "Global default" }
        settings = selected.settings.normalized; selectedPresetID = selected.presetID
        if sessionOverride == nil { baseline = selected }
        applySettings?(settings)
    }
    private func validateName(_ value: String, excluding id: String? = nil) throws -> String {
        let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 80, !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { throw EqualizerProfileError.invalidName }
        guard !presets.contains(where: { $0.id != id && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) else { throw EqualizerProfileError.duplicateName }
        return name
    }
    private func presetMutationError(_ id: String) -> EqualizerProfileError { presets.contains { $0.id == id && $0.isFactory } ? .factoryPreset : .missingPreset }
}
