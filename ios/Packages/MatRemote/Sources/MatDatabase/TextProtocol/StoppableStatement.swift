import Foundation

/// Runs a statement so that it can be stopped ON THE SERVER: when the task is cancelled or the time is up, `stop` tells the server over a connection of
/// its own – again after a moment, because the first word may come before the server began –, and `body` ends with what the server then answers. When
/// it does not answer either, `abort` closes the connection, so that a stop takes seconds at most.
///
/// Stopped it counts only when the server says so: the statement ends with an error of the server's, or `stop` was told yes. Else the error has the reason
/// `.stopUnconfirmed` – the closed connection alone stops nothing, and a statement that gave its answer all the same was carried out.
func databaseStoppable<T: Sendable>(
    seconds: Double? = nil, stop: @escaping @Sendable () async -> Bool, abort: @escaping @Sendable () -> Void,
    _ body: @escaping @Sendable () async throws -> T
) async throws -> T {
    try Task.checkCancellation()
    let stopper = Stopper(stop: stop, abort: abort)
    let timer = seconds.map { seconds in
        Task.detached {
            guard (try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))) != nil else { return }
            stopper.start(late: true)
        }
    }
    defer { timer?.cancel(); stopper.finished() }
    do {
        let value = try await withTaskCancellationHandler { try await body() } onCancel: { stopper.start(late: false) }
        // Also when an answer came: it may be only what was there when the statement was stopped.
        if stopper.isLate || Task.isCancelled { throw AnsweredNevertheless() }
        return value
    } catch {
        let isLate = stopper.isLate, isCancelled = Task.isCancelled
        guard isLate || isCancelled else { throw error }
        var isStopped = (error as? DatabaseError)?.code != nil
        if !isStopped, !(error is AnsweredNevertheless) { isStopped = await stopper.isConfirmed() }
        if isCancelled { throw isStopped ? CancellationError() : DatabaseSession.unconfirmedStop }
        throw DatabaseError(.timeout, "The server did not finish in time.", reason: isStopped ? nil : .stopUnconfirmed)
    }
}

private struct AnsweredNevertheless: Error {}

private final class Stopper: @unchecked Sendable {
    private static let pauses: [Double] = [0, 0.5, 1, 2, 3]
    private static let abortAfter = 8.0

    private let stop: @Sendable () async -> Bool
    private let abort: @Sendable () -> Void
    private let lock = NSLock()
    private var started = false
    private var late = false
    private var done = false
    private var telling = false
    private var confirmed = false

    init(stop: @escaping @Sendable () async -> Bool, abort: @escaping @Sendable () -> Void) { self.stop = stop; self.abort = abort }

    var isLate: Bool { lock.withLock { late } }
    private var isDone: Bool { lock.withLock { done } }
    func finished() { lock.withLock { done = true } }

    /// Whether the server said yes. The connection may have ended a moment before that word came; in a task of its own, as the statement's is cancelled.
    func isConfirmed() async -> Bool {
        await Task.detached { [self] in
            for _ in 0..<100 where lock.withLock({ telling && !confirmed }) { try? await Task.sleep(nanoseconds: 20_000_000) }
            return lock.withLock { confirmed }
        }.value
    }

    /// Runs in tasks of its own: the statement's task is the one that was cancelled.
    func start(late: Bool) {
        let first = lock.withLock { () -> Bool in
            guard !started, !done else { return false }
            started = true
            self.late = late
            return true
        }
        guard first else { return }
        Task.detached { [self] in
            for pause in Self.pauses {
                try? await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000))
                guard lock.withLock({ if !done { telling = true }; return !done }) else { return }
                let isStopped = await stop()
                lock.withLock { telling = false; confirmed = confirmed || isStopped }
                if isStopped { return }
            }
        }
        Task.detached { [self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.abortAfter * 1_000_000_000))
            if !isDone { abort() }
        }
    }
}
