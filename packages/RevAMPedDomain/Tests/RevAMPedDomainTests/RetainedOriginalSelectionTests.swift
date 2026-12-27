import Foundation
import Testing
import RevAMPedDomain

@Suite("Retained edition selection")
struct RetainedOriginalSelectionTests {
    private let id = MediaID(account: "profile", server: "server", library: "music", key: "1")
    private let path = "/library/parts/1/Original.wav"
    private func track(id: MediaID? = nil, part: String = "1", path: String? = nil, size: Int64? = 512) -> Track {
        Track(id: id ?? self.id, title: "Synthetic", artist: "Study", album: "Session",
              parts: [.init(id: part, path: path ?? self.path, size: size)])
    }
    @Test func savedVersionSurvivesMeasuredEditionAndLegacyDecoding() throws {
        let old = Data(#"{"id":"1","path":"/library/parts/1/Original.wav","quality":{}}"#.utf8)
        let legacy = try JSONDecoder().decode(MediaPart.self, from: old)
        #expect(legacy.mediaVersionID == nil)
        let encoded = try JSONEncoder().encode(legacy)
        #expect(!String(decoding: encoded, as: UTF8.self).contains("mediaVersionID"))
        var selected = track(size: nil)
        selected.parts = [.init(id: "1", path: path, mediaVersionID: "300")]
        let measured = try #require(selected.retainedEdition(bytes: 512))
        #expect(measured.parts.first?.mediaVersionID == "300")
        #expect(try JSONDecoder().decode(Track.self, from: JSONEncoder().encode(measured)) == measured)
        #expect(selected.matchesRetainedOriginal(measured, bytes: 512))
        #expect(track().matchesRetainedOriginal(measured, bytes: 512))
        #expect(selected.matchesRetainedOriginal(track(), bytes: 512))
        var changed = selected
        changed.parts[0] = .init(id: "1", path: path, size: 512, mediaVersionID: "301")
        #expect(!changed.matchesRetainedOriginal(measured, bytes: 512))
        #expect(!measured.matchesRetainedOriginal(changed, bytes: 512))
        #expect(MusicSearchLibrary.downloadedIDs(in: [changed], retained: [measured], account: id.account).isEmpty)
    }

    @Test func metadataDoesNotReplaceAStableEdition() {
        let original = track()
        var edited = track(size: nil)
        edited.title = "Corrected title"
        edited.rating = Rating(halfStars: 7)
        #expect(edited.matchesRetainedOriginal(original, bytes: 512))
        edited.parts = []
        #expect(edited.matchesRetainedOriginal(original))
        #expect(!original.matchesRetainedOriginal(edited))
        #expect(!edited.matchesRetainedOriginal(original, bytes: 511))
    }

    @Test func partAndScopedSourceMustAgree() {
        let saved = track()
        let values = [
            track(id: .init(account: "other", server: "server", library: "music", key: "1")),
            track(id: .init(account: "profile", server: "other", library: "music", key: "1")),
            track(id: .init(account: "profile", server: "server", library: "other", key: "1")),
            track(id: .init(account: "profile", server: "server", library: "music", key: "2")),
            track(part: "2"), track(path: path.lowercased()), track(part: ""), track(path: ""),
            track(size: 0), track(size: -1), track(size: 511)
        ]
        for changed in values {
            #expect(!changed.matchesRetainedOriginal(saved))
            #expect(!saved.matchesRetainedOriginal(changed, bytes: 512))
        }
        // The first part is selected. An older copy elsewhere in the list
        // must never shadow the user's currently selected representation.
        var replaced = track(part: "2")
        replaced.parts.append(saved.parts[0])
        #expect(!replaced.matchesRetainedOriginal(saved))
        #expect(!track(size: nil).matchesRetainedOriginal(track(size: nil), bytes: 0))
        #expect(!track(size: 1024).matchesRetainedOriginal(track(size: nil), bytes: 512))
    }

    @Test func encodedFilePathsRemainByteExact() {
        let composed = track(path: "/library/parts/1/Caf\u{e9}.wav")
        let decomposed = track(path: "/library/parts/1/Cafe\u{301}.wav")
        #expect(!composed.matchesRetainedOriginal(decomposed))
    }
}

extension RetainedOriginalSelectionTests {
    @Test func inspectedByteCountSurvivesCatalogueAndSearchProjection() throws {
        var original = track(size: nil)
        original.parts.append(.init(id: "second", path: "/unselected", size: 888))
        let edition = try #require(original.retainedEdition(bytes: 8_864))
        #expect(original.parts.first?.size == nil)
        #expect(edition.parts.first?.size == 8_864 && edition.parts.last == original.parts.last)
        var refreshed = track(size: 8_864)
        refreshed.title = "New title"
        #expect(refreshed.matchesRetainedOriginal(edition))
        let changed = track(size: 8_866)
        #expect(!changed.matchesRetainedOriginal(edition))
        #expect(MusicSearchLibrary.downloadedIDs(in: [changed], retained: [edition], account: id.account).isEmpty)
        #expect(MusicSearchLibrary.downloadedIDs(in: [refreshed], retained: [edition], account: id.account) == [id])
        #expect(changed.retainedEdition(bytes: 8_864) == nil)
        #expect(original.retainedEdition(bytes: 0) == nil)
    }
}
