import Foundation

/// PostgreSQL's texts of values as the browser shows them (docs/MATGATE.md › 17 › PostgreSQL).
enum PostgresValues {
    private static let bool: UInt32 = 16, bytea: UInt32 = 17, float4: UInt32 = 700, float8: UInt32 = 701
    private static let timestamp: UInt32 = 1114, timestamptz: UInt32 = 1184

    /// `bytes`: the first `DatabaseLimits.cellBytes` bytes of a value of `count` bytes; `binary`: not text but the type's binary form (only a binary cursor
    /// gives that).
    static func text(type: UInt32, binary: Bool, _ bytes: [UInt8], count: Int) -> String {
        if binary { return DbText.binary(bytes, count: count) }
        if type == bytea { return byteaText(bytes, count: count) }
        let text = DbText.cell(utf8: bytes, more: count > bytes.count)
        switch type {
        case bool: return text == "t" ? DbText.bool(true) : text == "f" ? DbText.bool(false) : text
        case float4: return Float(text).map(DbText.number) ?? text
        case float8: return Double(text).map(DbText.number) ?? text
        case timestamp: return withoutMidnight(text)
        case timestamptz: return withFullOffset(text)
        default: return text
        }
    }

    /// As the gateway: at midnight only the date.
    private static func withoutMidnight(_ text: String) -> String { text.hasSuffix(" 00:00:00") ? String(text.dropLast(9)) : text }

    /// "+01" becomes "+01:00", as `DbText.dateTime` writes an offset.
    private static func withFullOffset(_ text: String) -> String {
        guard let sign = text.lastIndex(where: { $0 == "+" || $0 == "-" }), text[..<sign].contains(":") else { return text }
        let offset = text[sign...]
        guard let end = offset.dropFirst().firstIndex(where: { !$0.isASCII || !$0.isNumber }) ?? Optional(offset.endIndex),
              text.distance(from: sign, to: end) == 3, end == text.endIndex || text[end] == " " else { return text }
        return text[..<end] + ":00" + text[end...]
    }

    /// `bytea_output`: "\x…" (hex) or "escape", where a backslash is always doubled – the two cannot be mistaken for each other.
    private static func byteaText(_ bytes: [UInt8], count: Int) -> String {
        if bytes.starts(with: [0x5C, 0x78]) { // \x
            var value: [UInt8] = []
            var index = 2
            while index + 1 < bytes.count, value.count < DatabaseLimits.binary, let high = digit(bytes[index]), let low = digit(bytes[index + 1]) {
                value.append(high << 4 | low)
                index += 2
            }
            return DbText.binary(value, count: (count - 2) / 2)
        }
        var value: [UInt8] = []
        var index = 0
        while index < bytes.count, value.count <= DatabaseLimits.binary {
            if bytes[index] != 0x5C { value.append(bytes[index]); index += 1; continue }
            if index + 1 < bytes.count, bytes[index + 1] == 0x5C { value.append(0x5C); index += 2; continue }
            guard index + 3 < bytes.count else { break }
            let octal = bytes[index + 1...index + 3].reduce(0) { $0 << 3 | Int($1 & 7) }
            value.append(UInt8(truncatingIfNeeded: octal))
            index += 4
        }
        return DbText.binary(value, count: value.count)
    }

    private static func digit(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x30...0x39: return byte - 0x30
        case 0x61...0x66: return byte - 0x57
        case 0x41...0x46: return byte - 0x37
        default: return nil
        }
    }
}
