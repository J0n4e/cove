import Foundation

/// A value shared between threads, read and written only while its lock is held. Replaces the
/// `nonisolated(unsafe) static var` + separate `NSLock` pairs, where nothing stopped a caller from
/// touching the value without the lock (audit D2).
final class Locked<Value>: @unchecked Sendable {   // @unchecked: every access to `value` goes through `lock`
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) { self.value = value }

    /// Runs `body` with the value while holding the lock. Keep it short and never call back into code that
    /// may take the same lock.
    @discardableResult
    func withLock<R>(_ body: (inout Value) throws -> R) rethrows -> R {
        lock.lock(); defer { lock.unlock() }
        return try body(&value)
    }

    /// A copy of the current value.
    var current: Value {
        get { withLock { $0 } }
        set { withLock { $0 = newValue } }
    }
}
