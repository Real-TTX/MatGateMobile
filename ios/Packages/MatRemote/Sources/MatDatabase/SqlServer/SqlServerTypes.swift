import Foundation

/// A column's type as the server describes it (MS-TDS 2.2.5.4–2.2.5.6), and its values as text the way the gateway writes them.
struct SqlServerType {
    /// How a value's length stands before it.
    enum Layout: Equatable { case fixed(Int), byte, short, parts, long, variant }

    var token: UInt8
    var layout: Layout
    var scale = 0
    var codePage = SqlServerCodePage.windows(1252)

    private static let fixed: [UInt8: Int] = [0x1F: 0, 0x30: 1, 0x32: 1, 0x34: 2, 0x38: 4, 0x3A: 4, 0x3B: 4, 0x3C: 8, 0x3D: 8, 0x3E: 8, 0x7A: 4, 0x7F: 8]

    static func read(_ reader: SqlServerReader) async throws -> SqlServerType {
        let token = try await reader.nextU8()
        if let length = fixed[token] { return SqlServerType(token: token, layout: .fixed(length)) }
        var type = SqlServerType(token: token, layout: .byte)
        switch token {
        case 0x28: break // date
        case 0x24, 0x26, 0x68, 0x6D, 0x6E, 0x6F, 0x25, 0x27, 0x2D, 0x2F: // the ones with a length, and the old char and binary
            try await reader.skip(1)
        case 0x29, 0x2A, 0x2B: // time, datetime2, datetimeoffset
            type.scale = Int(try await reader.nextU8())
            guard type.scale <= 7 else { throw SqlServerReader.broken }
        case 0x37, 0x3F, 0x6A, 0x6C: // decimal, numeric: length, precision, scale
            try await reader.need(3)
            _ = reader.u16()
            type.scale = Int(reader.u8())
            guard type.scale <= 38 else { throw SqlServerReader.broken }
        case 0xA5, 0xAD, 0xA7, 0xAF, 0xE7, 0xEF: // (var)binary, (var)char, n(var)char
            type.layout = try await reader.nextU16() == 0xFFFF ? .parts : .short
            if token != 0xA5 && token != 0xAD { type.codePage = SqlServerCodePage(collation: try await reader.next(5)) }
        case 0xF1: // xml, with the names of its schema
            type.layout = .parts
            if try await reader.nextU8() != 0 {
                for _ in 0..<2 { try await reader.skip(Int(reader.nextU8()) * 2) }
                try await reader.skip(reader.nextU16() * 2)
            }
        case 0xF0: // geometry, geography, hierarchyid and .NET types: length, three names and the assembly's
            type.layout = .parts
            try await reader.skip(2)
            for _ in 0..<3 { try await reader.skip(Int(reader.nextU8()) * 2) }
            try await reader.skip(reader.nextU16() * 2)
        case 0x22, 0x23, 0x63: // image, text, ntext
            type.layout = .long
            try await reader.skip(4)
            if token != 0x22 { type.codePage = SqlServerCodePage(collation: try await reader.next(5)) }
        case 0x62:
            type.layout = .variant
            try await reader.skip(4)
        default:
            throw DatabaseError(.unsupported, "A column has a type this app does not know (0x\(String(token, radix: 16))).")
        }
        return type
    }

    /// The table's name behind the type of a text, ntext and image column.
    var hasTableName: Bool { layout == .long }

    private var isUTF16: Bool { [0xE7, 0xEF, 0xF1, 0x63].contains(token) }
    private var isBinary: Bool { [0xA5, 0xAD, 0x25, 0x2D, 0xF0, 0x22].contains(token) }

    /// The bytes of a value worth keeping; two more for the byte order mark of an xml.
    private var keptBytes: Int { isBinary ? DatabaseLimits.binary : isUTF16 ? 2 * (DatabaseLimits.cell + 2) : DatabaseLimits.cellBytes }

    /// The next value; nil is NULL. Without `keep` it is only read past.
    func value(_ reader: SqlServerReader, keep: Bool = true) async throws -> String? {
        let kept = keep ? keptBytes : 0
        switch layout {
        case .fixed(let length):
            if token == 0x1F { return nil }
            return try text(await reader.next(length), count: length, keep)
        case .byte:
            let length = Int(try await reader.nextU8())
            if length == 0 && ![0x25, 0x27, 0x2D, 0x2F].contains(token) { return nil }
            if length == 0xFF && [0x25, 0x27, 0x2D, 0x2F].contains(token) { return nil }
            return try text(await reader.next(length), count: length, keep)
        case .short:
            let length = try await reader.nextU16()
            if length == 0xFFFF { return nil }
            return try text(await reader.next(length, keep: kept), count: length, keep)
        case .long:
            let pointer = Int(try await reader.nextU8())
            if pointer == 0 { return nil }
            try await reader.skip(pointer + 8)
            let length = Int(try await reader.nextU32())
            if length > Int(Int32.max) { throw SqlServerReader.tooLarge }
            return try text(await reader.next(length, keep: kept), count: length, keep)
        case .parts:
            try await reader.need(8)
            if reader.u64() == .max { return nil }
            var bytes: [UInt8] = [], count = 0
            while true {
                let part = Int(try await reader.nextU32())
                if part == 0 { break }
                bytes += try await reader.next(part, keep: kept - bytes.count)
                count += part // at most 2^63 in 2^31 parts: nobody lives to see it
            }
            return try text(bytes, count: count, keep)
        case .variant:
            let length = Int(try await reader.nextU32())
            if length == 0 { return nil }
            guard length <= 8200 else { throw SqlServerReader.tooLarge } // the type ends at 8016
            let bytes = try await reader.next(length)
            return keep ? try Self.variant(bytes) : ""
        }
    }

    /// A `sql_variant`: its own type, how many bytes of properties, these, the value.
    static func variant(_ bytes: [UInt8]) throws -> String {
        guard bytes.count >= 2, bytes.count >= 2 + Int(bytes[1]) else { throw SqlServerReader.broken }
        let properties = Array(bytes[2..<(2 + Int(bytes[1]))]), value = Array(bytes[(2 + properties.count)...])
        var type = SqlServerType(token: bytes[0], layout: .variant)
        switch bytes[0] {
        case 0x29, 0x2A, 0x2B:
            guard let scale = properties.first, scale <= 7 else { throw SqlServerReader.broken }
            type.scale = Int(scale)
        case 0x37, 0x3F, 0x6A, 0x6C:
            guard properties.count >= 2, properties[1] <= 38 else { throw SqlServerReader.broken }
            type.scale = Int(properties[1])
        case 0xA7, 0xAF, 0xE7, 0xEF:
            guard properties.count >= 5 else { throw SqlServerReader.broken }
            type.codePage = SqlServerCodePage(collation: Array(properties.prefix(5)))
        default: break
        }
        return try type.text(Array(value.prefix(type.keptBytes)), count: value.count, true)
    }

    /// `bytes` is the value or, of a text and binary data, its beginning; `count` its whole length.
    func text(_ bytes: [UInt8], count: Int, _ keep: Bool = true) throws -> String {
        if !keep { return "" }
        if isBinary { return DbText.binary(bytes, count: count) }
        let more = count > bytes.count
        if isUTF16 {
            var units = bytes.utf16Units[...]
            if token == 0xF1, units.first == 0xFEFF { units = units.dropFirst() }
            return DbText.cell(utf16: units, more: more)
        }
        switch token {
        case 0xA7, 0xAF, 0x23, 0x27, 0x2F:
            let text = DbText.cell(codePage.text(bytes))
            return more && !text.hasSuffix("…") ? text + "…" : text
        case 0x30, 0x32, 0x34, 0x38, 0x7F, 0x26, 0x68: return try integer(bytes)
        case 0x3B, 0x3E, 0x6D:
            if bytes.count == 4 { return DbText.number(Float(bitPattern: UInt32(bytes.littleEndian))) }
            guard bytes.count == 8 else { throw SqlServerReader.broken }
            return DbText.number(Double(bitPattern: bytes.littleEndian))
        case 0x3C, 0x7A, 0x6E: return try money(bytes)
        case 0x37, 0x3F, 0x6A, 0x6C:
            guard (2...17).contains(bytes.count) else { throw SqlServerReader.broken }
            return Self.decimal(Array(bytes[1...]), scale: scale, negative: bytes[0] == 0)
        case 0x24: return try guid(bytes)
        case 0x3A, 0x3D, 0x6F: return try oldDate(bytes)
        case 0x28:
            guard bytes.count == 3 else { throw SqlServerReader.broken }
            return try Self.dateTime(days: Int(bytes.littleEndian), ticks: 0)
        case 0x29: return DbText.timeSpan(ticks: try time(bytes[...]))
        case 0x2A:
            guard bytes.count >= 6 else { throw SqlServerReader.broken }
            return try Self.dateTime(days: Int(Array(bytes.suffix(3)).littleEndian), ticks: time(bytes.dropLast(3)))
        case 0x2B:
            guard bytes.count >= 8 else { throw SqlServerReader.broken }
            let offset = Int(Int16(truncatingIfNeeded: Int(Array(bytes.suffix(2)).littleEndian)))
            guard abs(offset) <= 14 * 60 else { throw SqlServerReader.broken }
            // The wire has the time in UTC; shown is the one of the clock there.
            let ticks = try time(bytes.dropLast(5)) + Int64(offset) * 60 * DbText.ticksPerSecond
            let day = ticks < 0 ? -1 : ticks >= DbText.ticksPerDay ? 1 : 0
            return try Self.dateTime(days: Int(Array(bytes.dropLast(2).suffix(3)).littleEndian) + day, ticks: ticks - Int64(day) * DbText.ticksPerDay,
                                     offsetMinutes: offset)
        default: throw SqlServerReader.broken
        }
    }

    private func integer(_ bytes: [UInt8]) throws -> String {
        if token == 0x32 || token == 0x68 {
            guard bytes.count == 1 else { throw SqlServerReader.broken }
            return DbText.bool(bytes[0] != 0)
        }
        let bits = bytes.littleEndian
        switch bytes.count {
        case 1: return String(bits) // tinyint has no sign
        case 2: return String(Int16(truncatingIfNeeded: bits))
        case 4: return String(Int32(truncatingIfNeeded: bits))
        case 8: return String(Int64(bitPattern: bits))
        default: throw SqlServerReader.broken
        }
    }

    /// Ten-thousandths; the eight bytes begin with the higher half.
    private func money(_ bytes: [UInt8]) throws -> String {
        let value: Int64
        switch bytes.count {
        case 4: value = Int64(Int32(truncatingIfNeeded: bytes.littleEndian))
        case 8: value = Int64(bitPattern: bytes.littleEndian << 32 | bytes.littleEndian >> 32)
        default: throw SqlServerReader.broken
        }
        return (value < 0 ? "-" : "") + String(value.magnitude / 10_000) + "." + DbText.pad(Int(value.magnitude % 10_000), 4)
    }

    /// A whole number of up to 16 bytes with the point `scale` places from the right.
    static func decimal(_ bytes: [UInt8], scale: Int, negative: Bool) -> String {
        var limbs = stride(from: 0, to: bytes.count, by: 4).map { Array(bytes[$0..<min($0 + 4, bytes.count)]).littleEndian }
        var digits = ""
        while limbs.contains(where: { $0 != 0 }) {
            var rest: UInt64 = 0
            for index in limbs.indices.reversed() {
                let part = rest << 32 | limbs[index]
                limbs[index] = part / 1_000_000_000
                rest = part % 1_000_000_000
            }
            digits = DbText.pad(Int(rest), 9) + digits
        }
        digits = String(digits.drop { $0 == "0" })
        digits = String(repeating: "0", count: max(0, scale + 1 - digits.count)) + digits
        return (negative ? "-" : "") + digits.dropLast(scale) + (scale > 0 ? "." + digits.suffix(scale) : "")
    }

    /// The first three groups are little endian.
    private func guid(_ bytes: [UInt8]) throws -> String {
        guard bytes.count == 16 else { throw SqlServerReader.broken }
        let order = [3, 2, 1, 0, 5, 4, 7, 6, 8, 9, 10, 11, 12, 13, 14, 15].map { bytes[$0] }
        let hex = DbText.hex(order).lowercased()
        var text = "", start = hex.startIndex
        for length in [8, 4, 4, 4, 12] {
            let end = hex.index(start, offsetBy: length)
            text += (text.isEmpty ? "" : "-") + hex[start..<end]
            start = end
        }
        return text
    }

    /// Days since the year 1 of 1 January 1900.
    private static let days1900 = 693_595

    /// `smalldatetime` (days, minutes) and `datetime` (days, 300ths of a second – as .NET rounds them to milliseconds).
    private func oldDate(_ bytes: [UInt8]) throws -> String {
        let bits = bytes.littleEndian
        switch bytes.count {
        case 4:
            let minutes = Int64(bits >> 16)
            guard minutes < 24 * 60 else { throw SqlServerReader.broken }
            return try Self.dateTime(days: Self.days1900 + Int(bits & 0xFFFF), ticks: minutes * 60 * DbText.ticksPerSecond)
        case 8:
            let parts = Int64(bits >> 32)
            guard parts < 24 * 3600 * 300 else { throw SqlServerReader.broken }
            return try Self.dateTime(days: Self.days1900 + Int(Int32(truncatingIfNeeded: bits)), ticks: (parts * 10 + 1) / 3 * (DbText.ticksPerSecond / 1000))
        default: throw SqlServerReader.broken
        }
    }

    /// A time of day in 100 ns; on the wire it counts in the type's own steps.
    private func time(_ bytes: ArraySlice<UInt8>) throws -> Int64 {
        guard (3...5).contains(bytes.count) else { throw SqlServerReader.broken }
        var ticks = Int64(Array(bytes).littleEndian)
        for _ in scale..<7 {
            ticks *= 10
            guard ticks < DbText.ticksPerDay else { throw SqlServerReader.broken }
        }
        guard ticks < DbText.ticksPerDay else { throw SqlServerReader.broken }
        return ticks
    }

    /// `days` since 1 January of the year 1.
    static func dateTime(days: Int, ticks: Int64, offsetMinutes: Int? = nil) throws -> String {
        guard (0...3_652_058).contains(days) else { throw SqlServerReader.broken }
        // Counted from 1 March of the year 0, so that the leap day is a year's last.
        let shifted = days + 306
        let era = shifted / 146_097, inEra = shifted % 146_097
        let year = (inEra - inEra / 1460 + inEra / 36_524 - inEra / 146_096) / 365
        let dayOfYear = inEra - (365 * year + year / 4 - year / 100)
        let month = (5 * dayOfYear + 2) / 153
        return DbText.dateTime(year: year + era * 400 + (month >= 10 ? 1 : 0), month: month < 10 ? month + 3 : month - 9,
                               day: dayOfYear - (153 * month + 2) / 5 + 1, ticks: ticks, offsetMinutes: offsetMinutes)
    }
}
