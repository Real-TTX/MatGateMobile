import Foundation

/// MySQL's texts of values as the browser shows them (docs/MATGATE.md › 17 › MySQL and MariaDB).
enum MySQLValues {
    struct Column: Equatable {
        var name: String
        var type: UInt8
        /// 63: binary data.
        var charset: UInt16
        /// The width it is declared with.
        var length: UInt32
        var isUnsigned: Bool
    }

    /// `bytes`: the first `DatabaseLimits.cellBytes` bytes of a value of `count` bytes.
    static func text(_ column: Column, _ bytes: [UInt8], count: Int) -> String {
        switch column.type {
        case 16: // BIT: its bytes, the highest first
            return count <= 8 ? String(bytes.reduce(UInt64(0)) { $0 << 8 | UInt64($1) }) : DbText.binary(bytes, count: count)
        case 242, 255: // VECTOR, GEOMETRY
            return DbText.binary(bytes, count: count)
        case 15 where column.charset == 63, 249...254 where column.charset == 63: // the BLOBs, BINARY, VARBINARY
            return DbText.binary(bytes, count: count)
        default: break
        }
        let text = DbText.cell(utf8: bytes, more: count > bytes.count)
        switch column.type {
        case 1 where column.length == 1 && !column.isUnsigned: // tinyint(1) = bool; another number in it stays one
            return text == "1" ? DbText.bool(true) : text == "0" ? DbText.bool(false) : text
        case 4: return Float(text).map(DbText.number) ?? text
        case 5: return Double(text).map(DbText.number) ?? text
        case 7, 12, 17, 18: return dateTime(text)
        case 11, 19: return ticks(text).map(DbText.timeSpan) ?? text
        default: return text
        }
    }

    /// "2026-12-27 10:30:00.500000": no zeros behind the fraction, at midnight only the date.
    private static func dateTime(_ text: String) -> String {
        var text = text
        if text.contains(".") {
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
        }
        return text.hasSuffix(" 00:00:00") ? String(text.dropLast(9)) : text
    }

    /// "-838:59:59.000000" in units of 100 ns.
    private static func ticks(_ text: String) -> Int64? {
        let isNegative = text.hasPrefix("-")
        let parts = text.dropFirst(isNegative ? 1 : 0).split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 3, parts.allSatisfy({ $0.utf8.count <= 15 }), let hours = Int64(parts[0]), let minutes = Int64(parts[1]) else { return nil }
        let seconds = parts[2].split(separator: ".", maxSplits: 1)
        guard let whole = seconds.first.flatMap({ Int64($0) }), (0...9999).contains(hours), (0...59).contains(minutes), (0...59).contains(whole) else { return nil }
        var fraction: Int64 = 0
        if seconds.count == 2 {
            guard let digits = Int64(String(seconds[1].prefix(7)).padding(toLength: 7, withPad: "0", startingAt: 0)), digits >= 0 else { return nil }
            fraction = digits
        }
        let ticks = ((hours * 60 + minutes) * 60 + whole) * DbText.ticksPerSecond + fraction
        return isNegative ? -ticks : ticks
    }
}
