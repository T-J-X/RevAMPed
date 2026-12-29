import Foundation
import RevAMPedDomain

/// One account's retained music, transfer jobs and ordered collections from one actor read.
/// Available protected bytes exclude missing files, cache and unretained leased originals.
/// Files can change outside the actor; playback still requires a fully verified Store lease.
public struct DownloadsSnapshot: Sendable {
    public let account: String
    public let offlineTracks: [OfflineTrack]
    public let jobs: [DownloadJob]
    public let collections: [DownloadCollection]
    public let protectedBytes: Int64
    fileprivate let reasons: [UUID: Set<String>]

    /// Only the captured reason can be offered for removal. A playlist's
    /// independent ownership never becomes a single-track delete action.
    public func retains(_ artifactID: UUID, for reason: String) -> Bool {
        !reason.isEmpty && reasons[artifactID]?.contains(reason) == true
    }
}

extension LibraryStore {
    /// Reads the current manifest once without suspending or admitting another actor operation.
    public func downloadsSnapshot(account: String) throws -> DownloadsSnapshot {
        try Self.checkDownloadCancellation()
        guard !account.isEmpty else { throw LibraryStoreError.invalidScope }
        // Never combine an unavailable file list with jobs and collections
        // from a manifest that may already have been replaced on disk.
        try requireCurrentManifest()
        let tracks = try retainedTracks(account: account, verification: .cancellable)
        let bytes = uniqueRetainedBytes(for: tracks)
        let available = Set(tracks.map(\.artifactID))
        var reasons = [UUID: Set<String>]()
        for artifact in manifest.artifacts where artifact.item.id.account == account &&
                available.contains(artifact.item.artifactID) {
            guard reasons.updateValue(artifact.retentionIDs, forKey: artifact.item.artifactID) == nil else {
                throw LibraryStoreError.invalidManifest
            }
        }
        try Self.checkDownloadCancellation()
        return DownloadsSnapshot(account: account, offlineTracks: tracks,
            jobs: manifest.jobs.filter { $0.track.id.account == account },
            collections: manifest.collections.filter { $0.account == account }, protectedBytes: bytes, reasons: reasons)
    }
}
