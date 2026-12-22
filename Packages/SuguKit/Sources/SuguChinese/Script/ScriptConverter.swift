import Foundation
import SuguCore

/// Converts Chinese between the scripts it is written in, with OpenCC's
/// tables and rules: the longest words in the tables first, then single
/// characters. Sugu's dictionary and model are Simplified, so this writes
/// what they make in the script in use, and reads other text back.
///
/// The file holds the tables of `Table`, read in place from a memory map:
///
///     UInt32[4]        magic, version, tables, 0
///     for each table:
///       UInt32[4]      first units, entries, units, 0
///       UInt16[first]  the units keys begin with, sorted
///       UInt32[first + 1]    first entry of each
///       UInt32[entries + 1]  start of each key
///       UInt32[entries + 1]  start of each value
///       UInt16[units]  UTF-16: the keys in order, then the values
///
/// Each section starts at a multiple of 4 bytes.
///
/// Unchecked: the pointers read `data`, which never changes.
public final class ScriptConverter: @unchecked Sendable {
    /// One pass over the text, in the order the file holds them.
    enum Table: Int, CaseIterable {
        /// Characters Unicode encodes twice.
        case compatibility
        /// Characters only Japanese writes, read in any text.
        case japaneseToTraditional
        /// Characters Chinese writes too, as another character (欠 is 缺 in
        /// Japanese): read only in text known to be in Japanese forms.
        case sharedToTraditional
        case traditionalToSimplified, simplifiedToTraditional
        case traditionalToTaiwan, traditionalToHongKong, traditionalToJapanese
    }

    static let magic: UInt32 = 0x4353_4753 // "SGSC"
    static let version: UInt32 = 2

    private struct Entries {
        var firsts: UnsafeBufferPointer<UInt16>
        var firstEntries: UnsafePointer<UInt32>
        var keys: UnsafePointer<UInt32>
        var values: UnsafePointer<UInt32>
        var units: UnsafePointer<UInt16>

        func key(_ entry: Int) -> Range<Int> { Int(keys[entry])..<Int(keys[entry + 1]) }
        /// 0 past the key's end, where only a damaged file leads.
        @inline(__always) func unit(_ entry: Int, _ position: Int) -> UInt16 {
            let index = Int(keys[entry]) + position
            return index < Int(keys[entry + 1]) ? units[index] : 0
        }
        func value(_ entry: Int) -> UnsafeBufferPointer<UInt16> {
            UnsafeBufferPointer(start: units + Int(values[entry]), count: Int(values[entry + 1] - values[entry]))
        }
    }

    private let tables: [Entries]
    /// Keeps the bytes the pointers read.
    private let data: NSData

    public enum FormatError: Error { case malformed }

    public convenience init(contentsOf url: URL) throws {
        try self.init(data: NSData(contentsOf: url, options: .alwaysMapped))
    }

    /// Checks every index it will follow, so a damaged file is refused
    /// rather than read out of bounds.
    init(data: NSData) throws {
        self.data = data
        let base = data.bytes, size = data.length
        var offset = 0
        func take<T: BitwiseCopyable>(_ type: T.Type, _ count: Int) throws -> UnsafePointer<T> {
            offset = (offset + 3) / 4 * 4
            guard count >= 0, offset <= size, count <= (size - offset) / MemoryLayout<T>.stride else { throw FormatError.malformed }
            defer { offset += count * MemoryLayout<T>.stride }
            return (base + offset).assumingMemoryBound(to: T.self)
        }
        func check(_ starts: UnsafePointer<UInt32>, count: Int, from first: Int, to last: Int) throws {
            guard starts[0] == first, starts[count] == last, (0..<count).allSatisfy({ starts[$0] <= starts[$0 + 1] }) else { throw FormatError.malformed }
        }
        guard Int(bitPattern: base) % 4 == 0 else { throw FormatError.malformed }
        let header = try take(UInt32.self, 4)
        guard header[0] == Self.magic, header[1] == Self.version, header[2] == Table.allCases.count else { throw FormatError.malformed }
        tables = try Table.allCases.map { _ in
            let counts = try take(UInt32.self, 4)
            let first = Int(counts[0]), entries = Int(counts[1]), units = Int(counts[2])
            let firsts = try take(UInt16.self, first)
            let firstEntries = try take(UInt32.self, first + 1)
            let keys = try take(UInt32.self, entries + 1), values = try take(UInt32.self, entries + 1)
            let text = try take(UInt16.self, units)
            try check(firstEntries, count: first, from: 0, to: entries)
            try check(keys, count: entries, from: 0, to: Int(keys[entries]))
            try check(values, count: entries, from: Int(keys[entries]), to: units)
            return Entries(firsts: UnsafeBufferPointer(start: firsts, count: first), firstEntries: firstEntries, keys: keys, values: values, units: text)
        }
    }

    /// Text in any script (Simplified, Traditional or Japanese forms) in
    /// `script`, by way of Simplified. `source` is the script it is in, when
    /// known: some characters are read as Japanese ones only then.
    public func convert(_ text: String, from source: ChineseScript? = nil, to script: ChineseScript) -> String {
        // Only text beyond ASCII has other forms.
        guard text.utf8.contains(where: { $0 >= 0x80 }) else { return text }
        var units = Array(text.utf16)
        for table in [Table.compatibility, .japaneseToTraditional, .sharedToTraditional, .traditionalToSimplified]
        where table != .sharedToTraditional || source == .japanese {
            units = convert(units[...], with: table)
        }
        let forms: Table? = switch script {
        case .simplified, .traditional: nil
        case .traditionalTaiwan: .traditionalToTaiwan
        case .traditionalHongKong: .traditionalToHongKong
        case .japanese: .traditionalToJapanese
        }
        if script != .simplified {
            // A region's words are looked for within each word of the
            // first pass, not across two.
            var ends: [Int] = []
            units = convert(units[...], with: .simplifiedToTraditional, wordEnds: &ends)
            if let forms {
                var start = 0
                units = ends.flatMap { end in
                    defer { start = end }
                    return convert(units[start..<end], with: forms)
                }
            }
        }
        return String(decoding: units, as: UTF16.self)
    }

    private func convert(_ text: ArraySlice<UInt16>, with table: Table) -> [UInt16] {
        var ends: [Int] = []
        return convert(text, with: table, wordEnds: &ends)
    }

    /// Replaces the longest key at each place by its value. `wordEnds` are
    /// the ends, in the result, of each word replaced and each run of
    /// characters between words.
    private func convert(_ text: ArraySlice<UInt16>, with table: Table, wordEnds: inout [Int]) -> [UInt16] {
        let entries = tables[table.rawValue]
        var result: [UInt16] = []
        result.reserveCapacity(text.count + 8)
        var index = text.startIndex
        func endWord() { if !result.isEmpty, wordEnds.last != result.count { wordEnds.append(result.count) } }
        while index < text.endIndex {
            let character = UTF16.isLeadSurrogate(text[index]) && index + 1 < text.endIndex ? 2 : 1
            if let entry = longest(at: index, of: text, in: entries) {
                let length = entries.key(entry).count
                if length > character { endWord() }
                result.append(contentsOf: entries.value(entry))
                if length > character { endWord() }
                index += length
            } else {
                result.append(contentsOf: text[index..<index + character])
                index += character
            }
        }
        endWord()
        return result
    }

    /// The entry of the longest key the text goes on with at `index`.
    private func longest(at index: Int, of text: ArraySlice<UInt16>, in table: Entries) -> Int? {
        let first = Self.lowest(in: 0..<table.firsts.count) { table.firsts[$0] >= text[index] }
        guard first < table.firsts.count, table.firsts[first] == text[index] else { return nil }
        var range = Int(table.firstEntries[first])..<Int(table.firstEntries[first + 1]), found: Int?, position = 0
        // The keys of a range agree up to `position`, so the one that ends
        // there comes first.
        while !range.isEmpty {
            position += 1
            if table.key(range.lowerBound).count == position {
                found = range.lowerBound
                range = range.dropFirst()
            }
            guard index + position < text.endIndex else { break }
            let unit = text[index + position]
            let start = Self.lowest(in: range) { table.unit($0, position) >= unit }
            range = start..<Self.lowest(in: start..<range.upperBound) { table.unit($0, position) > unit }
        }
        return found
    }

    @inline(__always)
    private static func lowest(in range: Range<Int>, where reached: (Int) -> Bool) -> Int {
        var low = range.lowerBound, high = range.upperBound
        while low < high {
            let middle = (low + high) / 2
            if reached(middle) { high = middle } else { low = middle + 1 }
        }
        return low
    }
}
