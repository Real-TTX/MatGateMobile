import Foundation
import MatRemoteCore

/// A result that comes once, before or after somebody waits for it.
private final class OneResult<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?
    private var result: Result<T, Error>?

    /// False when there was a result before.
    @discardableResult
    func put(_ new: Result<T, Error>) -> Bool {
        let (first, waiting) = lock.withLock { () -> (Bool, CheckedContinuation<T, Error>?) in
            guard result == nil else { return (false, nil) }
            result = new
            defer { continuation = nil }
            return (true, continuation)
        }
        waiting?.resume(with: new)
        return first
    }

    func wait(_ new: CheckedContinuation<T, Error>) {
        let ready = lock.withLock { () -> Result<T, Error>? in
            if result == nil { continuation = new }
            return result
        }
        if let ready { new.resume(with: ready) }
    }
}

/// Runs what does not end by itself when the task is cancelled (opening a connection, a question to the person): a cancelled call goes on at once;
/// `late` gets a result nobody waits for any more. (As `ftpRace` in MatFiles.)
func databaseRace<T: Sendable>(late: @escaping @Sendable (T) -> Void = { _ in }, _ body: @escaping @Sendable () async throws -> T) async throws -> T {
    let result = OneResult<T>()
    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
            result.wait(continuation)
            Task {
                do {
                    let value = try await body()
                    if !result.put(.success(value)) { late(value) }
                } catch {
                    result.put(.failure(error))
                }
            }
        }
    } onCancel: {
        result.put(.failure(CancellationError()))
    }
}

/// Reads or writes of `stream` with a time limit, for connecting and signing in; a cancelled task or the end of the time closes the stream – the only
/// way to end a pending read. NOT around a statement that runs: closing does not stop it on every server.
func databaseTimed<T: Sendable>(_ seconds: Double, closing stream: ByteStream, _ body: @escaping @Sendable () async throws -> T) async throws -> T {
    try Task.checkCancellation()
    let late = OnceFlag()
    let timer = Task.detached {
        guard (try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))) != nil else { return }
        late.set()
        stream.close()
    }
    defer { timer.cancel() }
    do {
        return try await withTaskCancellationHandler { try await body() } onCancel: { stream.close() }
    } catch {
        if Task.isCancelled { throw CancellationError() }
        if late.isSet { throw DatabaseError(.timeout, "The server did not answer in time.") }
        throw error
    }
}

private final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.withLock { value = true } }
    var isSet: Bool { lock.withLock { value } }
}
