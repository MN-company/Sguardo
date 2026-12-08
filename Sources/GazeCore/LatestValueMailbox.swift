import Foundation

/// Single-slot handoff from a producer to a consumer on a different executor.
/// `offer` returns true exactly when a consumer task must be scheduled. Replacing
/// a pending value never schedules another task. `take` releases the scheduling
/// token atomically; an offer during consumption can schedule the next drain.
public final class LatestValueMailbox<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: Value?
    private var scheduled = false
    private var replaced = 0

    public init() {}

    public func offer(_ value: Value) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if scheduled { replaced += 1 }
        pending = value
        guard !scheduled else { return false }
        scheduled = true
        return true
    }

    public func take() -> (value: Value, replaced: Int)? {
        lock.lock(); defer { lock.unlock() }
        guard let value = pending else { return nil }
        let count = replaced
        pending = nil
        replaced = 0
        scheduled = false
        return (value, count)
    }
}
