import Foundation
import Testing
@testable import RevAMPedDomain

@Suite struct LyricsTests {
    private var recording: LyricsRecording {
        .init(mediaID: .init(account: "fixture-person", server: "fixture-server", library: "music", key: "recording"),
              sourcePartID: "exact-source-part")
    }

    @Test func plainTextPreservesSuppliedUnicodeAndSpacingWithoutTiming() throws {
        let text = "First supplied line 🎵\r\n\r\n  Deuxième ligne  \rFinal line"
        let document = try LyricsParser.parse(text: text, recording: recording, format: .plain, source: .embedded)
        #expect(document.rawText == text)
        #expect(document.recording == recording && document.source == .embedded)
        #expect(document.lines.map(\.text) == ["First supplied line 🎵", "", "  Deuxième ligne  ", "Final line"])
        #expect(document.lines.map(\.id) == [0, 1, 2, 3])
        #expect(document.lines.allSatisfy { $0.startTime == nil })
        #expect(!document.isTimed && document.metadata.isEmpty && document.activeCues(at: 12).isEmpty)
    }

    @Test func strictUTF8AndBothBOMMarkedUTF16OrdersDecodeTheSameActualText() throws {
        let text = "Supplied text 🎵\nDeuxième ligne"
        let encodings = [Data(text.utf8), Data([0xEF, 0xBB, 0xBF]) + Data(text.utf8), utf16(text, little: true), utf16(text, little: false)]
        for data in encodings {
            let document = try LyricsParser.parse(data: data, recording: recording, format: .plain)
            #expect(document.rawText == text)
            #expect(document.lines.first?.text == "Supplied text 🎵")
        }
        for data in [Data([0xC0, 0xAF]), Data([0xFF, 0xFE, 0x41]), Data([0xFF, 0xFE, 0x00, 0xD8]), Data([0xFE, 0xFF, 0xDC, 0x00])] {
            #expect(throws: LyricsError.invalidEncoding) {
                try LyricsParser.parse(data: data, recording: recording, format: .plain)
            }
        }
    }

    @Test func repeatedTimestampsSortStablyAndEqualTimeTranslationsRemainActiveTogether() throws {
        let document = try LyricsParser.parse(text: "[00:03.25][00:01.000]Repeated supplied line\n[00:01]Supplied translation\n[00:04]",
                                              recording: recording, format: .lrc)
        #expect(document.lines.map(\.id) == [1, 2, 0, 3])
        #expect(document.lines.map(\.startTime) == [1, 1, 3.25, 4])
        #expect(document.activeCues(at: 0.9).isEmpty)
        #expect(document.activeCues(at: 1).map(\.text) == ["Repeated supplied line", "Supplied translation"])
        #expect(document.activeCues(at: 3.249).map(\.id) == [1, 2])
        #expect(document.activeCues(at: 3.25).map(\.id) == [0])
        #expect(document.activeCues(at: 4).map(\.text) == [""])
        #expect(document.activeCues(at: 100).map(\.id) == [3])
    }

    @Test func informationalMetadataAndGlobalOffsetNeverSupplyRecordingIdentity() throws {
        let text = "[ar:Supplied artist]\n[ti:Supplied title]\n[00:01.20]First fixture\n[00:00.20]Second fixture\n[offset:+500]"
        let document = try LyricsParser.parse(text: text, recording: recording, format: .lrc)
        #expect(document.recording == recording)
        #expect(document.metadata["ar"] == "Supplied artist")
        #expect(document.metadata["offset"] == "+500")
        #expect(document.lines.map(\.startTime) == [0, 0.7])
        let delayed = try LyricsParser.parse(text: "[offset:200]\n[00:01]Fixture\n[offset:-250]", recording: recording, format: .lrc)
        #expect(delayed.lines.first?.startTime == 1.25)
    }

    @Test func secondsFractionSyntaxOffsetsAndOutOfRangeTimesFailWithoutRepair() throws {
        let malformed = ["[00:3]Fixture", "[00:03.1234]Fixture", "[00:03]Fixture\nUntimed line",
                         "[00:03Fixture", "[00:NaN]Fixture", "[offset:NaN]\n[00:03]Fixture",
                         "[offset:-9223372036854775808]\n[00:03]Fixture", "[ar:Title]Extra text"]
        for text in malformed {
            #expect(throws: LyricsError.self) { try LyricsParser.parse(text: text, recording: recording, format: .lrc) }
        }
        for text in ["[00:60]Fixture", "[1440:00.001]Fixture", "[999999999999999999999:00]Fixture",
                     "[1440:00]Fixture\n[offset:-1]"] {
            #expect(throws: LyricsError.self) { try LyricsParser.parse(text: text, recording: recording, format: .lrc) }
        }
        let boundary = try LyricsParser.parse(text: "[1440:00]Fixture", recording: recording, format: .lrc)
        #expect(boundary.lines.first?.startTime == 86_400)
    }

    @Test func emptyMetadataAndControlBytesCannotBecomeInventedLyrics() {
        for (text, format) in [(" \n\t", LyricsFormat.plain), ("[ar:Supplied artist]\n[00:01]", .lrc)] {
            #expect(throws: LyricsError.emptyLyrics) { try LyricsParser.parse(text: text, recording: recording, format: format) }
        }
        for scalar in ["\u{0}", "\u{1}", "\u{7F}"] {
            #expect(throws: LyricsError.invalidText) {
                try LyricsParser.parse(text: "Fixture" + scalar, recording: recording, format: .plain)
            }
        }
    }

    @Test func inputLineAndExpandedCueLimitsAreEnforced() {
        let oversized = Data(repeating: 65, count: LyricsParser.maximumInputBytes + 1)
        #expect(throws: LyricsError.inputTooLarge) { try LyricsParser.parse(data: oversized, recording: recording, format: .plain) }
        #expect(throws: LyricsError.inputTooLarge) {
            try LyricsParser.parse(text: String(repeating: "é", count: LyricsParser.maximumInputBytes / 2 + 1), recording: recording, format: .plain)
        }
        #expect(throws: LyricsError.tooManyLines) {
            try LyricsParser.parse(text: String(repeating: "Fixture\n", count: LyricsParser.maximumLines), recording: recording, format: .plain)
        }
        #expect(throws: LyricsError.tooManyCues) {
            try LyricsParser.parse(text: String(repeating: "[00:01]", count: LyricsParser.maximumCues + 1) + "Fixture", recording: recording, format: .lrc)
        }
    }

    @Test func unavailableOrNonfinitePositionsDoNotSelectAFalseCue() throws {
        let document = try LyricsParser.parse(text: "[00:02]Fixture", recording: recording, format: .lrc)
        for position in [-1, Double.nan, .infinity, -.infinity] { #expect(document.activeCues(at: position).isEmpty) }
        #expect(document.activeCues(at: 2).first?.startTime == 2)
    }

    @Test func exactRecordingIdentityRejectsMissingAndConnectionIdentifiers() throws {
        for recording in [LyricsRecording(mediaID: self.recording.mediaID, sourcePartID: ""),
                          .init(mediaID: .init(account: "", server: "s", library: "l", key: "k"), sourcePartID: "part"),
                          .init(mediaID: self.recording.mediaID, sourcePartID: "https://fixture.invalid/part"),
                          .init(mediaID: self.recording.mediaID, sourcePartID: "part\nother")] {
            #expect(!recording.isValid)
            #expect(throws: LyricsError.invalidRecording) { try LyricsParser.parse(text: "Fixture", recording: recording, format: .plain) }
        }
        #expect(try JSONDecoder().decode(LyricsRecording.self, from: JSONEncoder().encode(recording)) == recording)
        #expect(recording != LyricsRecording(mediaID: recording.mediaID, sourcePartID: "different-edition-part"))
    }

    @Test func cancellationIsObservedForPlainAndTimedParsing() async {
        for format in LyricsFormat.allCases {
            let recording = self.recording
            let task = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                return try LyricsParser.parse(text: format == .plain ? "Fixture" : "[00:01]Fixture", recording: recording, format: format)
            }
            await #expect(throws: CancellationError.self) { try await task.value }
        }
    }

    private func utf16(_ text: String, little: Bool) -> Data {
        var bytes: [UInt8] = little ? [0xFF, 0xFE] : [0xFE, 0xFF]
        for unit in text.utf16 {
            let low = UInt8(truncatingIfNeeded: unit), high = UInt8(truncatingIfNeeded: unit >> 8)
            bytes.append(contentsOf: little ? [low, high] : [high, low])
        }
        return Data(bytes)
    }
}
