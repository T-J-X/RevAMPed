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
}

extension LibraryStore {
    /// Reads the current manifest once without suspending or admitting another actor operation.
    public func downloadsSnapshot(account: String) throws -> DownloadsSnapshot {
        try Self.checkDownloadCancellation()
        guard !account.isEmpty else { throw LibraryStoreError.invalidScope }
        let tracks = downloads(account: account)
        var seen: Set<UUID> = []
        let bytes = tracks.reduce(Int64(0)) { total, item in
            seen.insert(item.artifactID).inserted ? total + item.bytes : total
        }
        return DownloadsSnapshot(account: account, offlineTracks: tracks,
            jobs: manifest.jobs.filter { $0.track.id.account == account },
            collections: manifest.collections.filter { $0.account == account }, protectedBytes: bytes)
    }
}
