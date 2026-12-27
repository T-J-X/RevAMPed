#if canImport(os)
import os
typealias StoreStateLock<State> = OSAllocatedUnfairLock<State>
#else
import Foundation

/// One synchronous writer for the cancellation/progress cells on the portable host.
final class StoreStateLock<State: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var state: State
    init(initialState: State) { state = initialState }
    func withLock<Result>(_ operation: (inout State) throws -> Result) rethrows -> Result {
        lock.lock()
        defer { lock.unlock() }
        return try operation(&state)
    }
}
#endif
