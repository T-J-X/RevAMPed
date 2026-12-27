#if os(Linux)
import Foundation
import LibraryStore
import RevAMPedDomain
@testable import PlaybackKit

/// Exercise the actual shared desktop/mobile presentation, Store, queue,
/// managed resolver and descriptor reader. No user files, services or AV route.
@main
@MainActor
enum PersonalPlaylistJourney {
    enum Failure: Error { case setup, scope, edit, admit, playback, stale, privacy, saved, signal }

    static func fixture(_ root: URL) throws -> (URL, Data) {
        var bytes = Data()
        func text(_ s: String) { bytes.append(contentsOf: s.utf8) }
        func little<T: FixedWidthInteger>(_ input: T) {
            var value = input.littleEndian
            withUnsafeBytes(of: &value) { bytes.append(contentsOf: $0) }
        }
        let size: UInt32 = 8_820
        text("RIFF"); little(36 + size); text("WAVEfmt "); little(UInt32(16))
        little(UInt16(1)); little(UInt16(1)); little(UInt32(44_100)); little(UInt32(88_200))
        little(UInt16(2)); little(UInt16(16)); text("data"); little(size)
        // Silence with a single low-amplitude diagnostic impulse.
        bytes.append(Data(repeating: 0, count: Int(size)))
        bytes[1112] = 3
        let url = root.appendingPathComponent("privatefallback.wav")
        try bytes.write(to: url)
        return (url, bytes)
    }

    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let (file, bytes) = try fixture(root)
        let store = try LibraryStore(root: root)
        let device = try await store.deviceLibrary()
        _ = try await store.importLocalMusic([file], into: device, batchID: UUID(), policy: .init(minimumFreeBytes: 0))
        let profile = try PlexListeningPrincipal(bootstrapAccountID: "parent", personID: "listener")
        let key = MediaID(account: "listener", server: "studio", library: "music", key: "row")
        let part = MediaPart(id: "part", path: "/library/parts/part/fixture.wav", size: Int64(bytes.count))
        let track = Track(id: key, title: "Fixture", artist: "Blue Steel", album: "Contours", parts: [part])
        _ = try await store.importOriginalFile(file, track: track, part: part, retentionID: "fixture")
        let library = PlexLibraryScope(account: key.account, server: key.server, library: key.library)
        func context() -> PersonalPlaylistContext {
            .init(presentationID: UUID(), profileID: UUID(), principal: profile, library: library)
        }
        let current = context()
        let lists = PersonalPlaylists()
        await lists.open(current, store: store)
        guard lists.isReady, lists.needsUpgrade, let command = lists.command() else { throw Failure.setup }
        await lists.loadPicker(command)
        guard lists.candidates.count == 2,
              let a = lists.candidates.first(where: { $0.track.parts.isEmpty }),
              let b = lists.candidates.first(where: { !$0.track.parts.isEmpty }),
              a.reference.declaresSameOriginalBytes(as: b.reference), a.id != b.id else { throw Failure.setup }
        let titleSearch = await PersonalPlaylists.matches(lists.candidates, query: "privatefallback")
        let artistSearch = await PersonalPlaylists.matches(lists.candidates, query: "artist:Blue")
        guard titleSearch.isEmpty, artistSearch == [b] else { throw Failure.privacy }
        let proposed = [a.reference, b.reference, a.reference]
        let unconfirmed = await lists.submit(.create(title: "Overtone", references: proposed, allowUpgrade: false), using: command)
        guard !unconfirmed, lists.needsUpgrade, lists.summaries.isEmpty else { throw Failure.scope }
        let confirmed = await lists.submit(.create(title: "Overtone", references: proposed, allowUpgrade: true), using: command)
        let repeated = await lists.submit(.create(title: "Overtone", references: proposed, allowUpgrade: true), using: command)
        guard confirmed, !repeated, !lists.needsUpgrade, lists.summaries.count == 1,
              let first = lists.selected, first.canPlayAll, first.rows.count == 3,
              let edit = lists.command(for: first.rows[2].id) else { throw Failure.edit }
        let removed = await lists.submit(.change(.remove(first.rows[2].id)), using: edit)
        guard removed, lists.selected?.rows.count == 2, let undo = lists.command() else { throw Failure.edit }
        let undone = await lists.submit(.change(.undo), using: undo)
        guard undone, lists.selected?.rows == first.rows, !lists.accepts(edit),
              let play = lists.command(for: first.rows[1].id), let verified = await lists.prepare(play),
              let access = lists.access(for: current) else { throw Failure.admit }
        var queue = PlaybackQueue()
        guard queue.restore(listening: verified.session, tracks: verified.recordings.map(\.track)),
              queue.current?.listeningReference == b.reference else { throw Failure.playback }
        var released = 0
        for entry in queue.snapshot.entries {
            guard let ref = entry.listeningReference,
                  case .originalContent(let content) = ref.representation.evidence else { throw Failure.signal }
            let ticket = PlaybackSourceResolutionTicket(generation: UUID(), entry: entry)
            let source = try await PlaybackSourceResolutionPolicy.acquire(ticket: ticket, using: .acquisition { row in
                guard row == entry else { throw Failure.stale }
                let lease = try await store.acquireListeningLease(for: ref, matching: row.track, in: access)
                return await PlaybackSourceAcquisition(source: .local(lease.url), listeningReference: ref) {
                    try await store.releasePlaybackLease(lease.id)
                }
            }, currentTicket: { ticket })
            let reader = try await source.openOriginalReader(expectedContent: content)
            let copied = try await reader.readRange(offset: 0, count: content.bytes)
            try await reader.close()
            guard source.state == .released, copied == bytes else { throw Failure.signal }
            released += 1
        }

        queue.setShuffled(true)
        let paused = try queue.listeningSession(owner: current.owner, position: 0.02, repeatMode: .one)
        let updated = try queue.listeningSession(owner: current.owner, position: 0.04, repeatMode: .all)
        _ = lists.save(paused, in: current)
        let last = lists.save(updated, in: current)
        await last?.value
        guard !lists.queueSaveFailed, lists.resumeRevision != nil else { throw Failure.saved }
        lists.retire()
        guard !lists.accepts(play), lists.selected == nil, lists.candidates.isEmpty, lists.summaries.isEmpty,
              lists.resumeRevision == nil, lists.access(for: current) == nil else { throw Failure.privacy }
        let next = context()
        let open = try LibraryStore(root: root)
        await lists.open(next, store: open)
        guard !lists.accepts(play), let resume = lists.resumeCommand(),
              let prior = await lists.prepare(resume), prior.session == updated,
              let detail = lists.summaries.first else { throw Failure.saved }
        await lists.show(detail, in: next)
        guard let oldButton = lists.command(for: first.rows[1].id) else { throw Failure.stale }
        lists.closeDetail()
        await lists.show(detail, in: next)
        let replay = await lists.submit(.change(.remove(first.rows[1].id)), using: oldButton)
        guard !replay, lists.selected?.rows.count == 3,
              let captured = lists.command(for: first.rows[0].id) else { throw Failure.stale }
        let snapshot = queue.snapshot
        try await open.removeRetention("fixture", account: key.account)
        let declined = await lists.prepare(captured)
        guard declined == nil, queue.snapshot == snapshot, lists.message != nil else { throw Failure.stale }
        lists.retire()
        print("{\"rows\":3,\"distinctRecordings\":2,\"releases\":\(released),\"restore\":true,\"staleRejected\":true,\"preservedQueue\":true}")
    }
}
#endif
