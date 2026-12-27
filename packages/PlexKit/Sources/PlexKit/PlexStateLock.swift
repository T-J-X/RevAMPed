#if canImport(os)
import os
typealias PlexStateLock<State> = OSAllocatedUnfairLock<State>
#else
import Foundation

/// The portable fixture host has no unfair lock. Only the synchronous state
/// transition is shared. No credential store or native presence is emulated.
final class PlexStateLock<State: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var state: State

    init(initialState: State) { state = initialState }

    func withLock<Result>(_ operation: (inout State) throws -> Result) rethrows -> Result {
        lock.lock()
        defer { lock.unlock() }
        return try operation(&state)
    }

    func withLockUnchecked<Result>(_ operation: (inout State) throws -> Result) rethrows -> Result {
        try withLock(operation)
    }
}
#endif
