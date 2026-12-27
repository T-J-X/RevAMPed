import AVFoundation
import Foundation
import RevAMPedDomain

/// Retained native asset and its genuine byte adapter. This is asset preparation,
/// not decoded PCM, native-item readiness, gapless playback or output evidence.
@MainActor
final class PreparedPlaybackAsset {
    enum Consistency: Equatable {
        case localCopiedBytes
        case remote(MediaRangeConsistency)
    }
    let asset: AVURLAsset
    let description: String
    private let owner: ManagedPlaybackAssetBorrower
    var consistency: Consistency { owner.consistency }
    var decodedHead: PreparedPCMWindow? { owner.decodedHead }
    var decodedHeadDecline: PreparedPCMDecline? { owner.decodedHeadDecline }

    fileprivate init(asset: AVURLAsset, owner: ManagedPlaybackAssetBorrower, description: String) {
        self.asset = asset; self.owner = owner; self.description = description
    }

    /// Genuine ordinary incoming preparation; its byte/decode owner was already
    /// registered once. Unknown trim/length stays distinct from copied PCM.
    func prepareDecodedHead(capture: PlaybackLookaheadCapture,
                            isCurrent: @escaping @MainActor () -> Bool) async throws -> PreparedPCMHeadOutcome {
        try await owner.prepareDecodedHead(asset: asset, capture: capture, isCurrent: isCurrent)
    }
}

/// One acquisition borrower owns both native consumers. Registering the loader
/// first and a second decoder borrower later would violate acquisition custody.
@MainActor
fileprivate final class ManagedPlaybackAssetBorrower: PlaybackSourceByteBorrower {
    enum Bytes { case local(ManagedLocalMediaLoader), remote(AuthorizedMediaLoader) }
    private let bytes: Bytes
    private let receipt: UUID
    private let budget: PreparedPCMResidencyBudget
    private let headRequest: PreparedPCMHeadRequest
    private var decoder: DecodedPCMSource?
    private var retired = false
    private var drain: Task<Void, any Error>?

    init(bytes: Bytes, receipt: UUID, budget: PreparedPCMResidencyBudget, headRequest: PreparedPCMHeadRequest) {
        self.bytes = bytes; self.receipt = receipt; self.budget = budget; self.headRequest = headRequest
    }
    var consistency: PreparedPlaybackAsset.Consistency {
        switch bytes {
        case .local: .localCopiedBytes
        case .remote(let loader): .remote(loader.rangeConsistency)
        }
    }
    var decodedHead: PreparedPCMWindow? { retired ? nil : decoder?.window }
    var decodedHeadDecline: PreparedPCMDecline? { decoder?.decline }

    func prepareDecodedHead(asset: AVURLAsset, capture: PlaybackLookaheadCapture,
                            isCurrent: @escaping @MainActor () -> Bool) async throws -> PreparedPCMHeadOutcome {
        try Task.checkCancellation()
        guard !retired, isCurrent() else { throw CancellationError() }
        let child: DecodedPCMSource
        if let decoder { child = decoder }
        else {
            child = DecodedPCMSource(asset: asset, receipt: receipt, budget: budget)
            decoder = child
        }
        let result = try await child.prepareHead(capture: capture, request: headRequest,
                                               isCurrent: { !self.retired && isCurrent() })
        try Task.checkCancellation()
        guard !retired, isCurrent() else { throw CancellationError() }
        return result
    }
    func retire() {
        guard !retired else { return }
        retired = true; decoder?.retire()
        switch bytes {
        case .local(let loader): loader.retire()
        case .remote(let loader): loader.retire()
        }
    }
    func retireAndDrain() async throws {
        retire()
        if let drain { try await drain.value; return }
        let task = Task { @MainActor [self] in
            await decoder?.retireAndDrain()
            switch bytes {
            case .local(let loader): try await loader.retireAndDrain()
            case .remote(let loader): await loader.retireAndDrain()
            }
            decoder = nil
        }
        drain = task; try await task.value
    }
}

/// Current playback and lookahead use the same actual managed resource factories.
/// Finite fixtures may inject genuine loaders with their existing IO/transport
/// hooks; they cannot substitute URL safety, borrower admission or byte validation.
@MainActor
final class PreparedPlaybackAssetFactory {
    private let makeLocal: @MainActor () -> ManagedLocalMediaLoader
    private let makeRemote: @MainActor (AuthorizedRequest) throws -> AuthorizedMediaLoader
    private let headRequest: PreparedPCMHeadRequest
    private let residencyBudget: PreparedPCMResidencyBudget
    var retainedPCMBytes: Int { residencyBudget.retainedBytes }

    init(makeLocal: @escaping @MainActor () -> ManagedLocalMediaLoader = { ManagedLocalMediaLoader() },
         makeRemote: @escaping @MainActor (AuthorizedRequest) throws -> AuthorizedMediaLoader = { try AuthorizedMediaLoader(authorization: $0) },
         headRequest: PreparedPCMHeadRequest = .init(),
         maximumRetainedPCMBytes: Int = 64 * 1_024 * 1_024) {
        self.makeLocal = makeLocal; self.makeRemote = makeRemote; self.headRequest = headRequest
        residencyBudget = PreparedPCMResidencyBudget(maximumBytes: maximumRetainedPCMBytes)
    }

    /// The lifecycle already owns the consumed claim. Register its sole borrower
    /// before any open suspends; the lifecycle alone retires/releases on failure.
    func prepare(claim: PlaybackSourceClaim, isCurrent: @MainActor () -> Bool) async throws -> PreparedPlaybackAsset {
        try Task.checkCancellation()
        guard isCurrent(), claim.acquisition.isManaged, claim.acquisition.state == .consumed else {
            throw CancellationError()
        }
        switch claim.acquisition.source {
        case .local(let url):
            guard url.isFileURL else { throw MusicError.unsafeURL }
            let local = makeLocal()
            let owner = ManagedPlaybackAssetBorrower(bytes: .local(local), receipt: claim.receipt,
                                                     budget: residencyBudget, headRequest: headRequest)
            try claim.acquisition.register(owner, receipt: claim.receipt)
            try await local.prepare(fileURL: url, expectedContent: claim.acquisition.expectedOriginal)
            try Task.checkCancellation()
            guard isCurrent(), claim.acquisition.state == .consumed else { throw CancellationError() }
            return PreparedPlaybackAsset(asset: try local.makeAsset(), owner: owner,
                                         description: "Managed local file · copied byte ranges · native decoder")
        case .remote(let request):
            let remote = try makeRemote(request)
            let owner = ManagedPlaybackAssetBorrower(bytes: .remote(remote), receipt: claim.receipt,
                                                     budget: residencyBudget, headRequest: headRequest)
            try claim.acquisition.register(owner, receipt: claim.receipt)
            try Task.checkCancellation()
            guard isCurrent(), claim.acquisition.state == .consumed else { throw CancellationError() }
            return PreparedPlaybackAsset(asset: remote.makeAsset(), owner: owner,
                                         description: "Direct authenticated stream · native decoder")
        }
    }
}
