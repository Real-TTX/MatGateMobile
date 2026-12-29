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
            try await databaseStoppable(seconds: 0.1, stop: { log.stop(); return false }, abort: { log.abort() }) {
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
            try await databaseStoppable(stop: { log.stop(); return false }, abort: { log.abort() }) {
                while log.count == 0 { await Task.detached { try? await Task.sleep(nanoseconds: 5_000_000) }.value }
                return 1
            }
        }
        try await Task.sleep(nanoseconds: 50_000_000)
        task.cancel()
        let error = await databaseError { _ = try await task.value }
        XCTAssertEqual(error?.kind, .cancelled)
        XCTAssertEqual(error?.reason, .stopUnconfirmed, "it may have been carried out")
        XCTAssertFalse(log.isAborted)
    }

    /// Stopped is what the server says is stopped.
    func testOnlyWhatTheServerConfirmsCountsAsStopped() async {
        struct Case { var word: Bool, end: DatabaseError?, reason: DatabaseError.Reason? }
        let refused = DatabaseError(.statement, "", code: "57014"), gone = DatabaseError(.network, "closed")
        for one in [Case(word: false, end: refused, reason: nil), Case(word: true, end: gone, reason: nil), Case(word: false, end: gone, reason: .stopUnconfirmed),
                    Case(word: true, end: nil, reason: .stopUnconfirmed)] {
            let log = Log()
            let error = await databaseError {
                try await databaseStoppable(seconds: 0.05, stop: {
                    log.stop()
                    try? await Task.sleep(nanoseconds: 100_000_000) // its answer comes after the statement's end
                    return one.word
                }, abort: { log.abort() }) {
                    while log.count == 0 { try await Task.sleep(nanoseconds: 5_000_000) }
                    if let end = one.end { throw end }
                }
            }
            XCTAssertEqual(error?.kind, .timeout)
            XCTAssertEqual(error?.reason, one.reason)
        }
    }

    func testWhatEndsInTimeIsLeftAlone() async throws {
        let log = Log()
        let value = try await databaseStoppable(seconds: 0.05, stop: { log.stop(); return false }, abort: { log.abort() }) { 7 }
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
