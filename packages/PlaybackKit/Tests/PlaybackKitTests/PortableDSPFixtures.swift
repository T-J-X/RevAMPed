import AudioDSP
import Foundation
#if os(Linux)
@testable import LibraryStore
typealias OSAllocatedUnfairLock<State: Sendable> = StoreStateLock<State>

/// Test-only indexing of the C engine's flexible array member. Allocation
/// belongs to the fixture. No OS decoder, HAL or player is provided here.
struct UnsafeMutableAudioBufferListPointer {
    let unsafeMutablePointer: UnsafeMutablePointer<AudioBufferList>
    init(_ pointer: UnsafeMutablePointer<AudioBufferList>) {
        unsafeMutablePointer = pointer
    }
    private var base: UnsafeMutablePointer<AudioBuffer> {
        let offset = MemoryLayout<AudioBufferList>.offset(of: \.mBuffers)!
        return UnsafeMutableRawPointer(unsafeMutablePointer).advanced(by: offset)
            .assumingMemoryBound(to: AudioBuffer.self)
    }
    subscript(_ index: Int) -> AudioBuffer {
        get {
            precondition(index >= 0 && index < Int(unsafeMutablePointer.pointee.mNumberBuffers))
            return base[index]
        }
        nonmutating set {
            precondition(index >= 0 && index < Int(unsafeMutablePointer.pointee.mNumberBuffers))
            base[index] = newValue
        }
    }
}

extension AudioBufferList {
    static func allocate(maximumBuffers count: Int) -> UnsafeMutableAudioBufferListPointer {
        precondition((1...Int(REVEQMaximumChannels)).contains(count))
        let descriptor = UnsafeMutablePointer<AudioBufferList>.allocate(capacity: count)
        descriptor.initialize(repeating: .init(), count: count)
        descriptor.pointee.mNumberBuffers = UInt32(count)
        return UnsafeMutableAudioBufferListPointer(descriptor)
    }
}
#endif
