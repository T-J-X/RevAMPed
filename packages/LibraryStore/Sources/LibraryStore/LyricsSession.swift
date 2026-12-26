import Foundation
import Observation
import RevAMPedDomain

/// A result genuinely committed by the current Session's local recording/store activation.
/// A new read or mutation invalidates it; provider/display changes do not change its revision.
public struct LyricsLocalResolution: Equatable, Sendable {
    /// Local authority outcomes; cancellation and unfinished work have no receipt.
    public enum Outcome: Equatable, Sendable {
        /// A successful saved read found no document and no explicit removal in this activation.
        case savedAbsent
        /// A successful read or committed import supplied the current local document.
        case document
        /// A current read or mutation published a genuine sanitized local failure.
        case failed
        /// Explicit removal committed; later absent reads in this activation retain that intent.
        case removed
    }

    /// Changes whenever recording or store activation changes, including A–B–A.
    public let contextID: UUID
    /// Exact local recording/source-part identity whose result was accepted.
    public let recording: LyricsRecording
    /// Unique local publication revision, independent of provider/display state.
    public let revision: UUID
    /// The accepted result; only savedAbsent permits initial embedded discovery.
    public let outcome: Outcome

    fileprivate init(contextID: UUID, recording: LyricsRecording, outcome: Outcome) {
        self.contextID = contextID; self.recording = recording
        revision = UUID(); self.outcome = outcome
    }
}

/// Shared native presentation state for supplied lyrics and one injected enrichment provider; owns no persistence.
@MainActor @Observable
public final class LyricsSession {
    public private(set) var recording: LyricsRecording?
    public private(set) var contextID = UUID()
    public private(set) var document: LyricsDocument? {
        didSet {
            displayRevision = UUID()
            if document != nil { retireLookup(suppress: false); providerContent = nil }
        }
    }
    public private(set) var error: String?
    public private(set) var isLoading = false
    public private(set) var isImporting = false
    /// Nil is unresolved, cancelled or busy, never evidence of successfully absent saved lyrics.
    /// Consumers must also retain their producer identity and current canImport/loading checks.
    public private(set) var localResolution: LyricsLocalResolution?

    /// Whether a real storage authority is assigned, independently of source identity availability.
    public var isStorageAvailable: Bool { store != nil }
    /// A valid recording and real store are ready, and no mutation is currently running.
    public var canImport: Bool { recording?.isValid == true && store != nil && mutationOperation == nil }
    /// A loaded document can be removed for the current exact recording when storage is ready.
    public var canRemove: Bool { canImport && document != nil }

    /// Supplied material retains precedence; provider content never changes document/canRemove.
    public var resolvedContent: LyricsResolvedContent? {
        document.map(LyricsResolvedContent.init(supplied:)) ?? providerContent
    }
    public private(set) var lookupState: LyricsLookupState = .idle
    public private(set) var displayRevision = UUID()
    public private(set) var lookupDescriptor: LyricsLookupDescriptor?
    private var providerContent: LyricsResolvedContent?
    @ObservationIgnored private var lookupProvider: LRCLIBLyricsProvider?
    @ObservationIgnored private var lookupTask: Task<Void, Never>?
    @ObservationIgnored private var lookupOperation: UUID?
    private var lookupInterests: Set<UUID> = []
    private var localResolutionSettled = false
    private var lookupEnabled = false
    private var lookupOnline = true
    private var lookupSuppressed = false

    private var store: LyricsStore?
    @ObservationIgnored private var activationTask: Task<Void, Never>?
    @ObservationIgnored private var loadTask: Task<LyricsDocument?, any Error>?
    @ObservationIgnored private var importReadTask: Task<Data, any Error>?
    @ObservationIgnored private var importTask: Task<LyricsDocument, any Error>?
    @ObservationIgnored private var removalTask: Task<Void, any Error>?
    @ObservationIgnored private var loadOperation: UUID?
    private var mutationOperation: UUID?
    private var removalIntent = false
    @ObservationIgnored private let importReader: @Sendable (URL) async throws -> Data
    @ObservationIgnored private let documentReader: @Sendable (LyricsStore, LyricsRecording) async throws -> LyricsDocument?

    public init() {
        importReader = { try await LyricsStore.readImportData(from: $0) }
        documentReader = { try await $0.document(for: $1) }
    }

    /// Narrow async fixture seams; production always reads/imports through the same typed store.
    init(importReader: @escaping @Sendable (URL) async throws -> Data) {
        self.importReader = importReader
        documentReader = { try await $0.document(for: $1) }
    }

    init(importReader: @escaping @Sendable (URL) async throws -> Data,
         documentReader: @escaping @Sendable (LyricsStore, LyricsRecording) async throws -> LyricsDocument?) {
        self.importReader = importReader
        self.documentReader = documentReader
    }

    isolated deinit {
        activationTask?.cancel(); loadTask?.cancel(); importReadTask?.cancel()
        importTask?.cancel(); removalTask?.cancel(); lookupTask?.cancel()
    }

    /// Switching recording/store invalidates pending work; repeating the same context retains state.
    /// Nil clears visible text and cancels owned work synchronously. A valid new context loads once.
    public func activate(_ recording: LyricsRecording?, store: LyricsStore?) {
        guard recording != self.recording || store !== self.store else { return }
        localResolution = nil; removalIntent = false
        retireLookup(suppress: false, retireProvider: true)
        lookupDescriptor = nil; localResolutionSettled = false; lookupInterests.removeAll()
        providerContent = nil; lookupState = .idle; displayRevision = UUID()
        contextID = UUID()
        activationTask?.cancel(); loadTask?.cancel(); importReadTask?.cancel()
        importTask?.cancel(); removalTask?.cancel()
        activationTask = nil; loadTask = nil; importReadTask = nil; importTask = nil; removalTask = nil
        loadOperation = nil; mutationOperation = nil
        self.recording = recording
        self.store = store
        document = nil; error = nil; isLoading = false; isImporting = false
        guard recording != nil, store != nil else { return }
        isLoading = true
        activationTask = Task { [weak self] in await self?.reload() }
    }

    /// Reloads only the captured context; newer reloads supersede old completions.
    public func reload() async {
        guard !Task.isCancelled, mutationOperation == nil, let recording, let store else { return }
        localResolutionSettled = false; localResolution = nil
        retireLookup(suppress: lookupSuppressed)
        let context = contextID, operation = UUID()
        loadTask?.cancel()
        loadOperation = operation
        let reader = documentReader
        let task = Task { try await reader(store, recording) }
        loadTask = task
        isLoading = true
        startLookupIfReady()
        defer {
            if context == contextID, loadOperation == operation {
                loadTask = nil; loadOperation = nil; isLoading = false
                if Task.isCancelled { localResolutionSettled = false }
                startLookupIfReady()
            }
        }
        do {
            let fetched = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: { task.cancel() }
            guard !Task.isCancelled, matches(context, recording, store), loadOperation == operation else { return }
            guard fetched == nil || fetched?.recording == recording else { throw LyricsStoreError.wrongRecording }
            document = fetched
            error = nil
            publishLocalResolution(fetched == nil ? (removalIntent ? .removed : .savedAbsent) : .document,
                                   context: context, recording: recording)
        } catch is CancellationError {
            if matches(context, recording, store), loadOperation == operation { localResolutionSettled = false }
        }
        catch {
            guard !Task.isCancelled, matches(context, recording, store), loadOperation == operation else { return }
            document = nil
            self.error = Self.safeMessage(for: error)
            publishLocalResolution(.failed, context: context, recording: recording)
        }
    }

    /// Imports for the context captured when the native chooser opened. Stale/busy requests fail.
    @discardableResult
    public func importFile(_ url: URL, format: LyricsFormat, replacingExisting: Bool = false,
                           context: UUID) async -> Bool {
        guard !Task.isCancelled, context == contextID, mutationOperation == nil,
              let recording, let store else { return false }
        let operation = UUID()
        localResolutionSettled = false; localResolution = nil
        mutationOperation = operation
        isImporting = true
        supersedeLoad()
        defer { finishMutation(context: context, operation: operation) }
        do {
            guard matches(context, recording, store) else { return false }
            let reader = importReader
            let read = Task { try await reader(url) }
            importReadTask = read
            let data = try await withTaskCancellationHandler {
                try await read.value
            } onCancel: { read.cancel() }
            guard !Task.isCancelled, matches(context, recording, store), mutationOperation == operation else { return false }
            importReadTask = nil
            let commit = Task {
                try Task.checkCancellation()
                return try await store.importLyrics(data: data, recording: recording, format: format,
                                                    replacingExisting: replacingExisting)
            }
            importTask = commit
            let imported = try await withTaskCancellationHandler {
                try await commit.value
            } onCancel: { commit.cancel() }
            guard !Task.isCancelled, matches(context, recording, store), mutationOperation == operation else { return false }
            document = imported
            error = nil
            publishLocalResolution(.document, context: context, recording: recording)
            return true
        } catch is CancellationError { return false }
        catch {
            guard !Task.isCancelled, matches(context, recording, store), mutationOperation == operation else { return false }
            self.error = Self.safeMessage(for: error)
            publishLocalResolution(.failed, context: context, recording: recording)
            return false
        }
    }

    /// Removes only the captured exact recording; stale/busy requests cannot affect another context.
    @discardableResult
    public func removeLyrics(context: UUID) async -> Bool {
        guard !Task.isCancelled, context == contextID, mutationOperation == nil,
              let recording, let store else { return false }
        let operation = UUID()
        localResolutionSettled = false; localResolution = nil
        mutationOperation = operation
        supersedeLoad()
        defer { finishMutation(context: context, operation: operation) }
        do {
            let removal = Task {
                try Task.checkCancellation()
                try await store.removeLyrics(for: recording)
            }
            removalTask = removal
            try await withTaskCancellationHandler {
                try await removal.value
            } onCancel: { removal.cancel() }
            guard !Task.isCancelled, matches(context, recording, store), mutationOperation == operation else { return false }
            document = nil
            error = nil
            publishLocalResolution(.removed, context: context, recording: recording)
            return true
        } catch is CancellationError { return false }
        catch {
            guard !Task.isCancelled, matches(context, recording, store), mutationOperation == operation else { return false }
            self.error = Self.safeMessage(for: error)
            publishLocalResolution(.failed, context: context, recording: recording)
            return false
        }
    }

    /// Configures the one injected provider and actual online policy for the captured session.
    @discardableResult
    public func configureLookup(provider: LRCLIBLyricsProvider?, enabled: Bool, online: Bool, context: UUID) -> Bool {
        guard context == contextID else { return false }
        if lookupProvider !== provider || lookupEnabled != enabled || lookupOnline != online {
            retireLookup(suppress: lookupSuppressed, retireProvider: true)
            lookupProvider = provider; lookupEnabled = enabled; lookupOnline = online
        }
        startLookupIfReady()
        return true
    }

    /// The native recording owner must explicitly report terminal supplied/embedded discovery.
    @discardableResult
    public func setLookupDescriptor(_ descriptor: LyricsLookupDescriptor?, localResolutionSettled: Bool,
                                    context: UUID) -> Bool {
        guard context == contextID, descriptor == nil || descriptor?.recording == recording else { return false }
        if descriptor != lookupDescriptor || self.localResolutionSettled != localResolutionSettled {
            retireLookup(suppress: descriptor == lookupDescriptor && lookupSuppressed, retireProvider: true)
            lookupDescriptor = descriptor; self.localResolutionSettled = localResolutionSettled
        }
        startLookupIfReady()
        return true
    }

    /// Stable native surface IDs aggregate interest; removing one surface preserves the others.
    @discardableResult
    public func setLookupInterest(_ interested: Bool, requester: UUID, context: UUID) -> Bool {
        guard context == contextID else { return false }
        if interested {
            guard lookupInterests.contains(requester) || lookupInterests.count < 32 else { return false }
            lookupInterests.insert(requester)
        } else { lookupInterests.remove(requester) }
        if lookupInterests.isEmpty { retireLookup(suppress: lookupSuppressed) }
        startLookupIfReady()
        return true
    }

    /// Cancelling suppresses automatic restart until Retry or a new recording/metadata context.
    @discardableResult
    public func cancelLookup(context: UUID, descriptor: LyricsLookupDescriptor, displayRevision: UUID) -> Bool {
        guard context == contextID, descriptor == lookupDescriptor, displayRevision == self.displayRevision else { return false }
        retireLookup(suppress: true)
        lookupState = .cancelled
        return true
    }

    @discardableResult
    public func retryLookup(context: UUID, descriptor: LyricsLookupDescriptor, displayRevision: UUID) -> Bool {
        guard context == contextID, descriptor == lookupDescriptor, displayRevision == self.displayRevision,
              document == nil, error == nil,
              localResolutionSettled, !isLoading, mutationOperation == nil, lookupEnabled, lookupOnline,
              lookupProvider?.isConfigured == true, !lookupInterests.isEmpty else { return false }
        retireLookup(suppress: false)
        startLookupIfReady()
        return true
    }

    private func retireLookup(suppress: Bool, retireProvider: Bool = false) {
        lookupOperation = nil; lookupTask?.cancel(); lookupTask = nil
        lookupSuppressed = suppress
        displayRevision = UUID()
        lookupState = suppress ? .cancelled : .idle
        if retireProvider { lookupProvider?.retire() }
        if providerContent != nil { providerContent = nil; displayRevision = UUID() }
    }

    private func startLookupIfReady() {
        if document != nil { lookupState = .available; return }
        guard !lookupInterests.isEmpty else { lookupState = .idle; return }
        guard lookupEnabled else { lookupState = .disabled; return }
        guard lookupOnline else { lookupState = .offline; return }
        guard !lookupSuppressed else { lookupState = .cancelled; return }
        guard let descriptor = lookupDescriptor, descriptor.recording == recording else { lookupState = .incompleteMetadata; return }
        guard localResolutionSettled, store != nil, !isLoading, error == nil, mutationOperation == nil else {
            lookupState = .waitingForLocal; return
        }
        guard let provider = lookupProvider, provider.isConfigured else { lookupState = .notConfigured; return }
        guard lookupOperation == nil else { return }
        // Terminal outcomes remain stable until explicit Retry or an admission context change.
        if providerContent != nil || lookupState == .noMatch || lookupState == .instrumental || lookupState == .ambiguous { return }
        if case .failed = lookupState { return }
        let context = contextID, operation = UUID()
        lookupOperation = operation; lookupState = .loading
        lookupTask = Task { [weak self] in
            let outcome = await provider.lookup(descriptor)
            guard let self, !Task.isCancelled, self.contextID == context,
                  self.lookupDescriptor == descriptor, self.lookupOperation == operation,
                  self.localResolutionSettled, self.document == nil, self.error == nil,
                  self.mutationOperation == nil, self.lookupEnabled, self.lookupOnline,
                  !self.lookupInterests.isEmpty, !self.lookupSuppressed else { return }
            self.lookupTask = nil; self.lookupOperation = nil
            switch outcome {
            case .available(let content):
                guard content.recording == self.recording else { self.lookupState = .failed(.invalidResponse); return }
                self.providerContent = content; self.displayRevision = UUID(); self.lookupState = .available
            case .instrumental: self.lookupState = .instrumental
            case .noMatch: self.lookupState = .noMatch
            case .ambiguous: self.lookupState = .ambiguous
            case .notConfigured: self.lookupState = .notConfigured
            case .cancelled: self.lookupState = .cancelled; self.lookupSuppressed = true
            case .failed(let failure): self.lookupState = .failed(failure)
            }
        }
    }

    private func matches(_ context: UUID, _ recording: LyricsRecording, _ store: LyricsStore) -> Bool {
        contextID == context && self.recording == recording && self.store === store
    }

    private func publishLocalResolution(_ outcome: LyricsLocalResolution.Outcome,
                                        context: UUID, recording: LyricsRecording) {
        // Callers have already admitted their exact store/operation without any intervening await.
        if outcome == .document { removalIntent = false }
        if outcome == .removed { removalIntent = true }
        localResolution = .init(contextID: context, recording: recording, outcome: outcome)
    }

    private func supersedeLoad() {
        retireLookup(suppress: true)
        loadTask?.cancel(); loadTask = nil; loadOperation = nil; isLoading = false
    }

    private func finishMutation(context: UUID, operation: UUID) {
        guard context == contextID, mutationOperation == operation else { return }
        importReadTask = nil; importTask = nil; removalTask = nil
        mutationOperation = nil; isImporting = false
        startLookupIfReady()
    }

    private static func safeMessage(for error: any Error) -> String {
        if let error = error as? LyricsError { return error.errorDescription ?? "The supplied lyrics are invalid." }
        if let error = error as? LyricsStoreError { return error.errorDescription ?? "The lyrics change could not be completed." }
        return "The lyrics operation could not be completed. Try again."
    }
}
