import Foundation
import Observation
import RevAMPedDomain
import SwiftUI
import Synchronization
import UniformTypeIdentifiers

/// The displayed device library, captured before any provider callback can run.
struct MacLocalMusicDropContext: Equatable, Sendable {
    let library: DeviceLibraryID
    let session: UUID
    let presentation: UUID
}

/// Acquisition only. The existing app model/importer owns copying, decoding and commits.
@MainActor
extension View {
    func macLocalMusicDropTarget(
        context: MacLocalMusicDropContext?, canImport: Bool,
        admission: @escaping @MainActor (MacLocalMusicDropContext) -> Bool,
        importMusic: @escaping @MainActor (MacLocalMusicDropContext, [URL]) async -> Bool,
        showImport: @escaping @MainActor () -> Void
    ) -> some View {
        modifier(MacLocalMusicDropModifier(context: context, canImport: canImport,
            admission: admission, importMusic: importMusic, showImport: showImport))
    }
}

@MainActor
private struct MacLocalMusicDropModifier: ViewModifier {
    let context: MacLocalMusicDropContext?
    let canImport: Bool
    let admission: @MainActor (MacLocalMusicDropContext) -> Bool
    let importMusic: @MainActor (MacLocalMusicDropContext, [URL]) async -> Bool
    let showImport: @MainActor () -> Void
    @State private var controller = MacMusicDropController()
    @State private var isTargeted = false

    func body(content: Content) -> some View {
        content
            .onDrop(of: [UTType.fileURL], isTargeted: $isTargeted) { providers in
                // Apple requires the loads themselves to begin before onDrop returns.
                controller.begin(providers: providers.map(MacMusicDropProvider.init),
                    context: context, admission: admission, importMusic: importMusic)
            }
            .overlay {
                if isTargeted {
                    RoundedRectangle(cornerRadius: 16)
                        .strokeBorder(.tint, style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
                        .padding(6)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .overlay(alignment: .top) {
                if isTargeted || controller.isAcquiring || controller.notice != nil {
                    notice
                        .padding(12)
                        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16))
                        .padding(12)
                }
            }
            .onAppear { controller.update(context: context, canImport: canImport, isVisible: true) }
            .onChange(of: context) { _, value in
                controller.update(context: value, canImport: canImport, isVisible: true)
            }
            .onChange(of: canImport) { _, value in
                controller.update(context: context, canImport: value, isVisible: true)
            }
            .onDisappear { controller.update(context: context, canImport: canImport, isVisible: false) }
    }

    private var notice: some View {
        HStack(alignment: .center, spacing: 12) {
            if controller.isAcquiring {
                ProgressView().controlSize(.small)
                Text("Reading dropped files…")
                Spacer(minLength: 8)
                Button("Cancel") { controller.cancelAcquisition() }
                    .accessibilityIdentifier("local-music-drop-cancel")
            } else {
                Image(systemName: controller.notice?.symbol ?? "arrow.down.doc")
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    if let notice = controller.notice {
                        notice.text
                    } else if context == nil {
                        Text("Choose On This Mac before dropping music.")
                    } else if !canImport {
                        Text("Your music library is not ready to receive this drop. View Import for details.")
                    } else {
                        Text("Drop music into On This Mac")
                            .fontWeight(.semibold)
                        Text("View Import for progress and results.")
                            .foregroundStyle(.secondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("View Import", systemImage: "doc.badge.plus", action: showImport)
                    .accessibilityIdentifier("local-music-drop-view-import")
                if controller.notice != nil {
                    Button("Dismiss", systemImage: "xmark") { controller.dismissNotice() }
                        .labelStyle(.iconOnly)
                        .help("Dismiss drop notice")
                }
            }
        }
        .font(.callout)
        .buttonStyle(.glass)
        .accessibilityIdentifier("local-music-drop-notice")
    }
}

enum MacMusicDropNotice: Equatable {
    case unavailable, busy, tooMany, unsupported, cancelled, unreadable
    case submitted(files: Int, skipped: Int)

    var symbol: String {
        switch self {
        case .submitted: "doc.badge.plus"
        case .cancelled: "xmark.circle"
        default: "exclamationmark.circle"
        }
    }

    @MainActor var text: Text {
        switch self {
        case .unavailable: Text("This drop no longer belongs to the displayed library. Try again in On This Mac.")
        case .busy: Text("Your music library is not ready to receive this drop. View Import for details.")
        case .tooMany: Text("Add Music and drag and drop each accept up to 256 files at a time. Split larger selections into smaller groups.")
        case .unsupported: Text("This drop does not supply file URLs. Use Add Music to choose the files.")
        case .cancelled: Text("Reading dropped files was cancelled.")
        case .unreadable: Text("These dropped files could not be read. Use Add Music to try again.")
        case let .submitted(files, skipped):
            if skipped == 0 {
                Text("Sent \(files) files to import. View Import for results.")
            } else {
                Text("Sent \(files) files to import; \(skipped) could not be read. View Import for results.")
            }
        }
    }
}

/// The start closure must be called synchronously while the native drop is admitted.
struct MacMusicDropProvider {
    let supportsURL: Bool
    let start: @MainActor (@escaping @Sendable (URL?) -> Void) -> Progress?

    @MainActor init(_ provider: NSItemProvider) {
        supportsURL = provider.canLoadObject(ofClass: URL.self)
        start = { completion in
            provider.loadObject(ofClass: URL.self) { url, error in
                completion(error == nil ? url : nil)
            }
        }
    }

    init(supportsURL: Bool = true,
         start: @escaping @MainActor (@escaping @Sendable (URL?) -> Void) -> Progress?) {
        self.supportsURL = supportsURL
        self.start = start
    }
}

/// Retains the original supplied URL and any granted access through the awaited import.
final class MacMusicDropFile: Sendable {
    let url: URL
    private let release: @Sendable () -> Void

    init(url: URL, release: @escaping @Sendable () -> Void = {}) {
        self.url = url
        self.release = release
    }

    deinit { release() }

    static func retain(_ url: URL) -> MacMusicDropFile {
        let scoped = url.startAccessingSecurityScopedResource()
        return MacMusicDropFile(url: url) {
            if scoped { url.stopAccessingSecurityScopedResource() }
        }
    }
}

enum MacMusicDropIssue: Sendable { case unsupported, unavailable, timedOut, invalidFile }
enum MacMusicDropOutcome: Sendable { case file(MacMusicDropFile), issue(MacMusicDropIssue) }

struct MacMusicDropBatch: Sendable {
    let outcomes: [MacMusicDropOutcome]
    let wasCancelled: Bool
    var files: [MacMusicDropFile] {
        outcomes.compactMap { if case let .file(file) = $0 { file } else { nil } }
    }
}

/// A finite application wait, not a deadline for OS I/O or the shared coordinated import.
final class MacMusicDropAcquisition: Sendable {
    private struct State {
        var outcomes: [MacMusicDropOutcome?]
        var receiving: [Bool]
        var progress: [Progress] = []
        var terminal = false
        var cancelled = false
        var cancelProgress = false
        var pending: MacMusicDropBatch?
        var waiter: CheckedContinuation<MacMusicDropBatch, Never>?
    }
    private let state: Mutex<State>
    private let validationQueue: OperationQueue
    private let validate: @Sendable (URL) -> Bool
    private let retain: @Sendable (URL) -> MacMusicDropFile

    init(count: Int, validate: @escaping @Sendable (URL) -> Bool = MacMusicDropAcquisition.isReadableFile,
         retain: @escaping @Sendable (URL) -> MacMusicDropFile = MacMusicDropFile.retain) {
        state = Mutex(State(outcomes: Array(repeating: nil, count: count),
                            receiving: Array(repeating: false, count: count)))
        validationQueue = OperationQueue()
        validationQueue.maxConcurrentOperationCount = 2
        validationQueue.qualityOfService = .utility
        self.validate = validate
        self.retain = retain
    }

    @MainActor func start(_ providers: [MacMusicDropProvider]) {
        for (index, provider) in providers.enumerated() {
            guard provider.supportsURL else {
                finish(index: index, outcome: .issue(.unsupported))
                continue
            }
            let progress = provider.start { [self] url in receive(url, index: index) }
            if let progress {
                let cancel = state.withLock { value in
                    if value.terminal { return value.cancelProgress }
                    value.progress.append(progress)
                    return false
                }
                if cancel { progress.cancel() }
            }
        }
    }

    func wait(timeout: Duration) async -> MacMusicDropBatch {
        let deadline = Task.detached { [self] in
            do { try await Task.sleep(for: timeout) } catch { return }
            terminate(cancelled: false)
        }
        defer { deadline.cancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let completed = state.withLock { value -> MacMusicDropBatch? in
                    if let pending = value.pending {
                        value.pending = nil
                        return pending
                    }
                    value.waiter = continuation
                    return nil
                }
                if let completed { continuation.resume(returning: completed) }
            }
        } onCancel: {
            self.cancel()
        }
    }

    func cancel() { terminate(cancelled: true) }

    private func receive(_ url: URL?, index: Int) {
        guard state.withLock({ value in
            guard !value.terminal, value.outcomes[index] == nil, !value.receiving[index] else { return false }
            value.receiving[index] = true
            return true
        }) else { return }
        guard let url else { finish(index: index, outcome: .issue(.unavailable)); return }
        guard Self.isLocalFileURL(url) else { finish(index: index, outcome: .issue(.invalidFile)); return }
        // Do not extract a path and rebuild the URL: that would discard granted scope.
        let file = retain(url)
        validationQueue.addOperation { [self, file] in
            guard state.withLock({ !$0.terminal }) else { return }
            finish(index: index, outcome: validate(file.url) ? .file(file) : .issue(.invalidFile))
        }
    }

    private func finish(index: Int, outcome: MacMusicDropOutcome) {
        let ready = state.withLock { value -> (CheckedContinuation<MacMusicDropBatch, Never>, MacMusicDropBatch)? in
            guard !value.terminal, value.outcomes[index] == nil else { return nil }
            value.outcomes[index] = outcome
            guard value.outcomes.allSatisfy({ $0 != nil }) else { return nil }
            return complete(&value, cancelled: false)
        }
        if let (waiter, batch) = ready { waiter.resume(returning: batch) }
    }

    private func terminate(cancelled: Bool) {
        let result = state.withLock { value -> ([Progress], (CheckedContinuation<MacMusicDropBatch, Never>, MacMusicDropBatch)?) in
            guard !value.terminal else { return ([], nil) }
            let progress = value.progress
            return (progress, complete(&value, cancelled: cancelled, cancelOutstanding: true))
        }
        validationQueue.cancelAllOperations()
        for progress in result.0 { progress.cancel() }
        if let (waiter, batch) = result.1 { waiter.resume(returning: batch) }
    }

    private func complete(_ value: inout State, cancelled: Bool, cancelOutstanding: Bool = false)
        -> (CheckedContinuation<MacMusicDropBatch, Never>, MacMusicDropBatch)? {
        value.terminal = true
        value.cancelled = cancelled
        value.cancelProgress = cancelOutstanding
        let batch = MacMusicDropBatch(outcomes: cancelled ? [] : value.outcomes.map {
            $0 ?? .issue(.timedOut)
        }, wasCancelled: cancelled)
        value.outcomes.removeAll()
        value.receiving.removeAll()
        value.progress.removeAll()
        if let waiter = value.waiter {
            value.waiter = nil
            return (waiter, batch)
        }
        value.pending = batch
        return nil
    }

    static func isLocalFileURL(_ url: URL) -> Bool {
        guard url.isFileURL, url.user == nil, url.password == nil, url.port == nil else { return false }
        return url.host == nil || url.host == "" || url.host?.lowercased() == "localhost"
    }

    static func isReadableFile(_ url: URL) -> Bool {
        guard isLocalFileURL(url),
              let facts = try? url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isReadableKey])
        else { return false }
        return facts.isRegularFile == true && facts.isDirectory != true && facts.isReadable == true
    }
}

/// Ephemeral drop state; it never selects a library or replaces the real importer.
@MainActor @Observable
final class MacMusicDropController {
    private(set) var isAcquiring = false
    private(set) var notice: MacMusicDropNotice?
    @ObservationIgnored private var currentContext: MacLocalMusicDropContext?
    @ObservationIgnored private var isVisible = false
    @ObservationIgnored private var requestID: UUID?
    @ObservationIgnored private var acquisition: MacMusicDropAcquisition?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var handedOff = false
    private let timeout: Duration
    private let makeAcquisition: (Int) -> MacMusicDropAcquisition

    init(timeout: Duration = .seconds(15),
         makeAcquisition: @escaping (Int) -> MacMusicDropAcquisition = { MacMusicDropAcquisition(count: $0) }) {
        self.timeout = timeout
        self.makeAcquisition = makeAcquisition
    }

    func update(context: MacLocalMusicDropContext?, canImport: Bool, isVisible: Bool) {
        if context != currentContext || !isVisible {
            retireAcquisition()
            notice = nil
        } else if !canImport && isAcquiring {
            retireAcquisition()
            notice = .busy
        }
        currentContext = context
        self.isVisible = isVisible
    }

    func begin(providers: [MacMusicDropProvider], context: MacLocalMusicDropContext?,
               admission: @escaping @MainActor (MacLocalMusicDropContext) -> Bool,
               importMusic: @escaping @MainActor (MacLocalMusicDropContext, [URL]) async -> Bool) -> Bool {
        guard isVisible, let context, context == currentContext else { notice = .unavailable; return false }
        guard !isAcquiring, requestID == nil, admission(context) else { notice = .busy; return false }
        guard !providers.isEmpty, providers.count <= 256 else { notice = .tooMany; return false }
        guard providers.contains(where: \.supportsURL) else { notice = .unsupported; return false }
        let id = UUID(), pending = makeAcquisition(providers.count)
        requestID = id
        acquisition = pending
        handedOff = false
        isAcquiring = true
        notice = nil
        pending.start(providers) // Must precede returning from the native drop closure.
        task = Task { [self] in
            let batch = await pending.wait(timeout: timeout)
            guard requestID == id, isVisible, currentContext == context,
                  !Task.isCancelled, !batch.wasCancelled else { return }
            guard admission(context) else { finish(id: id, notice: .unavailable); return }
            let files = batch.files
            guard !files.isEmpty else { finish(id: id, notice: .unreadable); return }
            isAcquiring = false
            acquisition = nil
            handedOff = true
            notice = .submitted(files: files.count, skipped: batch.outcomes.count - files.count)
            // Strongly retain every access token until the existing async copy returns.
            let accepted = await importMusic(context, files.map(\.url))
            withExtendedLifetime(files) {}
            if requestID == id {
                finish(id: id, notice: accepted ? notice : .unavailable)
            }
        }
        return true
    }

    func cancelAcquisition() {
        guard isAcquiring else { return }
        retireAcquisition()
        notice = .cancelled
    }

    func dismissNotice() { notice = nil }

    private func retireAcquisition() {
        if !handedOff {
            acquisition?.cancel()
            task?.cancel()
        }
        // A handed-off import keeps its original task/access alive while browsing.
        requestID = nil
        acquisition = nil
        task = nil
        handedOff = false
        isAcquiring = false
    }

    private func finish(id: UUID, notice: MacMusicDropNotice?) {
        guard requestID == id else { return }
        requestID = nil
        acquisition = nil
        task = nil
        handedOff = false
        isAcquiring = false
        self.notice = notice
    }
}
