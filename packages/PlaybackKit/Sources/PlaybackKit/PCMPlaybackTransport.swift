import AudioDSP
import Foundation
import RevAMPedDomain

/// Value fence for an explicit finite manual run. It has no capability to
/// start a device, replace a player, advance the queue or publish history.
struct PCMManualAdmission: Equatable, Sendable {
    enum Intent { case newStart, resume, restore, seek }
    let boundary: PlaybackLookaheadCapture
    let timerRevision: UUID
    let transportEpoch: UUID

    init?(boundary: PlaybackLookaheadCapture, queue: PlaybackQueue, timer: PlaybackSleepTimer,
          intent: Intent, mode: PreparedBoundaryMode, transportEpoch: UUID) {
        let a = boundary.outgoing, b = boundary.incoming
        let left = a.track.id, right = b.track.id
        guard intent == .newStart, mode == .gapless, !timer.isActive, boundary.repeatMode == .off,
              queue.snapshot.entries.count == 2, queue.snapshot.entries == [a, b], queue.current == a,
              queue.snapshot.position == 0,
              // Selection of B must leave a usable queue revision.
              queue.revision < UInt64.max - 1,
              queue.revision == boundary.queueRevision, queue.revisionID == boundary.queueRevisionID,
              a.id != b.id, !left.account.isEmpty, !left.server.isEmpty, !left.library.isEmpty,
              !left.key.isEmpty, !right.key.isEmpty, left.account == right.account,
              left.server == right.server, left.library == right.library else { return nil }
        self.boundary = boundary
        self.timerRevision = timer.revision
        self.transportEpoch = transportEpoch
    }

    // Decode the actual first occurrence under this same immutable ticket.
    // The decoder looks up the capture's incoming occurrence.
    var currentHead: PlaybackLookaheadCapture {
        let b = boundary
        return .init(generation: b.generation, registrationID: b.registrationID,
                     queueRevision: b.queueRevision, queueRevisionID: b.queueRevisionID,
                     completionCycle: b.completionCycle, outgoing: b.outgoing, incoming: b.outgoing,
                     repeatMode: b.repeatMode, outputGeneration: b.outputGeneration,
                     routeGeneration: b.routeGeneration, routeContext: b.routeContext)
    }
}

/// Sample the live host controls at each command. The queue is checked
/// separately, because this clock legitimately updates position and makes
/// exactly one selection. No lookahead is required while paused or on B.
struct PCMManualControls: Sendable {
    var generation: UUID
    var registrationID: UUID
    var completionCycle: UUID
    var repeatMode: RepeatMode
    var outputGeneration: UUID
    var routeGeneration: UUID
    var routeContext: UUID?
    var timer: PlaybackSleepTimer
    var mode: PreparedBoundaryMode
    var transportEpoch: UUID

    fileprivate func permits(_ start: PCMManualAdmission) -> Bool {
        let b = start.boundary
        return generation == b.generation && registrationID == b.registrationID
            && completionCycle == b.completionCycle && repeatMode == b.repeatMode
            && outputGeneration == b.outputGeneration && routeGeneration == b.routeGeneration
            && routeContext == b.routeContext && mode == .gapless
            && !timer.isActive && timer.revision == start.timerRevision
            && transportEpoch == start.transportEpoch
    }
}

/// Serialized, finite manual render only. There is no Swift realtime callback.
/// No second byte borrower, decoder, resolver or engine is created. All entered
/// C work has returned before either voice can be released on this actor.
@MainActor
final class PCMPlaybackTransport {
    struct Receipt: Equatable, Sendable {
        let firstFrame: UInt64
        let nextFrame: UInt64
        let rendered: UInt32
        let consumedA: UInt32
        let consumedB: UInt32
        let positionB: UInt64
        let completedA: Bool
        let completedB: Bool
    }

    @MainActor private struct Voice {
        let window: PreparedPCMWindow
        let claim: PlaybackSourceClaim
        let pin: PCMRenderCopyReservation

        var active: Bool { claim.acquisition.holdsManagedClaim(claim) }

        static func reserve(_ window: PreparedPCMWindow, _ claim: PlaybackSourceClaim,
                            expected: PlaybackLookaheadCapture) -> Self? {
            guard window.capture == expected, window.receipt == claim.receipt,
                  claim.acquisition.holdsManagedClaim(claim),
                  case .local(let url) = claim.acquisition.source, url.isFileURL,
                  window.qualifiesPostTrimTimeline, window.windowStartFrame == 0,
                  case .verifiedPostTrimFrames(let frames) = window.length,
                  frames > 0, frames == window.windowFrames, frames == window.observedDecodedEndFrame,
                  frames <= UInt64(12 * window.format.sampleRate), (1...2).contains(window.format.channels),
                  (1...256).contains(window.chunks.count) else { return nil }
            let stride = UInt64(window.format.bytesPerFrame)
            var next: UInt64 = 0
            for chunk in window.chunks {
                guard chunk.startFrame == next, chunk.frames > 0, chunk.frames <= frames - next,
                      chunk.bytes.count == Int(chunk.frames * stride) else { return nil }
                next += chunk.frames
            }
            guard next == frames, let pin = window.makeRenderCopyReservation(bytes: Int(frames * stride)) else {
                return nil
            }
            return .init(window: window, claim: claim, pin: pin)
        }

        func copy(to pair: OpaquePointer, incoming: Bool) -> Bool {
            for chunk in window.chunks {
                guard !Task.isCancelled, chunk.bytes.withUnsafeBytes({ pointer in
                    REVPCMFiniteAppend(pair, incoming, UInt32(chunk.startFrame), pointer.baseAddress,
                                       UInt32(pointer.count))
                }) else { return false }
            }
            return true
        }
    }

    private static var lastGeneration: UInt64 = 0
    private let admission: PCMManualAdmission
    private let generation: UInt64
    private let split: UInt64
    private let end: UInt64
    private let rate: Double
    private var expectedRevisionID: UUID
    private var outgoing: Voice?
    private var incoming: Voice?
    private var pair: OpaquePointer?
    private(set) var nextFrame: UInt64 = 0
    var retired: Bool { pair == nil }

    #if canImport(AVFoundation)
    /// On Apple, obtain only the genuine owned decoded windows. The lifecycle
    /// remains the sole authority responsible for closing the acquisitions.
    static func prepare(_ ticket: PCMManualAdmission,
                        current: (PlaybackSourceClaim, PreparedPlaybackAsset),
                        next: (PlaybackSourceClaim, PreparedPlaybackAsset),
                        settings: EqualizerSettings) -> PCMPlaybackTransport? {
        guard let a = current.1.decodedHead, let b = next.1.decodedHead else { return nil }
        return PCMPlaybackTransport(ticket, current: (current.0, a), next: (next.0, b), settings: settings)
    }
    #elseif os(Linux)
    // Only the portable fixture package lacks AVFoundation.
    static func prepareFixture(_ ticket: PCMManualAdmission,
                               current: (PlaybackSourceClaim, PreparedPCMWindow),
                               next: (PlaybackSourceClaim, PreparedPCMWindow),
                               settings: EqualizerSettings = .init()) -> PCMPlaybackTransport? {
        PCMPlaybackTransport(ticket, current: current, next: next, settings: settings)
    }
    #endif

    private init?(_ ticket: PCMManualAdmission, current: (PlaybackSourceClaim, PreparedPCMWindow),
                  next: (PlaybackSourceClaim, PreparedPCMWindow), settings: EqualizerSettings) {
        guard !Task.isCancelled, Self.lastGeneration < .max, current.0.receipt != next.0.receipt,
              current.0.acquisition !== next.0.acquisition, current.1.format == next.1.format,
              current.1.sharesBudget(with: next.1),
              let a = Voice.reserve(current.1, current.0, expected: ticket.currentHead),
              let b = Voice.reserve(next.1, next.0, expected: ticket.boundary) else { return nil }
        Self.lastGeneration += 1
        let epoch = Self.lastGeneration
        var format = a.window.format.streamDescription
        var config = settings.configuration(sampleRate: a.window.format.sampleRate)
        guard let pair = REVPCMFiniteCreate(&format, UInt32(a.window.windowFrames), UInt32(b.window.windowFrames),
                                            epoch, &config) else { return nil }
        guard a.copy(to: pair, incoming: false), b.copy(to: pair, incoming: true),
              !Task.isCancelled, REVPCMFiniteSeal(pair) else {
            REVPCMFiniteDispose(pair)
            return nil
        }
        self.admission = ticket
        self.rate = a.window.format.sampleRate
        self.expectedRevisionID = ticket.boundary.queueRevisionID
        self.generation = epoch
        self.outgoing = a
        self.incoming = b
        self.split = a.window.windowFrames
        self.end = split + b.window.windowFrames
        self.pair = pair
    }

    private var occurrencePosition: Double {
        Double(nextFrame < split ? nextFrame : nextFrame - split) / rate
    }

    private func active(_ controls: PCMManualControls, queue: PlaybackQueue) -> OpaquePointer? {
        guard let pair else { return nil }
        let start = admission.boundary
        let onB = nextFrame >= split
        guard !Task.isCancelled, controls.permits(admission), incoming?.active == true,
              onB || outgoing?.active == true, queue.revisionID == expectedRevisionID,
              queue.revision == start.queueRevision + (onB ? 1 : 0),
              queue.snapshot.entries.count == 2, queue.snapshot.entries[0] == start.outgoing,
              queue.snapshot.entries[1] == start.incoming,
              queue.snapshot.currentID == (onB ? start.incoming.id : start.outgoing.id),
              queue.snapshot.position == occurrencePosition else {
            retire()
            return nil
        }
        return pair
    }

    /// Called again after transferring claims. A pull which ends B already
    /// disposed the C pair and must still validate the original control ticket.
    func permitsPublication(_ controls: PCMManualControls) -> Bool {
        controls.permits(admission)
    }

    /// Newly sealed pairs start paused. Resume never prepares or resets EQ.
    func setPaused(_ paused: Bool, controls: PCMManualControls, queue: PlaybackQueue) -> Bool {
        guard let pair = active(controls, queue: queue) else { return false }
        return REVPCMFiniteSetPaused(pair, generation, paused)
    }

    /// Hold the live queue exclusively for this synchronous manual pull.
    /// A user skip, reselect, edit/undo or seek must fail before any sample
    /// is written, even when the recording is repeated on both sides.
    func render(into samples: UnsafeMutableBufferPointer<Float>, frames: UInt32,
                controls: PCMManualControls, queue: inout PlaybackQueue) -> Receipt? {
        guard let pair = active(controls, queue: queue),
              let capacity = UInt32(exactly: samples.count) else { return nil }
        let result = REVPCMFiniteRender(pair, generation, samples.baseAddress, capacity, frames)
        guard result.status == REVPCMOK || result.status == REVPCMNoFrames else { return nil }
        let completedA = nextFrame < split && result.nextOutputFrame >= split
        let completedB = nextFrame < end && result.nextOutputFrame == end
        nextFrame = result.nextOutputFrame
        if completedA {
            guard REVPCMFiniteReleaseOutgoing(pair, generation) else { retire(); return nil }
            outgoing = nil
            // The preflight checks the two immutable occurrences and reserves
            // one revision. The actor cannot yield between validation and select.
            queue.select(admission.boundary.incoming.id)
            expectedRevisionID = queue.revisionID
        }
        if result.renderedFrames > 0 { queue.setPosition(occurrencePosition) }
        if completedB { retire() }
        return .init(firstFrame: result.startOutputFrame, nextFrame: nextFrame, rendered: result.renderedFrames,
                     consumedA: result.outgoingFramesConsumed, consumedB: result.incomingFramesConsumed,
                     positionB: result.incomingNextFrame, completedA: completedA, completedB: completedB)
    }

    /// A skip or seek ends this epoch. Never advance A's clock across skipped
    /// samples, record false completion or reuse B under an old occurrence.
    func retire() {
        if let pair { REVPCMFiniteDispose(pair) }
        pair = nil
        outgoing = nil
        incoming = nil
    }

    isolated deinit { retire() }
}
