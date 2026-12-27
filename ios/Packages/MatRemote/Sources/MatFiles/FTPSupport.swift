import Foundation
import MatRemoteCore

/// The connection is gone (closed, 421, no answer in time): a call that meets it with its first command opens a new one.
struct FTPDropped: Error {
    var message: String
}

/// One after another, in the order they came: the operations of an FTP connection. A cancelled one leaves the queue at once.
final class FTPTurn: @unchecked Sendable {
    private let lock = NSLock()
    private var taken = false
    private var waiting: [(id: UUID, continuation: CheckedContinuation<Void, Error>)] = []

    func take() async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let now = lock.withLock { () -> Result<Void, Error>? in
                    if Task.isCancelled { return .failure(CancellationError()) }
                    if !taken { taken = true; return .success(()) }
                    waiting.append((id, continuation))
                    return nil
                }
                if let now { continuation.resume(with: now) }
            }
        } onCancel: {
            let left = lock.withLock { () -> CheckedContinuation<Void, Error>? in
                guard let index = waiting.firstIndex(where: { $0.id == id }) else { return nil }
                return waiting.remove(at: index).continuation
            }
            left?.resume(throwing: CancellationError())
        }
    }

    func give() {
        let next = lock.withLock { () -> CheckedContinuation<Void, Error>? in
            if waiting.isEmpty { taken = false; return nil }
            return waiting.removeFirst().continuation
        }
        next?.resume()
    }
}

final class FTPFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.withLock { value = true } }
    var isSet: Bool { lock.withLock { value } }
}

/// A result that comes once, before or after somebody waits for it.
private final class FTPResult<T: Sendable>: @unchecked Sendable {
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
/// `late` gets a result nobody waits for any more.
func ftpRace<T: Sendable>(late: @escaping @Sendable (T) -> Void = { _ in }, _ body: @escaping @Sendable () async throws -> T) async throws -> T {
    let result = FTPResult<T>()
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

/// One read or write of `stream` with a time limit; a cancelled task or the end of the time closes the stream – the only way to end a pending read.
func ftpTimed<T: Sendable>(_ seconds: Double, closing stream: ByteStream, _ body: @escaping @Sendable () async throws -> T) async throws -> T {
    try Task.checkCancellation()
    let late = FTPFlag()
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
        if late.isSet { throw FTPDropped(message: "The server did not answer in time.") }
        throw error
    }
}
