import Foundation
import SuguCore

/// A word the user typed or added, as the learned store keeps it.
public struct UserWord: Sendable, Hashable {
    /// The keys it was typed by, in whatever scheme was in use, or Zhuyin's
    /// codes (`ni3hao3`).
    public var reading: String
    /// In Simplified.
    public var text: String
    public var uses: Int
    /// Added or pinned by the user, rather than learned from use.
    public var isAdded: Bool

    public init(reading: String, text: String, uses: Int, isAdded: Bool) {
        self.reading = reading
        self.text = text
        self.uses = uses
        self.isAdded = isAdded
    }
}

/// Makes the user's words a lexicon like the dictionary, so they take part
/// in sentences: finds the syllable each character is read as, from the
/// keys and what the dictionary knows of the characters.
///
/// Used from one task at a time, away from the main thread; readings found
/// are kept for the next change.
public final class UserWordReader {
    public typealias Characters = [WordLexiconBuilder.Character]

    private let words: WordLexicon
    private let schemes: [PinyinSpellings]
    private var read: [String: Characters?] = [:]
    /// The readings of a character, the likeliest first.
    private lazy var characters: [Unicode.Scalar: [(syllable: Syllabary.ID, tone: Int, cost: Float)]] = {
        guard let table = words.tables.first else { return [:] }
        var characters: [Unicode.Scalar: [(syllable: Syllabary.ID, tone: Int, cost: Float)]] = [:]
        for word in 0..<table.count {
            let pair = table.pair(word, 0)
            characters[words.scalar(of: pair), default: []].append((words.syllable(of: pair), words.tone(of: pair), table.cost(word)))
        }
        return characters.mapValues { $0.sorted { $0.cost < $1.cost } }
    }()

    public init(resources: ChineseResources, scheme: PinyinScheme) {
        words = resources.words
        // Words imported, or typed before the scheme was changed, are in
        // another one.
        var schemes = [scheme, .fullPinyin]
        for other in PinyinScheme.allCases where !schemes.contains(other) { schemes.append(other) }
        self.schemes = schemes.map { PinyinSpellings(syllabary: resources.words.syllabary, scheme: $0) }
    }

    /// Longest word taken: longer ones are sentences, which the store's
    /// exact match brings back.
    static let longest = 8

    /// Nil when none of the words can be read.
    public func lexicon(of userWords: [UserWord]) -> WordLexicon? {
        // Words since deleted are not kept for good.
        if read.count > 2 * userWords.count + 1000 { read = [:] }
        var builder = WordLexiconBuilder(syllabary: words.syllabary)
        for word in userWords where word.text.unicodeScalars.count <= Self.longest {
            guard let characters = characters(of: word) else { continue }
            builder.add(characters, cost: cost(of: word, characters: characters))
        }
        guard !builder.isEmpty else { return nil }
        return try? builder.lexicon()
    }

    /// How likely a word is for having been typed before: among the common
    /// words after one use, and hardly any word more likely after many. A
    /// single character is only made likelier than it is, since each stands
    /// for many words.
    private func cost(of word: UserWord, characters: Characters) -> Float {
        let uses = log2(Float(1 + min(max(word.uses, 0), 31)))
        guard characters.count == 1 else { return word.isAdded ? 3 : 7 - uses }
        let own = self.characters[characters[0].scalar]?.first { $0.syllable == characters[0].syllable }?.cost ?? 12
        return max(2, own - min(2, 0.7 * uses))
    }

    func characters(of word: UserWord) -> Characters? {
        let key = "\(word.reading)\t\(word.text)"
        if let known = read[key] { return known }
        let found = Zhuyin.syllables(ofCodes: word.reading).map { characters(of: word.text, codes: $0) } ?? characters(of: word.text, keys: Array(word.reading.utf8))
        read[key] = .some(found)
        return found
    }

    private func characters(of text: String, codes: [Zhuyin.Syllable]) -> Characters? {
        let scalars = Array(text.unicodeScalars)
        guard scalars.count == codes.count else { return nil }
        var result: Characters = []
        for (scalar, code) in zip(scalars, codes) {
            guard let syllable = code.pinyin.flatMap(words.syllabary.id(of:)) else { return nil }
            result.append(.init(scalar, syllable: syllable, tone: code.tone?.rawValue ?? WordLexicon.neutralTone))
        }
        return result
    }

    private func characters(of text: String, keys: [UInt8]) -> Characters? {
        var allowed: [[(syllable: Syllabary.ID, tone: Int, cost: Float)]] = []
        for scalar in text.unicodeScalars {
            guard let readings = characters[scalar] else { return nil }
            allowed.append(readings)
        }
        guard !allowed.isEmpty, allowed.count <= keys.count else { return nil }
        for spellings in schemes {
            var graph = SyllableGraph(spellings: spellings)
            graph.update(keys)
            if graph.cost.isFinite, let read = Self.align(allowed, along: graph) {
                return zip(text.unicodeScalars, read).map { .init($0, syllable: allowed[$1.character][$1.reading].syllable, tone: allowed[$1.character][$1.reading].tone) }
            }
        }
        return nil
    }

    /// The cheapest way for the keys to type each character by one of its
    /// readings.
    private static func align(_ allowed: [[(syllable: Syllabary.ID, tone: Int, cost: Float)]], along graph: SyllableGraph) -> [(character: Int, reading: Int)]? {
        struct Step {
            var cost: Float
            var from: Int
            var reading: Int
        }
        /// By character, the cheapest step into each boundary.
        var steps: [[Int: Step]] = []
        var reached: [Int: Float] = [0: 0]
        for (character, readings) in allowed.enumerated() {
            var next: [Int: Step] = [:]
            let isLast = character == allowed.count - 1
            for boundary in isLast ? [graph.end] : Array(1...max(1, graph.end)) {
                // The last syllable may have been typed in part (niha).
                for edge in isLast ? graph.lastEdges : graph.edges(into: boundary) {
                    guard let before = reached[edge.from],
                          // Readings come likeliest first; a rare one counts
                          // a little against another parse of the keys.
                          let reading = readings.firstIndex(where: { edge.syllables.contains($0.syllable) }) else { continue }
                    let cost = before + edge.cost + 0.1 * readings[reading].cost
                    if cost < next[boundary]?.cost ?? .infinity { next[boundary] = Step(cost: cost, from: edge.from, reading: reading) }
                }
            }
            steps.append(next)
            reached = next.mapValues(\.cost)
        }
        var boundary = graph.end, result: [(character: Int, reading: Int)] = []
        for (character, steps) in steps.enumerated().reversed() {
            guard let step = steps[boundary] else { return nil }
            result.append((character, step.reading))
            boundary = step.from
        }
        return boundary == 0 ? result.reversed() : nil
    }
}
