import Foundation
import SuguCore

/// Compiles OpenCC's dictionaries (`data/dictionary` in its sources) into
/// the file `ScriptConverter` reads.
public struct ScriptTablesBuilder {
    private typealias Entries = [(key: String, value: String)]
    private let directory: URL

    public init(openCCDictionaries directory: URL) {
        self.directory = directory
    }

    public enum BuildError: Error { case conflict(String) }

    public func data() throws -> Data {
        let compatibility = try entries("CJK_Compatibility_Ideographs")
        let toTraditional = try merged([entries("JPShinjitaiPhrases"), entries("JPShinjitaiCharacters")])
        // Rare characters whose Simplified form few fonts draw are converted
        // too, as OpenCC does by default: text is mostly read this way.
        let toSimplified = try merged([entries("TSPhrases"), rareCharacters(), entries("TSCharacters")])
        // The words a region has of its own, in Simplified, so that the
        // first pass keeps each in one piece for the second.
        let reader = try ScriptConverter(data: NSData(data: Self.file([compatibility, [], toSimplified, [], [], [], []])))
        var regional: [String: String] = [:]
        for (key, _) in try entries("HKPhrases") + entries("TWPhrases") {
            let simplified = reader.convert(key, to: .simplified)
            // OpenCC leaves shorter ones out: they would split longer words.
            guard simplified.unicodeScalars.count > 2 else { continue }
            guard regional[simplified, default: key] == key else { throw BuildError.conflict(simplified) }
            regional[simplified] = key
        }
        let phrases = try entries("STPhrases"), known = Set(phrases.map(\.key))
        let words = phrases + regional.filter { !known.contains($0.key) }.map { ($0.key, $0.value) }
        return Self.file([
            compatibility,
            toTraditional,
            toSimplified,
            merged([words, try entries("STCharacters")]),
            merged([try entries("TWPhrases"), try entries("TWVariantsPhrases"), try entries("TWVariants")]),
            merged([try entries("HKVariantsPhrases"), try entries("HKVariants")]),
            try reversed("JPShinjitaiCharacters"),
        ])
    }

    private func lines(_ name: String) throws -> [Substring] {
        try String(contentsOf: directory.appendingPathComponent("\(name).txt"), encoding: .utf8).split(whereSeparator: \.isNewline)
    }

    /// `key TAB values`, the first value the one used.
    private func fields(_ line: Substring) -> (key: String, values: [String])? {
        let columns = line.split(separator: "\t")
        guard !line.hasPrefix("#"), columns.count == 2 else { return nil }
        return (String(columns[0]), columns[1].split(separator: " ").map(String.init))
    }

    private func entries(_ name: String) throws -> Entries {
        try lines(name).compactMap { fields($0).flatMap { fields in fields.values.first.map { (fields.key, $0) } } }
    }

    /// Characters whose Simplified form few fonts draw, which their table
    /// marks and keeps as they are: the form given after that.
    private func rareCharacters() throws -> Entries {
        let lines = try lines("TSCharacters")
        return zip(lines, lines.dropFirst()).compactMap { mark, line in
            guard mark.hasPrefix("# @tofu-risk:"), let (key, values) = fields(line) else { return nil }
            return values.first { $0 != key }.map { (key, $0) }
        }
    }

    /// The table the other way around: where several keys share a value,
    /// the one its marks prefer, or the first.
    private func reversed(_ name: String) throws -> Entries {
        var result: [String: String] = [:]
        for line in try lines(name) {
            guard let (key, values) = fields(line) else { continue }
            for value in values where result[value] == nil { result[value] = key }
        }
        let mark = "# @reverse-prefer:"
        for line in try lines(name) where line.hasPrefix(mark) {
            let preference = line.dropFirst(mark.count).split(separator: " ").map(String.init)
            if let key = preference.first, let value = preference.last { result[key] = value }
        }
        return result.map { ($0.key, $0.value) }
    }

    /// OpenCC takes a match from the first table that has one, however
    /// short; the converter takes the longest. They agree once entries that
    /// go on from an earlier table's are left out.
    private func merged(_ tables: [Entries]) -> Entries {
        var result: Entries = [], earlier = Set<String>()
        for table in tables {
            var added = Set<String>()
            for entry in table {
                var beginning = ""
                let isHidden = entry.key.unicodeScalars.contains { scalar in
                    beginning.unicodeScalars.append(scalar)
                    return earlier.contains(beginning)
                }
                if !isHidden, added.insert(entry.key).inserted { result.append(entry) }
            }
            earlier.formUnion(added)
        }
        return result
    }

    private static func file(_ tables: [Entries]) -> Data {
        var data = Data()
        func write<T: BitwiseCopyable>(_ values: [T]) {
            data.append(Data(count: (4 - data.count % 4) % 4))
            values.withUnsafeBytes { data.append(contentsOf: $0) }
        }
        write([ScriptConverter.magic, ScriptConverter.version, UInt32(tables.count), 0])
        for table in tables {
            let sorted = table.map { (key: Array($0.key.utf16), value: Array($0.value.utf16)) }
                .sorted { $0.key.lexicographicallyPrecedes($1.key) }
            var firsts: [UInt16] = [], firstEntries: [UInt32] = []
            for (index, entry) in sorted.enumerated() where firsts.last != entry.key[0] {
                firsts.append(entry.key[0])
                firstEntries.append(UInt32(index))
            }
            var starts: [UInt32] = [0]
            for units in sorted.map(\.key) + sorted.map(\.value) { starts.append(starts.last! + UInt32(units.count)) }
            write([UInt32(firsts.count), UInt32(sorted.count), starts.last!, 0])
            write(firsts)
            write(firstEntries + [UInt32(sorted.count)])
            write(Array(starts[...sorted.count]))
            write(Array(starts[sorted.count...]))
            write(sorted.flatMap(\.key) + sorted.flatMap(\.value))
        }
        return data
    }
}
