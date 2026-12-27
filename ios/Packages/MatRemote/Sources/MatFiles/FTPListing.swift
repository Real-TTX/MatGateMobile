import Foundation

/// The entries of a folder as an FTP server lists them: MLSD's facts (RFC 3659), "ls -l" of the Unix servers, the DOS listing of Windows' IIS.
/// Read as bytes: a name is what follows the date and one space – also with spaces in front –, in UTF-8 or, when it is none, in Latin-1.
/// The times of LIST have no time zone and are taken as UTC (MLSD's are UTC).
enum FTPListing {
    struct Entry: Equatable {
        var name: String
        /// The name came in Latin-1: it goes back to the server in Latin-1.
        var isLatin1 = false
        var isFolder = false
        var isLink = false
        var size: Int64?
        var modified: Date?
    }

    /// A name or line of the server.
    static func decode(_ bytes: some Collection<UInt8>) -> (text: String, isLatin1: Bool) {
        if let text = String(validatingUTF8: bytes.map { CChar(bitPattern: $0) } + [0]), text.utf8.count == bytes.count { return (text, false) }
        return (String(String.UnicodeScalarView(bytes.map { Unicode.Scalar($0) })), true)
    }

    /// The lines of a listing, without their ends and empty ones.
    static func lines(_ data: [UInt8]) -> [ArraySlice<UInt8>] {
        data.split(separator: 0x0A).map { $0.last == 0x0D ? $0.dropLast() : $0 }.filter { !$0.isEmpty }
    }

    // MARK: MLSD and MLST

    /// "type=file;size=12;modify=20261226101500; the name"; nil for the folder itself, its parent and what is no such line.
    static func facts(_ line: ArraySlice<UInt8>, keepSelf: Bool = false) -> Entry? {
        guard let space = line.firstIndex(of: 0x20), line[..<space].contains(UInt8(ascii: "=")) || space == line.startIndex else { return nil }
        let (name, latin1) = decode(line[(space + 1)...])
        var entry = Entry(name: name, isLatin1: latin1)
        for fact in decode(line[..<space]).text.split(separator: ";") {
            guard let equal = fact.firstIndex(of: "=") else { continue }
            let value = fact[fact.index(after: equal)...]
            switch fact[..<equal].lowercased() {
            case "type":
                let type = value.lowercased()
                switch type {
                case "dir": entry.isFolder = true
                case "cdir", "pdir":
                    if !keepSelf { return nil }
                    entry.isFolder = true
                // "OS.unix=slink:/target" (RFC 3659), "OS.unix=symlink" (ProFTPD)
                case _ where type.hasPrefix("os.unix=slink") || type.hasPrefix("os.unix=symlink"): entry.isLink = true
                default: break
                }
            case "size": entry.size = Int64(value)
            case "modify": entry.modified = moment(value)
            default: break
            }
        }
        if entry.isFolder || entry.isLink { entry.size = nil }
        return entry
    }

    /// "20261226101500", also with ".123" – MLSD's and MDTM's time, UTC.
    static func moment(_ text: some StringProtocol) -> Date? {
        let digits = text.prefix { $0.isASCII && $0.isNumber }.compactMap(\.wholeNumberValue)
        guard digits.count == 14 else { return nil }
        func number(_ from: Int, _ count: Int) -> Int { digits[from..<(from + count)].reduce(0) { $0 * 10 + $1 } }
        return date(number(0, 4), number(4, 2), number(6, 2), number(8, 2), number(10, 2), number(12, 2))
    }

    // MARK: LIST

    /// The entries of LIST; nil when there were lines and none could be read (a listing of another kind). `now` decides the year of "Dec 26 12:00".
    static func list(_ data: [UInt8], now: Date = Date()) -> [Entry]? {
        var entries: [Entry] = []
        var strange = false
        for line in lines(data) {
            if let entry = unix(line, now: now) ?? dos(line) {
                entries.append(entry)
            } else if !isTotal(line) {
                strange = true
            }
        }
        return entries.isEmpty && strange ? nil : entries
    }

    private static func isTotal(_ line: ArraySlice<UInt8>) -> Bool {
        let words = decode(line).text.split(separator: " ")
        return words.count <= 3 && words.last?.allSatisfy(\.isNumber) == true
    }

    private struct Word { var text: String; var range: Range<Int> }

    /// The first words of a line – enough for the columns before the name.
    private static func words(_ line: ArraySlice<UInt8>, _ most: Int) -> [Word] {
        var out: [Word] = []
        var index = line.startIndex
        while index < line.endIndex && out.count < most {
            while index < line.endIndex && (line[index] == 0x20 || line[index] == 0x09) { index += 1 }
            let start = index
            while index < line.endIndex && line[index] != 0x20 && line[index] != 0x09 { index += 1 }
            if index > start { out.append(Word(text: decode(line[start..<index]).text, range: start..<index)) }
        }
        return out
    }

    /// "drwxr-xr-x   2 owner group   4096 Dec 26 12:00 name" – owners with spaces, no group or no link count, "26 Dec", "2026-12-26 12:00" too:
    /// the date is looked for, the size stands before it and the name after it.
    static func unix(_ line: ArraySlice<UInt8>, now: Date = Date()) -> Entry? {
        guard let kind = line.first, "-dlbcpsD".utf8.contains(kind), line.count > 10,
              line.dropFirst().prefix(9).allSatisfy({ "rwxsStTlL-".utf8.contains($0) }) else { return nil }
        let words = words(line, 14)
        for index in 1..<max(words.count, 1) {
            guard words[index - 1].text.allSatisfy({ $0.isASCII && $0.isNumber }), let found = date(words, index, now: now) else { continue }
            let last = words[index + found.count - 1].range
            guard last.upperBound + 1 < line.endIndex else { return nil }
            var name = line[(last.upperBound + 1)...]
            // a device has "major, minor" there
            let size = words[index - 1].text
            var entry = Entry(name: "", isFolder: kind == UInt8(ascii: "d"), isLink: kind == UInt8(ascii: "l"), modified: found.date)
            if kind == UInt8(ascii: "-") { entry.size = Int64(size) }
            if entry.isLink { name = linkName(name, targetLength: Int(size)) }
            (entry.name, entry.isLatin1) = decode(name)
            return entry
        }
        return nil
    }

    /// "name -> target": the size of a link is the length of its target, so a name with an arrow of its own is cut at the right place.
    private static func linkName(_ text: ArraySlice<UInt8>, targetLength: Int?) -> ArraySlice<UInt8> {
        let arrow = Array(" -> ".utf8)
        // No sum with it: the length is the server's word, up to Int.max.
        if let targetLength, targetLength > 0, targetLength < text.count - arrow.count {
            let start = text.endIndex - targetLength - arrow.count
            if text[start..<(start + arrow.count)].elementsEqual(arrow) { return text[..<start] }
        }
        guard text.count > arrow.count else { return text }
        for start in (text.startIndex + 1)..<(text.endIndex - arrow.count + 1) where text[start..<(start + arrow.count)].elementsEqual(arrow) {
            return text[..<start]
        }
        return text
    }

    /// The date at `index` and how many words it has; the date nil when the month's name is not known.
    private static func date(_ words: [Word], _ index: Int, now: Date) -> (date: Date?, count: Int)? {
        let first = words[index].text
        // 2026-12-26 12:00
        let iso = first.split(separator: "-").compactMap { Int($0) }
        if iso.count == 3, iso[0] > 1900, index + 1 < words.count, let time = clock(words[index + 1].text) {
            return (date(iso[0], iso[1], iso[2], time.hour, time.minute, 0), 2)
        }
        guard index + 2 < words.count else { return nil }
        let second = words[index + 1].text, third = words[index + 2].text
        // Dec 26 …, 26 Dec …
        let month: String, day: Int
        if let number = Int(second.replacingOccurrences(of: ".", with: "")), !first.contains(where: \.isNumber) {
            (month, day) = (first, number)
        } else if let number = Int(first.replacingOccurrences(of: ".", with: "")), !second.contains(where: \.isNumber) {
            (month, day) = (second, number)
        } else {
            return nil
        }
        guard (1...31).contains(day) else { return nil }
        let number = months[String(month.lowercased().prefix(3))]
        if let time = clock(third) {
            guard let number else { return (nil, 3) }
            // within the last year: "Dec 26 12:00" of the year that is not in the future (a day of slack for the time zones)
            let year = calendar.component(.year, from: now)
            let this = date(year, number, day, time.hour, time.minute, 0)
            if let this, this > now.addingTimeInterval(86400) { return (date(year - 1, number, day, time.hour, time.minute, 0), 3) }
            return (this ?? date(year - 1, number, day, time.hour, time.minute, 0), 3)
        }
        guard third.count == 4, let year = Int(third), year > 1900 else { return nil }
        return (number.flatMap { date(year, $0, day, 0, 0, 0) }, 3)
    }

    /// English, and the German ones that differ.
    private static let months = ["jan": 1, "feb": 2, "mar": 3, "apr": 4, "may": 5, "jun": 6, "jul": 7, "aug": 8, "sep": 9, "oct": 10, "nov": 11, "dec": 12,
                                 "mär": 3, "mrz": 3, "mai": 5, "okt": 10, "dez": 12]

    private static func clock(_ text: String) -> (hour: Int, minute: Int)? {
        let parts = text.split(separator: ":")
        guard parts.count >= 2, let hour = Int(parts[0]), let minute = Int(parts[1]), (0..<24).contains(hour), (0..<60).contains(minute) else { return nil }
        return (hour, minute)
    }

    /// "12-26-26  10:15AM       <DIR>          folder", "12-26-2026  10:15                 1234 file.txt".
    static func dos(_ line: ArraySlice<UInt8>) -> Entry? {
        let words = words(line, 3)
        guard words.count == 3 else { return nil }
        let day = words[0].text.split(whereSeparator: { $0 == "-" || $0 == "/" }).compactMap { Int($0) }
        guard day.count == 3 else { return nil }
        var clock = words[1].text.uppercased()
        var shift = 0
        if clock.hasSuffix("AM") || clock.hasSuffix("PM") {
            shift = clock.hasSuffix("PM") ? 12 : 0
            clock.removeLast(2)
            if clock.hasPrefix("12") { shift -= 12 }
        }
        guard let time = Self.clock(clock) else { return nil }
        let year = day[2] < 70 ? day[2] + 2000 : day[2] < 100 ? day[2] + 1900 : day[2]
        var entry = Entry(name: "", modified: date(year, day[0], day[1], time.hour + shift, time.minute, 0))
        var start = words[2].range.upperBound
        switch words[2].text.uppercased() {
        case "<DIR>":
            entry.isFolder = true
            // IIS puts ten spaces before the name; more belong to it
            start += Swift.min(line[start...].prefix { $0 == 0x20 }.count, 10)
        case "<JUNCTION>", "<SYMLINKD>", "<SYMLINK>":
            entry.isLink = true
            entry.isFolder = words[2].text.uppercased() != "<SYMLINK>"
            while start < line.endIndex && line[start] == 0x20 { start += 1 }
        default:
            guard let size = Int64(words[2].text) else { return nil }
            entry.size = size
            start += 1
        }
        guard start < line.endIndex else { return nil }
        (entry.name, entry.isLatin1) = decode(line[start...])
        if entry.isLink, entry.name.hasSuffix("]"), let target = entry.name.range(of: " [") { entry.name = String(entry.name[..<target.lowerBound]) }
        return entry
    }

    // MARK: dates

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    private static func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int, _ second: Int) -> Date? {
        let parts = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second)
        // Calendar rolls "Feb 30" over: no date then
        guard (1...12).contains(month), (0..<24).contains(hour), (0..<60).contains(minute), (0...60).contains(second),
              let date = calendar.date(from: parts), calendar.component(.day, from: date) == day else { return nil }
        return date
    }
}
