import Foundation
import Testing
@testable import RevAMPedDomain

@Suite struct ListeningProgressTests {
    private let track = MediaID(account: "fixture", server: "studio", library: "tones", key: "tone")

    @Test(arguments: [12, 240, 480, 900])
    func qualificationIsOnePerActualPass(_ duration: Int) throws {
        let origin = ContinuousClock.now, occurrence = UUID()
        var tracker = ListeningProgress()
        var results: [QualifiedListen] = []
        for second in 0...duration {
            let sample = ListeningObservation.progress(occurrence: occurrence, recording: track,
                                                         position: Double(second), duration: Double(duration))
            if let play = tracker.receive(sample, at: origin.advanced(by: .seconds(second))) { results.append(play) }
        }
        #expect(results.count == 1)
        #expect(results.first?.observedSeconds == min(Double(duration) / 2, 240))
        _ = tracker.receive(.finished)
        for second in 0...duration {
            let sample = ListeningObservation.progress(occurrence: occurrence, recording: track,
                                                         position: Double(second), duration: Double(duration))
            if let play = tracker.receive(sample, at: origin.advanced(by: .seconds(duration + second))) { results.append(play) }
        }
        #expect(results.count == 2 && results[0].id != results[1].id)
    }

    @Test func seekSuspensionPauseAndRetryProduceNoExtraTime() {
        let origin = ContinuousClock.now, occurrence = UUID()
        var tracker = ListeningProgress()
        func sample(_ position: Double, _ time: Int) -> QualifiedListen? {
            tracker.receive(.progress(occurrence: occurrence, recording: track, position: position, duration: 12),
                            at: origin.advanced(by: .seconds(time)))
        }
        #expect(sample(0, 0) == nil)
        #expect(sample(1, 1) == nil)
        #expect(sample(10, 2) == nil)
        #expect(sample(11, 30) == nil)
        _ = tracker.receive(.interrupted)
        #expect(sample(12, 31) == nil)
        #expect(sample(0, 32) == nil)
        for second in 1...4 { #expect(sample(Double(second), 32 + second) == nil) }
        #expect(sample(5, 37)?.observedSeconds == 6)
        _ = tracker.receive(.interrupted)
        for second in 0...12 { #expect(sample(Double(second), 38 + second) == nil) }
    }

    @Test func invalidInputsAndDifferentOccurrenceOrLibraryCannotAccumulate() {
        let origin = ContinuousClock.now
        var tracker = ListeningProgress()
        for position in [Double.nan, .infinity, -1, 100] {
            let result = tracker.receive(.progress(occurrence: UUID(), recording: track,
                                                  position: position, duration: 1), at: origin)
            #expect(result == nil)
        }
        for index in 0...12 {
            let result = tracker.receive(.progress(occurrence: UUID(), recording: track,
                                                  position: Double(index), duration: 12),
                                         at: origin.advanced(by: .seconds(index)))
            #expect(result == nil)
        }
        let same = UUID()
        for index in 0...12 {
            let scoped = MediaID(account: "person-\(index)", server: "studio", library: "tones", key: "tone")
            let result = tracker.receive(.progress(occurrence: same, recording: scoped,
                                                    position: Double(index), duration: 12),
                                         at: origin.advanced(by: .seconds(index)))
            #expect(result == nil)
        }
    }
}
