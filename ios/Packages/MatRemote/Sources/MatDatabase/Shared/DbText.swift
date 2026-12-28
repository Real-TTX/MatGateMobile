import Foundation

/// Values as the browser shows them, letter for letter as `DatabaseGateway.Text` in C#: dates as ISO, numbers without a country's habits, binary data as
/// hex, long ones cut with "…".
enum DbText {
    /// A text, cut after `DatabaseLimits.cell` UTF-16 units (C#'s length) – never inside a character's pair.
    static func cell(_ text: String) -> String {
        guard text.utf8.count > DatabaseLimits.cell else { return text }
        let units = text.utf16
        guard let end = units.index(units.startIndex, offsetBy: DatabaseLimits.cell, limitedBy: units.endIndex), end != units.endIndex else { return text }
        let cut = end.samePosition(in: text.unicodeScalars) ?? units.index(before: end)
        return String(text.unicodeScalars[..<cut]) + "…"
    }

    /// Of a value on the wire; `more`: only its first `DatabaseLimits.cellBytes` bytes were kept. What is no UTF-8 becomes U+FFFD.
    static func cell(utf8 bytes: some Collection<UInt8>, more: Bool = false) -> String {
        marked(cell(String(decoding: bytes, as: UTF8.self)), more)
    }

    /// SQL Server's texts; `more`: only the first `DatabaseLimits.cell` + 1 units were kept.
    static func cell(utf16 units: some Collection<UInt16>, more: Bool = false) -> String {
        marked(cell(String(decoding: units, as: UTF16.self)), more)
    }

    private static func marked(_ text: String, _ more: Bool) -> String { more && !text.hasSuffix("…") ? text + "…" : text }

    /// Binary data: "0x" and the first 64 bytes; `count` is the length of the whole value.
    static func binary(_ bytes: some Collection<UInt8>, count: Int) -> String {
        "0x" + hex(Array(bytes.prefix(DatabaseLimits.binary))) + (count > DatabaseLimits.binary ? "…" : "")
    }

    static func hex(_ bytes: [UInt8]) -> String {
        let digits = Array("0123456789ABCDEF".utf8)
        var text: [UInt8] = []
        text.reserveCapacity(bytes.count * 2)
        for byte in bytes { text.append(digits[Int(byte >> 4)]); text.append(digits[Int(byte & 15)]) }
        return String(decoding: text, as: UTF8.self)
    }

    static func bool(_ value: Bool) -> String { value ? "true" : "false" }

    /// Units of 100 ns, as .NET counts time.
    static let ticksPerSecond: Int64 = 10_000_000
    static let ticksPerDay: Int64 = 86_400 * ticksPerSecond

    /// A date and a time of day (`ticks` since midnight): at midnight only the date, as the gateway. With an offset (`datetimeoffset`) always both.
    static func dateTime(year: Int, month: Int, day: Int, ticks: Int64 = 0, offsetMinutes: Int? = nil) -> String {
        let date = pad(year, 4) + "-" + pad(month, 2) + "-" + pad(day, 2)
        if ticks == 0 && offsetMinutes == nil { return date }
        var text = date + " " + clock(ticks)
        let fraction = Int(ticks % ticksPerSecond)
        if fraction > 0 {
            var digits = pad(fraction, 7)
            while digits.hasSuffix("0") { digits.removeLast() }
            text += "." + digits
        }
        if let offset = offsetMinutes {
            text += (offset < 0 ? "-" : "+") + pad(abs(offset) / 60, 2) + ":" + pad(abs(offset) % 60, 2)
        }
        return text
    }

    /// A time or a span, as .NET's TimeSpan: "10:30:00", "-1.02:00:00.5000000".
    static func timeSpan(ticks: Int64) -> String {
        let all = Int64(clamping: ticks.magnitude)
        let (days, rest) = (all / ticksPerDay, all % ticksPerDay)
        let fraction = Int(rest % ticksPerSecond)
        return (ticks < 0 ? "-" : "") + (days > 0 ? "\(days)." : "") + clock(rest) + (fraction > 0 ? "." + pad(fraction, 7) : "")
    }

    private static func clock(_ ticks: Int64) -> String {
        let seconds = Int(ticks / ticksPerSecond)
        return pad(seconds / 3600, 2) + ":" + pad(seconds / 60 % 60, 2) + ":" + pad(seconds % 60, 2)
    }

    static func pad(_ number: Int, _ width: Int) -> String {
        let digits = String(number.magnitude)
        return (number < 0 ? "-" : "") + String(repeating: "0", count: max(0, width - digits.count)) + digits
    }

    /// The shortest text that reads back as the same number, as .NET writes it: "0.1", "1E+20", "1.5E-07".
    static func number(_ value: Double) -> String { number("\(value)", plainDigits: 17) }
    static func number(_ value: Float) -> String { number("\(value)", plainDigits: 9) }

    /// Swift's shortest digits in the layout of .NET 10 (compared with it): scientific beyond `plainDigits` places before the point or four zeros after it.
    private static func number(_ swift: String, plainDigits: Int) -> String {
        switch swift {
        case "nan", "-nan": return "NaN"
        case "inf": return "Infinity"
        case "-inf": return "-Infinity"
        default: break
        }
        let sign = swift.hasPrefix("-") ? "-" : ""
        let parts = swift.dropFirst(sign.count).split(separator: "e", maxSplits: 1)
        let mantissa = (parts.first ?? "0").split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        let whole = mantissa.first.map(String.init) ?? "0"
        var digits = whole + (mantissa.count > 1 ? String(mantissa[1]) : "")
        // The value is 0.digits × 10^point.
        var point = whole.count + (parts.count > 1 ? Int(parts[1]) ?? 0 : 0)
        while digits.hasPrefix("0") { digits.removeFirst(); point -= 1 }
        while digits.hasSuffix("0") { digits.removeLast() }
        if digits.isEmpty { return sign + "0" }

        if point > plainDigits || point < -3 {
            let exponent = point - 1
            let rest = digits.dropFirst()
            return sign + digits.prefix(1) + (rest.isEmpty ? "" : "." + rest) + "E" + (exponent < 0 ? "-" : "+") + pad(abs(exponent), 2)
        }
        if point <= 0 { return sign + "0." + String(repeating: "0", count: -point) + digits }
        if digits.count <= point { return sign + digits + String(repeating: "0", count: point - digits.count) }
        return sign + digits.prefix(point) + "." + digits.dropFirst(point)
    }
}
