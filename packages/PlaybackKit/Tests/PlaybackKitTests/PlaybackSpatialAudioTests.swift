import Foundation
import Testing
@testable import PlaybackKit

@Suite("System audio decisions for the current occurrence")
struct PlaybackSpatialAudioTests {
    private typealias Stream = PlaybackStreamDescription

    private func row(_ format: UInt32 = 0x6C70636D, channels: UInt32 = 2, rate: Double = 48_000,
                     layout: Stream.Layout = .conventional) -> Stream {
        .init(format: format, channels: channels, rate: rate, layout: layout)
    }
    private func path(_ primary: Stream, _ alternatives: [Stream] = [], richest: Stream? = nil) -> PlaybackSignalPath {
        .inspect(primary, alternatives: alternatives, richest: richest)
    }

    @Test func listeningAndStudyPreferencesNeverCrossSuites() throws {
        let id = UUID().uuidString
        let listening = try #require(UserDefaults(suiteName: "test.listen.\(id)"))
        let study = try #require(UserDefaults(suiteName: "test.study.\(id)"))
        defer {
            listening.removePersistentDomain(forName: "test.listen.\(id)")
            study.removePersistentDomain(forName: "test.study.\(id)")
        }
        let key = "RevAMPed.spatialAudioPreference.v1"
        #expect(SpatialAudioPreference.load(from: nil) == .systemDefault)
        #expect(SpatialAudioPreference.load(from: listening) == .systemDefault)
        SpatialAudioPreference.off.persist(to: listening)
        SpatialAudioPreference.includeStereo.persist(to: study)
        SpatialAudioPreference.systemDefault.persist(to: nil)
        #expect(SpatialAudioPreference.load(from: listening) == .off)
        #expect(SpatialAudioPreference.load(from: study) == .includeStereo)
        study.set("unknown-profile", forKey: key)
        #expect(SpatialAudioPreference.load(from: study) == .systemDefault)
        #expect(listening.string(forKey: key) == "off")
        #expect(study.string(forKey: key) == "unknown-profile")
    }

    @Test func tagSizeIsBoundedBeforeReadingFormatList() {
        for stride in [24, 40, 48, 64] {
            #expect(PlaybackSignalPath.formatCount(bytes: 0, stride: stride, hasPointer: false) == 0)
            #expect(PlaybackSignalPath.formatCount(bytes: 0, stride: stride, hasPointer: true) == nil)
            #expect(PlaybackSignalPath.formatCount(bytes: stride, stride: stride, hasPointer: false) == nil)
            for count in 1...PlaybackSignalPath.maximumFormats {
                #expect(PlaybackSignalPath.formatCount(bytes: stride * count, stride: stride, hasPointer: true) == count)
                #expect(PlaybackSignalPath.formatCount(bytes: stride * count - 1, stride: stride, hasPointer: true) == nil)
            }
            for invalid in [Int.min, -1, stride * 33, Int.max] {
                #expect(PlaybackSignalPath.formatCount(bytes: invalid, stride: stride, hasPointer: true) == nil)
            }
        }
        #expect(PlaybackSignalPath.formatCount(bytes: 1, stride: 0, hasPointer: true) == nil)
        #expect(PlaybackSignalPath.formatCount(bytes: Int.min, stride: -1, hasPointer: true) == nil)
    }

    @Test func sourceMarkerIsSeparateFromDecoderAndOutput() {
        let core = row(Stream.enhancedAC3, channels: 6)
        let object = row(Stream.joc, channels: 6)
        for list in [[object], [core, object], [object, core]] {
            let capable = path(core, list, richest: object)
            let coreOnly = path(core, list, richest: core)
            let unknown = path(core, list)
            #expect(capable == .joc(decoder: .objectFormat))
            #expect(coreOnly == .joc(decoder: .core))
            #expect(unknown == .joc(decoder: .unknown))
            #expect(capable.sourceSummary == coreOnly.sourceSummary)
            #expect(capable.sourceSummary?.contains("Atmos") == true)
            #expect(capable.systemProcessingReason != coreOnly.systemProcessingReason)
            #expect(coreOnly.systemProcessingReason != unknown.systemProcessingReason)
            #expect(!capable.allowsPCM && !coreOnly.allowsPCM && !unknown.allowsPCM)
        }
        #expect(path(core, [core], richest: object) == .dolbyDigital(enhanced: true))
        #expect(path(row(Stream.ac3)) == .dolbyDigital(enhanced: false))
        #expect(path(object) == .unverified)
        #expect(path(row(), [object]) == .unverified)
        #expect(path(row(), richest: object) == .unverified)
        #expect(path(row(channels: 12)).sourceSummary?.contains("Atmos") == false)
    }

    @Test func contradictoryBinauralOrDolbyEvidencePreservesTheSystemDefault() {
        let binaural = row(layout: .binaural)
        let core = row(Stream.enhancedAC3, channels: 6)
        let legacy = row(Stream.ac3, channels: 6)
        let object = row(Stream.joc, channels: 6)
        for decision in [
            path(core, [binaural]), path(binaural, [core]), path(binaural, richest: core),
            path(row(channels: 1, layout: .binaural)), path(row(channels: 6, layout: .binaural)),
            path(row(0xDEADBEEF, layout: .binaural)), path(row(), [row(0x616C6163, layout: .binaural)]),
            path(row(layout: .other), [binaural]), path(binaural, richest: row(layout: .other)),
            path(row(Stream.enhancedAC3, layout: .binaural)), path(legacy, [object]),
            path(legacy, [core]), path(object, [legacy, object]), path(core, [legacy, object])
        ] {
            #expect(decision == .unverified)
            #expect(decision.sourceSummary == nil)
            #expect(!decision.allowsPCM)
            #expect(decision.spatialization(for: .systemDefault) == .systemDefault)
            #expect(decision.spatialization(for: .includeStereo) == .systemDefault)
        }
        #expect(path(core, [object], richest: legacy) == .joc(decoder: .unknown))
        #expect(path(core, [object], richest: row(Stream.joc, layout: .binaural)) == .joc(decoder: .unknown))
        #expect(path(binaural, richest: row()) == .binaural)
        #expect(path(row(), richest: binaural) == .unverified)
    }

    @Test func unknownMixedAndMalformedRowsLeaveTheSystemMixUntouched() {
        for channels: UInt32 in [0, 257, .max] {
            #expect(path(row(channels: channels)) == .unverified)
        }
        for rate in [0, -1, Double.infinity, -.infinity, .nan] {
            #expect(path(row(rate: rate)) == .unverified)
            #expect(path(row(), [row(rate: rate)]) == .unverified)
            #expect(path(row(), richest: row(rate: rate)) == .unverified)
        }
        let primary = row()
        #expect(path(row(0xDEADBEEF)) == .unverified)
        #expect(path(primary, [row(0x616C6163)]) == .unverified)
        #expect(path(primary, [row(layout: .other)]) == .unverified)
        #expect(path(primary, [row(channels: 6)]) == .unverified)
        #expect(path(primary, Array(repeating: primary, count: 33)) == .unverified)
        #expect(path(primary, Array(repeating: primary, count: 32)).allowsPCM)
        #expect(path(primary, richest: row(channels: 8)) == .unverified)
        #expect(path(primary, richest: row(layout: .other)) == .unverified)
    }

    @Test func ordinaryMonoAndStereoKeepTheExistingEQAtTheInspectedRate() {
        let formats: [UInt32] = [0x6C70636D, 0x616C6163, 0x666C6163, 0x2E6D7033, 0x6F707573,
                                 0x766F7262, 0x616C6177, 0x756C6177, 0x61616320, 0x61616368, 0x61616370]
        for format in formats {
            for channels: UInt32 in [1, 2] {
                for rate: Double in [8_000, 11_025, 22_050, 44_100, 48_000, 88_200, 96_000, 176_400, 192_000, 384_000, 768_000] {
                    let stream = row(format, channels: channels, rate: rate)
                    let signal = path(stream, [stream], richest: stream)
                    #expect(signal.allowsPCM && signal.systemProcessingReason == nil)
                    #expect(signal.spatialization(for: .systemDefault) == .systemDefault)
                    #expect(signal.spatialization(for: .includeStereo) == .includeStereo)
                    #expect(signal.spatialization(for: .off) == .off)
                }
            }
        }
        #expect(path(row(0x61616320), [row(0x61616368, rate: 96_000)]).allowsPCM)
    }

    @Test func binauralAndUnconfirmedLayoutsNeverAcquireAnExtraSpatialEffect() {
        let binaural = row(layout: .binaural)
        for stream in [path(binaural), path(row(), [binaural])] {
            #expect(stream == .binaural)
            #expect(!stream.allowsPCM)
            for pref in SpatialAudioPreference.allCases {
                #expect(stream.spatialization(for: pref) == .off)
            }
        }
        for signal in [PlaybackSignalPath.unverified, .protectedContent, .joc(decoder: .objectFormat),
                       .dolbyDigital(enhanced: true), path(row(channels: 6)), path(row(channels: 8))] {
            #expect(!signal.allowsPCM)
            #expect(signal.systemProcessingReason?.contains("bypassed") == true)
            #expect(signal.spatialization(for: .includeStereo) == .systemDefault)
            #expect(signal.spatialization(for: .off) == .off)
        }
    }

    @Test func onlyAPlayingOccurrenceOnItsCurrentRouteReportsRendering() {
        let source = UUID(), route = UUID()
        var state = SpatialPlaybackState()
        let active = SpatialPlaybackObservation(route: .carAudio, mode: .dolbyAtmos, spatialAudioEnabled: false)
        state.publish(active, source: source, route: route, active: true)
        #expect(state.current(source: source, route: route, active: true)?.renderingSummary == "Dolby Atmos")
        #expect(state.current(source: UUID(), route: route, active: true) == nil)
        #expect(state.current(source: source, route: UUID(), active: true) == nil)
        #expect(state.current(source: source, route: route, active: false) == nil)
        state.publish(active, source: source, route: route, active: false)
        #expect(state.current(source: source, route: route, active: true) == nil)
        state.publish(active, source: source, route: route, active: true)
        state.publish(nil, source: source, route: route, active: true)
        #expect(state.observation == nil)
    }

    @Test func headphonesPreferenceIsNeverAnAtmosOrMotionObservation() {
        for mode: SpatialPlaybackObservation.Mode in [.monoStereo, .surround, .spatialAudio, .dolbyAudio, .dolbyAtmos] {
            let headphones = SpatialPlaybackObservation(route: .other, mode: mode, spatialAudioEnabled: true)
            #expect(headphones.renderingSummary == nil)
            #expect(SpatialPlaybackState.trackingSummary(headphones, preference: .systemDefault, binaural: false)
                .contains("Control Center"))
            for route: SpatialPlaybackObservation.Route in [.carAudio, .airPlay] {
                let output = SpatialPlaybackObservation(route: route, mode: mode, spatialAudioEnabled: false)
                #expect(output.renderingSummary == mode.title)
                #expect(output.renderingSummary?.contains("Atmos") == (mode == .dolbyAtmos))
            }
        }
        #expect(SpatialPlaybackObservation(route: .airPlay, mode: nil, spatialAudioEnabled: true).renderingSummary == nil)
        #expect(SpatialPlaybackState.trackingSummary(nil, preference: .off, binaural: false).contains("off"))
        #expect(SpatialPlaybackState.trackingSummary(nil, preference: .includeStereo, binaural: true).contains("binaural"))
    }
}
