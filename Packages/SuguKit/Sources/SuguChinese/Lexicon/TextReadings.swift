import Foundation
import SuguCore

/// Readings of text Sugu did not type, for reconverting it.
extension WordLexicon {
    /// Each character's syllable, by the likeliest split of `text` into
    /// words; nil when a character is not in the dictionary. In Simplified.
    public func reading(of text: String) -> [(name: String, tone: Int)]? {
        let scalars = Array(text.unicodeScalars)
        guard !scalars.isEmpty, scalars.count == text.count else { return nil }
        let wanted = Set(scalars.map(\.value))
        var syllables: [UInt32: Set<Syllabary.ID>] = [:]
        for pair in 0..<pairCount {
            let scalar = self.scalar(of: Pair(pair)).value
            if wanted.contains(scalar) { syllables[scalar, default: []].insert(syllable(of: Pair(pair))) }
        }
        /// By the characters before it, the cheapest split and its last word.
        var best: [(cost: Float, length: Int, word: Int)?] = Array(repeating: nil, count: scalars.count + 1)
        best[0] = (0, 0, 0)
        for start in scalars.indices {
            guard let before = best[start] else { continue }
            for table in tables where table.count > 0 && start + table.length <= scalars.count {
                forEachWord(scalars[start..<(start + table.length)].map(\.value), of: table, syllables: syllables, position: 0, in: 0..<table.count) { word in
                    let cost = before.cost + table.cost(word), end = start + table.length
                    if cost < best[end]?.cost ?? .infinity { best[end] = (cost, table.length, word) }
                }
            }
        }
        var end = scalars.count, reading: [(name: String, tone: Int)] = []
        while end > 0 {
            guard let last = best[end] else { return nil }
            let table = tables[last.length - 1]
            for position in stride(from: last.length - 1, through: 0, by: -1) {
                let pair = table.pair(last.word, position)
                reading.append((syllabary.names[Int(syllable(of: pair))], tone(of: pair)))
            }
            end -= last.length
        }
        return reading.reversed()
    }

    private func forEachWord(_ scalars: [UInt32], of table: Table, syllables: [UInt32: Set<Syllabary.ID>], position: Int, in range: Range<Int>, _ body: (Int) -> Void) {
        guard position < scalars.count else {
            if let word = range.first(where: { word in scalars.indices.allSatisfy { scalar(of: table.pair(word, $0)).value == scalars[$0] } }) { body(word) }
            return
        }
        for syllable in syllables[scalars[position]] ?? [] {
            let narrowed = narrow(range, of: table, at: position, to: syllable..<(syllable + 1))
            if !narrowed.isEmpty { forEachWord(scalars, of: table, syllables: syllables, position: position + 1, in: narrowed, body) }
        }
    }

    /// Keys that type syllables in a pinyin scheme, with an apostrophe
    /// where the letters would otherwise divide elsewhere (xi'an, fan'gan);
    /// nil when the scheme has no keys for one.
    public static func keys(typing syllables: [String], scheme: PinyinScheme) -> String? {
        var keys = ""
        for syllable in syllables {
            if let layout = DoublePinyin.layout(of: scheme) {
                guard let pair = layout.keys(for: syllable).first else { return nil }
                keys += pair
                continue
            }
            if let last = keys.last, let first = syllable.first, "aoe".contains(first) || (last == "n" && first == "g") { keys += "'" }
            keys += syllable
        }
        return keys
    }
}
