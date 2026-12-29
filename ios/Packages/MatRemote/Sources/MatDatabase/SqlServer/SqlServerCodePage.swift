import Foundation

/// The characters of `char`, `varchar` and `text`: the column's collation says which code page its bytes are in (MS-TDS 2.2.5.1.2).
enum SqlServerCodePage: Equatable {
    case utf8
    case windows(Int)

    /// The five bytes of a collation: the language (20 bits), flags, version, and the number of a sort order of SQL Server's own.
    init(collation: [UInt8]) {
        let info = UInt32(truncatingIfNeeded: Array(collation.prefix(4)).littleEndian)
        if info & 0x0400_0000 != 0 { self = .utf8; return }
        let sort = collation.count > 4 ? Int(collation[4]) : 0
        self = .windows(sort != 0 ? Self.page(sortOrder: sort) : Self.page(language: Int(info & 0xFFFF)))
    }

    /// The sort orders of `sys.fn_helpcollations()`, plus the binary ones and the East Asian ones it no longer lists.
    static func page(sortOrder: Int) -> Int {
        switch sortOrder {
        case 30...34: return 437
        case 40...49, 55...61: return 850
        case 80...98: return 1250
        case 104...108: return 1251
        case 112...124: return 1253
        case 128...130: return 1254
        case 136...138: return 1255
        case 144...146: return 1256
        case 152...160: return 1257
        case 192, 193, 200: return 932
        case 194, 195, 201: return 949
        case 196, 197, 202: return 950
        case 198, 199, 203: return 936
        case 204...206: return 874
        default: return 1252
        }
    }

    static func page(language: Int) -> Int {
        switch language {
        case 0x041E: return 874
        case 0x0411: return 932
        case 0x0804, 0x1004: return 936
        case 0x0412: return 949
        case 0x0404, 0x0C04, 0x1404: return 950
        case 0x0405, 0x040E, 0x0415, 0x0418, 0x041A, 0x041B, 0x041C, 0x0424, 0x0442, 0x081A, 0x101A, 0x141A: return 1250
        case 0x0402, 0x0419, 0x0422, 0x0423, 0x042F, 0x043F, 0x0440, 0x0444, 0x0450, 0x046D, 0x0485, 0x0843, 0x082C, 0x0C1A, 0x1C1A, 0x201A: return 1251
        case 0x0408: return 1253
        case 0x041F, 0x042C, 0x0443: return 1254
        case 0x040D: return 1255
        case 0x0401, 0x0420, 0x0429, 0x0480, 0x048C: return 1256
        case 0x0425, 0x0426, 0x0427: return 1257
        case 0x042A: return 1258
        default: return 1252
        }
    }

    func text(_ bytes: [UInt8]) -> String {
        if bytes.allSatisfy({ $0 < 0x80 }) { return String(decoding: bytes, as: UTF8.self) }
        guard case .windows(let page) = self else { return String(decoding: bytes, as: UTF8.self) }
        return Self.isDoubleByte(page) ? Self.doubleByte(bytes, page) : Self.singleByte(bytes, page)
    }

    private static func isDoubleByte(_ page: Int) -> Bool { [932, 936, 949, 950].contains(page) }

    private static func decode(_ bytes: [UInt8], _ page: Int) -> String? {
        let encoding = CFStringConvertWindowsCodepageToEncoding(UInt32(page))
        guard encoding != kCFStringEncodingInvalidId else { return nil }
        return String(data: Data(bytes), encoding: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(encoding)))
    }

    private static let tables = Tables()

    /// Byte by byte through a table: the system's decoder refuses a whole text for one byte the page leaves open; that one is its own number, as in Windows.
    private static func singleByte(_ bytes: [UInt8], _ page: Int) -> String {
        let table = tables.table(page)
        var text = String.UnicodeScalarView()
        for byte in bytes { text.append(table[Int(byte)]) }
        return String(text)
    }

    private final class Tables: @unchecked Sendable {
        private let lock = NSLock()
        private var made: [Int: [Unicode.Scalar]] = [:]
        func table(_ page: Int) -> [Unicode.Scalar] {
            lock.withLock {
                if let table = made[page] { return table }
                var table = (0..<256).map { byte in
                    SqlServerCodePage.decode([UInt8(byte)], page)?.unicodeScalars.first ?? Unicode.Scalar(UInt8(byte))
                }
                for (byte, value) in SqlServerCodePage.corrections(page) { table[byte] = Unicode.Scalar(value) ?? table[byte] }
                made[page] = table
                return table
            }
        }
    }

    /// Where the system's tables are older than Windows' (letters of Urdu and Hebrew) or leave a byte open that Windows gives a place of private use:
    /// compared with SQL Server 2022, all 128 upper bytes of every code page.
    private static func corrections(_ page: Int) -> [(Int, UInt32)] {
        switch page {
        case 874: return (0xDB...0xDE).map { ($0, UInt32(0xF8C1 + $0 - 0xDB)) } + (0xFC...0xFF).map { ($0, UInt32(0xF8C5 + $0 - 0xFC)) }
        case 1253: return [(0xAA, 0xF8F9), (0xD2, 0xF8FA), (0xFF, 0xF8FB)]
        case 1255: return [(0xCA, 0x05BA), (0xFB, 0xF894), (0xFC, 0xF895), (0xFF, 0xF896)] + (0xD9...0xDF).map { ($0, UInt32(0xF88D + $0 - 0xD9)) }
        case 1256: return [(0x8A, 0x0679), (0x8F, 0x0688), (0x98, 0x06A9), (0x9A, 0x0691), (0x9F, 0x06BA), (0xAA, 0x06BE), (0xC0, 0x06C1), (0xFF, 0x06D2)]
        case 1257: return [(0xA1, 0xF8FC), (0xA5, 0xF8FD)]
        default: return []
        }
    }

    /// An East Asian page: a byte is a character of its own or the first of two. What is none becomes U+FFFD – also half a character where a value was
    /// cut, and the areas Windows keeps for characters of the user's own, which no other device can show.
    private static func doubleByte(_ bytes: [UInt8], _ page: Int) -> String {
        let table = pairs.table(page)
        var text = String.UnicodeScalarView(), index = 0
        while index < bytes.count {
            let byte = bytes[index]
            var value = byte < 0x80 ? UInt16(byte) : table[Pairs.index(byte, 0)]
            index += 1
            // As Windows: a second byte belongs to the first even when the two are no character; a plain one below 0x40 never does.
            if value == 0, byte >= 0x80, index < bytes.count, 0x40...0xFE ~= bytes[index] {
                value = table[Pairs.index(byte, bytes[index])]
                index += 1
            }
            text.append(value == 0 && byte != 0 ? "\u{FFFD}" : Unicode.Scalar(value) ?? "\u{FFFD}")
        }
        return String(text)
    }

    private static let pairs = Pairs()

    /// A page's characters by both bytes (the second 0: the first alone); 0 is none. Made once: the system's decoder knows no byte that is not in its own
    /// table, and that one lacks a few of Windows'.
    private final class Pairs: @unchecked Sendable {
        private let lock = NSLock()
        private var made: [Int: [UInt16]] = [:]

        static func index(_ first: UInt8, _ second: UInt8) -> Int { Int(first & 0x7F) << 8 | Int(second) }

        func table(_ page: Int) -> [UInt16] {
            lock.withLock {
                if let table = made[page] { return table }
                var table = [UInt16](repeating: 0, count: 0x8000)
                // The first scalar: behind some of 950 the system puts a mark of its own (U+F87F).
                func value(_ bytes: [UInt8]) -> UInt16 {
                    SqlServerCodePage.decode(bytes, page)?.unicodeScalars.first.flatMap { UInt16(exactly: $0.value) } ?? 0
                }
                for first in UInt8(0x80)...0xFF {
                    let one = value([first])
                    table[Self.index(first, 0)] = one
                    if one != 0 { continue }
                    for second in UInt8(0x40)...0xFE { table[Self.index(first, second)] = value([first, second]) }
                }
                for (place, value) in Self.corrections(page) { table[place & 0x7FFF] = value }
                made[page] = table
                return table
            }
        }

        /// What Windows has and the system's tables lack or have otherwise: held against SQL Server 2022, every pair of bytes. The other way round the
        /// system has a character for some pairs Windows leaves open; those stay.
        private static func corrections(_ page: Int) -> [(Int, UInt16)] {
            switch page {
            case 932: return [(0x8000, 0x0080), (0xA000, 0xF8F0), (0xFD00, 0xF8F1), (0xFE00, 0xF8F2), (0xFF00, 0xF8F3)]
            case 936: return [(0x8000, 0x20AC), (0xFF00, 0xF8F5)]
            case 949: return [(0x8000, 0x0080), (0xA2E6, 0x20AC), (0xA2E7, 0x00AE), (0xFF00, 0xF8F7)]
            case 950: return [(0x8000, 0x0080), (0xA1F3, 0x2299), (0xA3E1, 0x20AC), (0xFF00, 0xF8F8)]
            default: return []
            }
        }
    }
}
