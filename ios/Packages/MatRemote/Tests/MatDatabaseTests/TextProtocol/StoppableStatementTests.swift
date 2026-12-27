import XCTest
@testable import MatDatabase

final class StoppableStatementTests: XCTestCase {
    private final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var stops = 0, aborted = false
        func stop() { lock.withLock { stops += 1 } }
        func abort() { lock.withLock { aborted = true } }
        var isAborted: Bool { lock.withLock { aborted } }
        var count: Int { lock.withLock { stops } }
    }

    func testAServerThatDoesNotAnswerIsToldAgainAndLeft() async throws {
        let log = Log()
        let began = ContinuousClock.now
        let error = await databaseError {
            try await databaseStoppable(seconds: 0.1, stop: { log.stop() }, abort: { log.abort() }) {
                while !log.isAborted { await Task.detached { try? await Task.sleep(nanoseconds: 10_000_000) }.value }
                throw DatabaseError(.network, "closed")
            }
        }
        XCTAssertEqual(error?.kind, .timeout)
        XCTAssertGreaterThan(log.count, 2)
        XCTAssertLessThan(ContinuousClock.now - began, .seconds(10))
    }

    func testAStatementThatEndsAsIfNothingHadBeenIsStoppedAllTheSame() async throws {
        let log = Log()
        let task = Task {
            try await databaseStoppable(stop: { log.stop() }, abort: { log.abort() }) {
                while log.count == 0 { await Task.detached { try? await Task.sleep(nanoseconds: 5_000_000) }.value }
                return 1
            }
        }
        try await Task.sleep(nanoseconds: 50_000_000)
        task.cancel()
        do { _ = try await task.value; XCTFail("a value") } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertFalse(log.isAborted)
    }

    func testWhatEndsInTimeIsLeftAlone() async throws {
        let log = Log()
        let value = try await databaseStoppable(seconds: 0.05, stop: { log.stop() }, abort: { log.abort() }) { 7 }
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(value, 7)
        XCTAssertEqual(log.count, 0)
    }

    func testLines() {
        XCTAssertEqual(DatabaseText.line(ofScalar: 0, in: "a"), 1)
        XCTAssertEqual(DatabaseText.line(ofScalar: 3, in: "a\r\nb"), 2)
        XCTAssertEqual(DatabaseText.line(ofScalar: 2, in: "a\rb"), 2)
        XCTAssertEqual(DatabaseText.line(ofScalar: 4, in: "\n\n\u{1F1E9}\u{1F1EA}x"), 3)
        XCTAssertEqual(DatabaseText.line(ofScalar: 9999, in: "a\n"), 2)
        XCTAssertEqual(DatabaseText.line(ofScalar: -5, in: "a\n"), 1)
    }
}
