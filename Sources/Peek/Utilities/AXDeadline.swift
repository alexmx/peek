import Foundation

/// A time limit for work made of many accessibility reads.
///
/// A read can't be interrupted, and one sent to an app that stopped responding fails only
/// after about 1.5s (`AXBridge` then reports `appNotResponding`). An app that answers slowly
/// never fails, but a tree walk makes thousands of reads, so the code making them has to
/// check the clock in between. Racing it against a timer from
/// outside doesn't work: a task group still waits for the blocked read before returning.
struct AXDeadline {
    /// Limit for one walk over an accessibility tree.
    static let walkLimit: TimeInterval = 10

    private let limit: TimeInterval
    private let end: ContinuousClock.Instant

    init(limit: TimeInterval = walkLimit) {
        self.limit = limit
        self.end = .now + .seconds(limit)
    }

    var hasPassed: Bool {
        end <= .now
    }

    /// Seconds left; negative once passed.
    var remaining: TimeInterval {
        ContinuousClock.now.duration(to: end) / .seconds(1)
    }

    /// Throw `PeekError.timeout` once the limit has passed.
    func check() throws {
        if hasPassed { throw PeekError.timeout("read accessibility tree", limit) }
    }
}
