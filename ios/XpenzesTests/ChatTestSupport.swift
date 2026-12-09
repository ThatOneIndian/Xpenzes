import Foundation
@testable import Xpenzes

/// A clock the test moves by hand: `sleep` returns only when `advance(by:)` reaches its deadline
/// (or the sleeping task is cancelled), so timing tests never depend on real time.
final class ManualClock: @unchecked Sendable {
    private struct Sleeper { let id: Int; let deadline: Duration; let continuation: CheckedContinuation<Void, Error> }
    private let lock = NSLock()
    private let base = ContinuousClock.Instant.now
    private var offset = Duration.zero
    private var sleepers: [Sleeper] = []
    private var nextID = 0

    var clock: ChatClock {
        ChatClock(now: { [self] in lock.lock(); defer { lock.unlock() }; return base.advanced(by: offset) },
                  sleep: { [self] in try await sleep($0) })
    }

    var waiterCount: Int { lock.lock(); defer { lock.unlock() }; return sleepers.count }

    func advance(by amount: Duration) {
        lock.lock()
        offset += amount
        let due = sleepers.filter { $0.deadline <= offset }
        sleepers.removeAll { $0.deadline <= offset }
        lock.unlock()
        due.forEach { $0.continuation.resume() }
    }

    private func takeID() -> Int { lock.lock(); defer { lock.unlock() }; nextID += 1; return nextID }

    private func sleep(_ duration: Duration) async throws {
        let id = takeID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                lock.lock()
                if Task.isCancelled { lock.unlock(); c.resume(throwing: CancellationError()); return }
                sleepers.append(Sleeper(id: id, deadline: offset + duration, continuation: c))
                lock.unlock()
            }
        } onCancel: {
            lock.lock()
            let hit = sleepers.first { $0.id == id }
            sleepers.removeAll { $0.id == id }
            lock.unlock()
            hit?.continuation.resume(throwing: CancellationError())
        }
    }
}

enum Wait {
    /// Yields until `condition` holds (up to 10 s of real time, as a hang guard only).
    @MainActor
    static func until(_ condition: () -> Bool) async -> Bool {
        let end = ContinuousClock.now.advanced(by: .seconds(10))
        while !condition() {
            if ContinuousClock.now > end { return false }
            await Task.yield()
        }
        return true
    }

    /// Lets already-runnable tasks run, so a "nothing else happened" check is meaningful.
    @MainActor
    static func settle() async { for _ in 0..<50 { await Task.yield() } }
}
