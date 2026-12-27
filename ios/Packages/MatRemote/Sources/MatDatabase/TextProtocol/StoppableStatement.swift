import Foundation

/// Runs a statement so that it can be stopped ON THE SERVER: when the task is cancelled or the time is up, `stop` tells the server over a connection of
/// its own – again after a moment, because the first word may come before the server began –, and `body` ends with what the server then answers. When
/// it does not answer either, `abort` closes the connection, so that a stop takes seconds at most.
func databaseStoppable<T: Sendable>(
    seconds: Double? = nil, stop: @escaping @Sendable () async -> Void, abort: @escaping @Sendable () -> Void,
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
        // MySQL's SLEEP ends without an error when it is stopped: what came is then not the statement's answer.
        if stopper.isLate { throw DatabaseError(.timeout, "") }
        try Task.checkCancellation()
        return value
    } catch {
        if Task.isCancelled { throw CancellationError() }
        if stopper.isLate { throw DatabaseError(.timeout, "The server did not finish in time; the statement was stopped.") }
        throw error
    }
}

private final class Stopper: @unchecked Sendable {
    private static let pauses: [Double] = [0, 0.5, 1, 2, 3]
    private static let abortAfter = 8.0

    private let stop: @Sendable () async -> Void
    private let abort: @Sendable () -> Void
    private let lock = NSLock()
    private var started = false
    private var late = false
    private var done = false

    init(stop: @escaping @Sendable () async -> Void, abort: @escaping @Sendable () -> Void) { self.stop = stop; self.abort = abort }

    var isLate: Bool { lock.withLock { late } }
    private var isDone: Bool { lock.withLock { done } }
    func finished() { lock.withLock { done = true } }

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
                if isDone { return }
                await stop()
            }
        }
        Task.detached { [self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.abortAfter * 1_000_000_000))
            if !isDone { abort() }
        }
    }
}
