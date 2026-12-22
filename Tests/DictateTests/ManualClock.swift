import Foundation
import Observation

final class ManualClock: Clock, @unchecked Sendable {
    struct Instant: InstantProtocol {
        var offset: Duration

        func advanced(by duration: Duration) -> Instant { Instant(offset: offset + duration) }
        func duration(to other: Instant) -> Duration { other.offset - offset }
        static func < (lhs: Instant, rhs: Instant) -> Bool { lhs.offset < rhs.offset }
    }

    private struct Sleeper {
        let id: UUID
        let deadline: Instant
        /// A sleep with a tolerance is a timeout guarding other work, not the next tick of a loop.
        let isTimeout: Bool
        let continuation: CheckedContinuation<Void, any Error>
    }

    private let lock = NSLock()
    private var current = Instant(offset: .zero)
    private var sleepers: [Sleeper] = []
    private var sleeperWakeups: [Wakeup] = []

    var now: Instant { lock.withLock { current } }
    var minimumResolution: Duration { .zero }
    /// Timeouts are left out, so `tick` returns only once the loop under test sleeps again.
    var sleeperCount: Int { lock.withLock { count(timeouts: false) } }

    private func count(timeouts: Bool) -> Int { sleepers.count { $0.isTimeout == timeouts } }

    func sleep(until deadline: Instant, tolerance: Duration?) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                register(Sleeper(id: id, deadline: deadline, isTimeout: tolerance != nil, continuation: continuation))
            }
        } onCancel: {
            cancel(id)
        }
    }

    func advance(by duration: Duration) {
        lock.lock()
        current = current.advanced(by: duration)
        let due = sleepers.filter { $0.deadline <= current }
        sleepers.removeAll { $0.deadline <= current }
        lock.unlock()
        due.forEach { $0.continuation.resume() }
    }

    func waitForSleepers(_ count: Int = 1, timeouts: Bool = false) async {
        while !Task.isCancelled, let wakeup = wakeupUnlessSleeping(count, timeouts: timeouts) {
            await wakeup.wait()
        }
    }

    private func wakeupUnlessSleeping(_ target: Int, timeouts: Bool) -> Wakeup? {
        lock.withLock {
            guard count(timeouts: timeouts) < target else { return nil }
            let wakeup = Wakeup()
            sleeperWakeups.append(wakeup)
            return wakeup
        }
    }

    func tick(by duration: Duration = .seconds(1)) async {
        advance(by: duration)
        await waitForSleepers()
    }

    private func register(_ sleeper: Sleeper) {
        lock.lock()
        if Task.isCancelled {
            lock.unlock()
            sleeper.continuation.resume(throwing: CancellationError())
        } else if sleeper.deadline <= current {
            lock.unlock()
            sleeper.continuation.resume()
        } else {
            sleepers.append(sleeper)
            let wakeups = sleeperWakeups
            sleeperWakeups = []
            lock.unlock()
            wakeups.forEach { $0.fire() }
        }
    }

    private func cancel(_ id: UUID) {
        lock.lock()
        guard let index = sleepers.firstIndex(where: { $0.id == id }) else {
            lock.unlock()
            return
        }
        let sleeper = sleepers.remove(at: index)
        lock.unlock()
        sleeper.continuation.resume(throwing: CancellationError())
    }
}

final class Wakeup: Sendable {
    private let (stream, continuation) = AsyncStream<Never>.makeStream()

    func wait() async {
        for await _ in stream {}
    }

    func fire() {
        continuation.finish()
    }
}

@MainActor
func waitUntil(_ condition: @escaping @MainActor () -> Bool) async {
    while !condition(), !Task.isCancelled {
        let wakeup = Wakeup()
        withObservationTracking {
            _ = condition()
        } onChange: {
            wakeup.fire()
        }
        await wakeup.wait()
    }
}

@MainActor
func drainMainActor() async {
    await Task { @MainActor in }.value
}
