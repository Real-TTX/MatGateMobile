import Foundation

/// Splits what comes from the server into the results of a batch and holds the limits: an engine says what it reads, one after the other, and asks
/// `keepsRows` before it takes a row apart – a row that is not kept is read past.
struct ResultCollector {
    private let clock = ContinuousClock()
    private let started: ContinuousClock.Instant
    private var resultStarted: ContinuousClock.Instant
    private var batch = DbBatch()
    private var open: DbResult?
    private var bytes = 0
    private let rowLimit: Int

    /// `rowLimit`: `DatabaseLimits.objects` for the catalogue.
    init(rowLimit: Int = DatabaseLimits.rows) {
        self.rowLimit = rowLimit
        started = clock.now
        resultStarted = started
    }

    /// A result with these columns begins (and the one before ends). No columns: a statement without a result.
    mutating func begin(columns: [String]) {
        end()
        guard !columns.isEmpty else { return }
        guard batch.results.count < DatabaseLimits.results else { batch.truncated = true; return }
        resultStarted = clock.now
        let names = columns.prefix(DatabaseLimits.columns).map(DbText.cell)
        bytes += names.reduce(0) { $0 + MemoryLayout<String>.size + $1.utf8.count }
        open = DbResult(columns: names)
    }

    /// Whether the next row is wanted. The first of a result is, also when a long one before took the memory – but not without end.
    var keepsRows: Bool {
        guard let open else { return false }
        return open.rows.count < rowLimit && bytes < (open.rows.isEmpty ? 2 : 1) * DatabaseLimits.batchBytes
    }

    /// A row; cut to the limits and to the columns (a missing value is NULL). One too many only marks the result as cut.
    mutating func row(_ cells: [String?]) {
        guard keepsRows else { return skippedRow() }
        guard var result = open else { return }
        open = nil // the array stays the only reference: no copy per row
        var row: [String?] = []
        row.reserveCapacity(result.columns.count)
        for index in result.columns.indices {
            let text = index < cells.count ? cells[index].map(DbText.cell) : nil
            bytes += MemoryLayout<String?>.size + (text?.utf8.count ?? 0)
            row.append(text)
        }
        result.rows.append(row)
        open = result
    }

    /// A row that was read past because `keepsRows` said no.
    mutating func skippedRow() { open?.truncated = true }

    /// Rows a statement changed (not the rows a query gave).
    mutating func changed(_ rows: Int) {
        guard rows >= 0 else { return }
        let (sum, overflow) = (batch.affected ?? 0).addingReportingOverflow(rows)
        batch.affected = overflow ? .max : sum
    }

    mutating func message(_ text: String, kind: DbMessage.Kind = .info) {
        guard batch.messages.count < DatabaseLimits.messages else { return }
        batch.messages.append(DbMessage(DbText.cell(text), kind: kind))
    }

    /// The open result is complete.
    mutating func end() {
        guard var result = open else { return }
        open = nil
        result.elapsedMs = Self.milliseconds(clock.now - resultStarted)
        batch.results.append(result)
    }

    /// Everything, once the server said that nothing more comes.
    mutating func finish() -> DbBatch {
        end()
        batch.elapsedMs = Self.milliseconds(clock.now - started)
        return batch
    }

    static func milliseconds(_ duration: Duration) -> Int {
        Int(clamping: duration.components.seconds * 1000 + duration.components.attoseconds / 1_000_000_000_000_000)
    }
}
