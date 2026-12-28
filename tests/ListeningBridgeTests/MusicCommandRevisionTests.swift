import Foundation
import RevAMPedDomain
import Testing
@testable import ListeningBridge
@testable import LibraryStore

@Suite("Commands pending before CarPlay admission")
struct MusicCommandRevisionTests {
    private let context = MusicCommandContext(
        contextID: UUID(), profileGeneration: UUID(), accountID: nil,
        authorizationAccountID: nil, deviceLibraryID: nil, devicePlaylistSessionID: UUID(),
        collectionSessionID: UUID(), systemPlaybackSessionID: UUID())
    private let queueRevision = UUID()

    private func admit(_ command: MusicUserCommand, to fence: inout MusicIntentCommandFence,
                       eligible: Bool = true) -> MusicUserCommandClaim? {
        fence.admit(command, context: context, snapshot: QueueSnapshot(),
                    queueRevisionID: queueRevision, isShuffled: false, eligible: eligible)
    }

    @Test func unchangedDisplayDoesNotIdentifyAnOfflineReplacement() throws {
        let id = MediaID(account: "fixture", server: "server", library: "music", key: "42")
        func copy(_ version: String) -> OfflineTrack {
            let track = Track(id: id, title: "Study", artist: "Fixture", album: "Album",
                              parts: [.init(id: "7", path: "/library/parts/7/original.bin", mediaVersionID: version)])
            return OfflineTrack(artifactID: UUID(), track: track, bytes: 512, quality: .original,
                                storedAudioQuality: AudioQuality(), addedAt: Date())
        }
        let original = copy("300")
        let replacement = copy("300")
        let other = copy("301")
        let track = try #require(original.retainedEdition)
        #expect(MusicIntentCatalog.selectedOriginalID(track, in: nil) == nil)
        #expect(MusicIntentCatalog.selectedOriginalID(track, in: other) == nil)
        #expect(MusicIntentCatalog.selectedOriginalID(track, in: original) == original.artifactID)
        #expect(MusicIntentCatalog.selectedOriginalID(track, in: replacement) == replacement.artifactID)
        #expect(original.artifactID != replacement.artifactID)
        #expect(MusicIntentCatalog.mediaID(original.id) == MusicIntentCatalog.mediaID(replacement.id))
    }

    @Test func newerIntentWinsEvenWithTheSameCommandAndUnchangedQueue() throws {
        var fence = MusicIntentCommandFence()
        let first = fence.revision
        let paused = admit(.pause, to: &fence)
        let oldClaim = try #require(paused)
        let captured = fence.revision
        #expect(captured != first)
        let newer = admit(.pause, to: &fence)
        let current = try #require(newer)
        let latest = fence.revision
        #expect(latest != first && latest != captured)
        let retired = fence.retire(ifCurrent: oldClaim)
        #expect(!retired && fence.revision == latest)
        let dispatched = fence.recordDispatch(current)
        #expect(dispatched && fence.didDispatch(current))
        #expect(fence.revision == latest)
    }

    @Test func refusalAndOldCleanupPreservePendingTapsButFullRetirementCancelsThem() throws {
        var fence = MusicIntentCommandFence()
        let captured = fence.revision
        let denied = admit(.seek(.nan), to: &fence, eligible: false)
        #expect(denied == nil && fence.revision == captured)
        fence.retire()
        let retired = fence.revision
        #expect(retired != captured && fence.current == nil)
        fence.retire()
        #expect(fence.revision != retired && fence.revision != captured)
        let admitted = admit(.resume, to: &fence)
        let claim = try #require(admitted)
        let active = fence.revision
        let dispatched = fence.recordDispatch(claim)
        #expect(dispatched)
        let removed = fence.retire(ifCurrent: claim)
        #expect(removed && fence.revision == active && fence.current == nil)
        #expect(!fence.didDispatch(claim))
        let cleared = fence.revision
        let repeated = fence.retire(ifCurrent: claim)
        #expect(!repeated && fence.revision == cleared)
    }
}
