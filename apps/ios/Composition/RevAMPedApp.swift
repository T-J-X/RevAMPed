import SwiftUI
import Foundation

#if DEBUG && REVAMPED_DEVICE_IMPORT_QA
import CryptoKit
import LibraryStore
import RevAMPedDomain
import Synchronization
@testable import PlexKit
#endif

@main
struct RevAMPedApp: App {
    @State private var model: AppModel
    @State private var appIconController: AppIconController
    @Environment(\.scenePhase) private var scenePhase
    private let interfaceDefaults: UserDefaults?
    #if DEBUG && REVAMPED_DEVICE_IMPORT_QA
    private let importQA: DeviceImportQAContext
    #endif

    init() {
        #if DEBUG && REVAMPED_DEVICE_IMPORT_QA
        let context: DeviceImportQAContext
        do { context = try DeviceImportQAContext() }
        catch { fatalError("Device import QA setup failed. Use the dedicated QA app, run UUID and frozen staged inputs.") }
        importQA = context
        interfaceDefaults = context.defaults
        let composition = AppModel(preferences: context.defaults, plex: context.client,
                                   storageRoot: context.root, libraryStore: context.store)
        composition.initialDestination = .library
        #else
        guard !ProcessInfo.processInfo.arguments.contains("--device-import-qa"),
              Bundle.main.bundleIdentifier != "dev.revamped.ios.importqa" else {
            fatalError("Device import QA requires its dedicated compiled fixture configuration.")
        }
        let composition: AppModel
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--signed-out-study") {
            let run = UUID().uuidString
            guard let defaults = UserDefaults(suiteName: "dev.revamped.signed-out-study." + run),
                  !ProcessInfo.processInfo.arguments.contains("--design-study") else {
                fatalError("Use one isolated study at a time.")
            }
            let root = FileManager.default.temporaryDirectory.appending(path: "RevAMPed-SignedOut-" + run,
                                                                      directoryHint: .isDirectory)
            interfaceDefaults = defaults
            composition = AppModel(preferences: defaults, plex: .disconnectedStudy(), storageRoot: root)
        } else {
            interfaceDefaults = nil
            composition = AppModel()
        }
        #else
        interfaceDefaults = nil
        composition = AppModel()
        #endif
        #endif
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if composition.isDesignStudy, let index = arguments.firstIndex(of: "--destination"),
           arguments.indices.contains(index + 1), let start = MusicDestination(rawValue: arguments[index + 1]) {
            composition.initialDestination = start
        }
        #endif
        model = composition
        appIconController = AppIconController(defaults: interfaceDefaults ?? .standard, native: .live())
        composition.configureSystemIntegrations()
        IntegrationBridge.shared.registerAppDependencies()
    }

    private var appContent: some View {
        #if DEBUG && REVAMPED_DEVICE_IMPORT_QA
        VStack(spacing: 0) {
            Text("Import QA · generated sample audio")
                .font(.caption.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity).padding(.vertical, 5)
                .background(.bar)
                .allowsHitTesting(false)
                .accessibilityIdentifier("import.qa.banner")
            RootView(model: model, interfaceDefaults: interfaceDefaults)
        }
        #else
        RootView(model: model, interfaceDefaults: interfaceDefaults)
        #endif
    }

    var body: some Scene {
        WindowGroup {
            appContent
                .environment(appIconController)
                .onAppear { appIconController.reconcile() }
                #if DEBUG && REVAMPED_DEVICE_IMPORT_QA
                .onChange(of: model.isImportingMusic) { _, importing in
                    if !importing { importQA.checkpoint(model) }
                }
                .onChange(of: model.ambientPalette) { _, _ in importQA.checkpoint(model) }
                .onChange(of: model.playback.phase) { _, _ in importQA.checkpoint(model) }
                #endif
                .preferredColorScheme(model.appearance == "light" ? .light : model.appearance == "dark" ? .dark : nil)
                .task {
                    await model.restore()
                    #if DEBUG && REVAMPED_DEVICE_IMPORT_QA
                    importQA.checkpoint(model)
                    #endif
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active {
                        appIconController.reconcile()
                        model.listeningHistory.refreshOnForeground()
                    }
                    if phase != .active { Task { await model.persistQueue() } }
                }
        }
    }
}

#if DEBUG && REVAMPED_DEVICE_IMPORT_QA
private enum DeviceImportQAError: Error { case invalidSetup, unsafePath, missingInput, wrongInput }

@MainActor
private final class DeviceImportQAContext {
    let defaults: UserDefaults
    let root: URL
    let store: LibraryStore
    let client: PlexClient
    private let receipts: DeviceImportQAReceipts
    private var checkpointSequence = 0

    init() throws {
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.contains("--device-import-qa"), !arguments.contains("--design-study"),
              Bundle.main.bundleIdentifier == "dev.revamped.ios.importqa",
              let value = ProcessInfo.processInfo.environment["REVAMPED_DEVICE_IMPORT_QA_ID"],
              let id = UUID(uuidString: value), value.lowercased() == id.uuidString.lowercased() else {
            throw DeviceImportQAError.invalidSetup
        }
        let manager = FileManager.default
        let documents = try manager.url(for: .documentDirectory, in: .userDomainMask,
                                        appropriateFor: nil, create: false).resolvingSymlinksInPath()
        let inputBase = documents.appending(path: "Import QA", directoryHint: .isDirectory)
        let inputs = inputBase.appending(path: id.uuidString, directoryHint: .isDirectory)
        try Self.requireDirectory(inputBase, create: false)
        try Self.requireDirectory(inputs, create: false)
        for input in DeviceImportQAInput.frozen {
            let url = inputs.appending(path: input.filename)
            let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey])
            guard values.isSymbolicLink != true, values.isRegularFile == true,
                  values.fileSize == input.bytes else { throw DeviceImportQAError.missingInput }
            let bytes = try Data(contentsOf: url)
            let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
            guard hash == input.sha256 else { throw DeviceImportQAError.wrongInput }
        }
        let support = try manager.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                      appropriateFor: nil, create: true).resolvingSymlinksInPath()
        let base = support.appending(path: "RevAMPed-DeviceImportQA", directoryHint: .isDirectory)
        try Self.requireDirectory(base, create: true)
        root = base.appending(path: id.uuidString, directoryHint: .isDirectory)
        try Self.requireDirectory(root, create: true)
        try Self.rejectSymlinks(below: root)
        for suffix in ["Library", "Library/Media", "Artwork", "Lyrics", "Receipts"] {
            try Self.requireDirectory(root.appending(path: suffix, directoryHint: .isDirectory), create: true)
        }
        guard let preferences = UserDefaults(suiteName: "dev.revamped.device-import-qa.\(id.uuidString)") else {
            throw DeviceImportQAError.invalidSetup
        }
        defaults = preferences
        receipts = try DeviceImportQAReceipts(directory: root.appending(path: "Receipts", directoryHint: .isDirectory), runID: id)
        store = try LibraryStore(root: root.appending(path: "Library", directoryHint: .isDirectory))
        client = PlexClient(transport: DeviceImportQATransport(receipts: receipts),
                            credentialStore: DeviceImportQACredentials(receipts: receipts))
    }

    func checkpoint(_ model: AppModel) {
        checkpointSequence += 1
        let snapshot = DeviceImportQACheckpoint(
            scope: "Generated import QA. Real app state; denied Plex transport; no output-fidelity assertion.",
            libraryPresentationID: model.libraryPresentationID, libraryID: model.deviceLibraryID,
            accountID: model.accountID, authorizationAccountID: model.authorizationAccountID,
            phase: model.playback.phase.rawValue, elapsed: model.elapsed,
            deliveryDescription: model.deliveryDescription, queue: model.playback.snapshot,
            records: model.localMusicRecords, batch: model.musicImportBatch,
            palette: model.ambientPalette, counters: receipts.snapshot
        )
        receipts.writeCheckpoint(snapshot, sequence: checkpointSequence)
    }

    private static func requireDirectory(_ url: URL, create: Bool) throws {
        let standardized = url.standardizedFileURL
        let parent = standardized.deletingLastPathComponent().standardizedFileURL
        guard standardized.resolvingSymlinksInPath().path == standardized.path,
              parent.resolvingSymlinksInPath().path == parent.path else {
            throw DeviceImportQAError.unsafePath
        }
        let parentValues = try parent.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        guard parentValues.isSymbolicLink != true, parentValues.isDirectory == true else {
            throw DeviceImportQAError.unsafePath
        }
        if FileManager.default.fileExists(atPath: url.path) {
            let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
            guard values.isSymbolicLink != true, values.isDirectory == true else { throw DeviceImportQAError.unsafePath }
        } else {
            guard create else { throw DeviceImportQAError.missingInput }
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        }
    }

    private static func rejectSymlinks(below root: URL) throws {
        let failed = Mutex(false)
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isSymbolicLinkKey],
                                                              errorHandler: { @Sendable _, _ in
                                                                  failed.withLock { $0 = true }
                                                                  return false
                                                              }) else {
            throw DeviceImportQAError.unsafePath
        }
        for case let url as URL in enumerator {
            guard try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
                throw DeviceImportQAError.unsafePath
            }
        }
        guard !failed.withLock({ $0 }) else { throw DeviceImportQAError.unsafePath }
    }
}

private struct DeviceImportQAInput {
    let filename: String
    let bytes: Int
    let sha256: String
    static let frozen: [Self] = [
        .init(filename: "QA Blue One.m4a", bytes: 177384, sha256: "69fbbf1cb764535e489b21ed06a805b8cc9481394e6dd6c3b19733c3ba0ef3d9"),
        .init(filename: "QA Blue Two.m4a", bytes: 171710, sha256: "5d873cfcea7cb394a57294da260f9c1282cb09059483a6995618d96f5ab5e1b0"),
        .init(filename: "QA Amber One.m4a", bytes: 169325, sha256: "2575984c9dba997df4b71be48a9ca3ebce8e8f37e8255cb61e934abf05ef881e"),
        .init(filename: "QA Untagged Tone.wav", bytes: 1764044, sha256: "ea94d1d82a176ebc7d1d044a8788447a918cb76d050067f14b00f675e455b4a8"),
        .init(filename: "QA Partial Tone.wav", bytes: 1764044, sha256: "a291dc8061834261c97a8cf539e48205737454b69326f0f63773e4fb0c19e39a"),
        .init(filename: "QA Invalid Sample.flac", bytes: 71, sha256: "0503d7edba09c7ac92fdf3b518da8b6ba6c6919b2fc6dd3a0f415b9f306c417c")
    ]
}

private final class DeviceImportQAReceipts: Sendable {
    struct Counters: Codable, Sendable {
        let runID: UUID
        let processID: UUID
        var requests = 0
        var credentialReads = 0
        var credentialWrites = 0
        var credentialRemovals = 0
    }
    private let directory: URL
    private let counterURL: URL
    private let state: Mutex<Counters>
    var snapshot: Counters { state.withLock { $0 } }

    init(directory: URL, runID: UUID) throws {
        self.directory = directory
        let counters = Counters(runID: runID, processID: UUID())
        counterURL = directory.appending(path: "transport-\(counters.processID.uuidString).json")
        state = Mutex(counters)
        try Self.write(counters, to: counterURL, fresh: true)
    }

    func record(_ key: WritableKeyPath<Counters, Int>) {
        state.withLock { counters in
            counters[keyPath: key] += 1
            do { try Self.write(counters, to: counterURL, fresh: false) }
            catch { fatalError("Device import QA counter receipt could not be saved.") }
        }
    }

    func writeCheckpoint(_ checkpoint: DeviceImportQACheckpoint, sequence: Int) {
        let url = directory.appending(path: "checkpoint-\(checkpoint.counters.processID.uuidString)-\(sequence).json")
        do { try Self.write(checkpoint, to: url, fresh: true) }
        catch { fatalError("Device import QA checkpoint could not be saved.") }
    }

    private static func write<T: Encodable>(_ value: T, to url: URL, fresh: Bool) throws {
        guard url.deletingLastPathComponent().resolvingSymlinksInPath() == url.deletingLastPathComponent(),
              url.resolvingSymlinksInPath() == url else { throw DeviceImportQAError.unsafePath }
        if FileManager.default.fileExists(atPath: url.path) {
            guard !fresh, try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey]).isRegularFile == true else {
                throw DeviceImportQAError.unsafePath
            }
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(value).write(to: url, options: fresh ? .withoutOverwriting : .atomic)
    }
}

private final class DeviceImportQACredentials: CredentialStore {
    private let bytes = Mutex<Data?>(nil)
    private let receipts: DeviceImportQAReceipts
    init(receipts: DeviceImportQAReceipts) { self.receipts = receipts }
    func read() throws -> Data? { receipts.record(\.credentialReads); return bytes.withLock { $0 } }
    func write(_ data: Data) throws { receipts.record(\.credentialWrites); bytes.withLock { $0 = data } }
    func remove() throws { receipts.record(\.credentialRemovals); bytes.withLock { $0 = nil } }
}

private actor DeviceImportQATransport: PlexTransport {
    private let receipts: DeviceImportQAReceipts
    init(receipts: DeviceImportQAReceipts) { self.receipts = receipts }
    func send(_ request: URLRequest, maximumBytes: Int) async throws -> HTTPResult {
        receipts.record(\.requests)
        throw MusicError.serverUnavailable
    }
}

private struct DeviceImportQACheckpoint: Encodable {
    let scope: String
    let libraryPresentationID: UUID
    let libraryID: DeviceLibraryID?
    let accountID: String?
    let authorizationAccountID: String?
    let phase: String
    let elapsed: Double
    let deliveryDescription: String
    let queue: QueueSnapshot
    let records: [LocalMusicRecord]
    let batch: LocalMusicImportBatch?
    let palette: ArtworkPalette?
    let counters: DeviceImportQAReceipts.Counters
}
#endif
