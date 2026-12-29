import XCTest
@testable import MatDatabase

final class ResultCollectorTests: XCTestCase {
    func testABatchIsSplitIntoItsResults() {
        var collector = ResultCollector()
        collector.changed(3)
        collector.begin(columns: ["a", "a"])
        collector.row(["1", nil])
        collector.begin(columns: [])
        collector.row(["lost"])
        collector.changed(2)
        collector.message("done", kind: .warning)
        collector.begin(columns: ["b"])
        let batch = collector.finish()
        XCTAssertEqual(batch.results.map(\.columns), [["a", "a"], ["b"]])
        XCTAssertEqual(batch.results.map(\.rows), [[["1", nil]], []])
        XCTAssertEqual(batch.affected, 5)
        XCTAssertEqual(batch.messages, [DbMessage("done", kind: .warning)])
        XCTAssertFalse(batch.truncated)
    }

    func testNothingChangedIsNotZero() {
        var collector = ResultCollector()
        XCTAssertNil(collector.finish().affected)
        collector.changed(-1)
        XCTAssertNil(collector.finish().affected)
        collector.changed(0)
        XCTAssertEqual(collector.finish().affected, 0)
        collector.changed(.max)
        collector.changed(.max)
        XCTAssertEqual(collector.finish().affected, .max)
    }

    func testRowsAreCutAtTheLimit() {
        var collector = ResultCollector()
        collector.begin(columns: ["n"])
        for n in 0..<1000 { XCTAssertTrue(collector.keepsRows); collector.row(["\(n)"]) }
        XCTAssertFalse(collector.keepsRows)
        var full = collector
        XCTAssertFalse(full.finish().results[0].truncated, "exactly the limit is everything")
        collector.row(["one more"])
        collector.begin(columns: ["next"])
        XCTAssertTrue(collector.keepsRows)
        let batch = collector.finish()
        XCTAssertEqual(batch.results[0].rows.count, 1000)
        XCTAssertTrue(batch.results[0].truncated)
        XCTAssertFalse(batch.results[1].truncated)
    }

    func testMoreResultsThanAreShown() {
        var collector = ResultCollector()
        for _ in 0..<25 { collector.begin(columns: ["n"]); collector.row(["1"]) }
        collector.changed(1)
        let batch = collector.finish()
        XCTAssertEqual(batch.results.count, 20)
        XCTAssertTrue(batch.results.allSatisfy { $0.rows.count == 1 && !$0.truncated })
        XCTAssertTrue(batch.truncated)
        XCTAssertEqual(batch.affected, 1, "what comes behind still counts")
    }

    func testARowHasAsManyValuesAsThereAreColumns() {
        var collector = ResultCollector()
        collector.begin(columns: ["a", "b"])
        collector.row(["1"])
        collector.row(["1", "2", "3"])
        XCTAssertEqual(collector.finish().results[0].rows, [["1", nil], ["1", "2"]])
        var wide = ResultCollector()
        wide.begin(columns: Array(repeating: "c", count: 5000))
        XCTAssertEqual(wide.finish().results[0].columns.count, 4096)
    }

    func testMemoryHasALimit() {
        var collector = ResultCollector()
        let cell = String(repeating: "x", count: 100_000)
        collector.begin(columns: Array(repeating: "c", count: 100))
        while collector.keepsRows { collector.row(Array(repeating: cell, count: 100)) }
        collector.skippedRow()
        collector.begin(columns: ["next"])
        collector.row(["1"])
        collector.row(["2"])
        let batch = collector.finish()
        XCTAssertLessThan(batch.results[0].rows.count, 90)
        XCTAssertGreaterThan(batch.results[0].rows.count, 70)
        XCTAssertEqual(batch.results[0].rows[0][0], String(repeating: "x", count: 4000) + "…")
        XCTAssertTrue(batch.results[0].truncated)
        XCTAssertEqual(batch.results[1].rows, [["1"]], "a result behind it still shows its first row")
        XCTAssertTrue(batch.results[1].truncated)
    }

    func testTheFirstRowsOfManyResultsHaveALimitToo() {
        var collector = ResultCollector()
        let cell = String(repeating: "x", count: 4000)
        for _ in 0..<20 {
            collector.begin(columns: Array(repeating: "c", count: 4096))
            if collector.keepsRows { collector.row(Array(repeating: cell, count: 4096)) } else { collector.skippedRow() }
        }
        let batch = collector.finish()
        XCTAssertEqual(batch.results.count, 20)
        XCTAssertLessThanOrEqual(batch.results.reduce(0) { $0 + $1.rows.count }, 5)
        XCTAssertTrue(batch.results[19].truncated)
    }

    func testMessagesHaveLimits() {
        var collector = ResultCollector()
        for _ in 0..<500 { collector.message(String(repeating: "m", count: 5000)) }
        let messages = collector.finish().messages
        XCTAssertEqual(messages.count, 100)
        XCTAssertEqual(messages[0].text.count, 4001)
    }
}
