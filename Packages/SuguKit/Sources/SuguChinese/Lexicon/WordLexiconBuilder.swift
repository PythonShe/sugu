import Foundation

/// Collects words and writes them in `WordLexicon`'s form, to a file for
/// the bundled dictionary or into memory for the user's words.
public struct WordLexiconBuilder {
    /// One character of a word, as read in it.
    public struct Character: Hashable, Sendable {
        public var scalar: Unicode.Scalar
        public var syllable: Syllabary.ID
        public var tone: Int

        public init(_ scalar: Unicode.Scalar, syllable: Syllabary.ID, tone: Int = WordLexicon.neutralTone) {
            self.scalar = scalar
            self.syllable = syllable
            self.tone = tone
        }
    }

    public let syllabary: Syllabary
    private var words: [[Character]: Float] = [:]
    /// The probability of the words that begin with a character, of those
    /// that are not looked-up names: there are so many that a word would
    /// seem rarer for them, 高兴 for all who are called 高.
    private var beginningsWithoutNames: [Unicode.Scalar: Float] = [:]

    public init(syllabary: Syllabary) {
        self.syllabary = syllabary
    }

    public var isEmpty: Bool { words.isEmpty }

    /// Adds a word at a cost, a negative natural log probability; the
    /// cheapest stands when it is there already.
    public mutating func add(_ word: [Character], cost: Float) {
        guard !word.isEmpty, word.count <= 64, word.allSatisfy({ $0.syllable < syllabary.count && (1...5).contains($0.tone) }) else { return }
        words[word] = min(words[word] ?? .infinity, cost)
    }

    public enum BuildError: Error { case tooManyCharacters(Int) }

    public func lexicon() throws -> WordLexicon {
        // malloc aligns to 16 bytes, which the reader asks for.
        try WordLexicon(data: NSData(data: data()))
    }

    public func data() throws -> Data {
        let characters = Set(words.keys.joined()).sorted { ($0.syllable, $0.scalar.value, $0.tone) < ($1.syllable, $1.scalar.value, $1.tone) }
        guard characters.count <= Int(WordLexicon.Pair.max) + 1 else { throw BuildError.tooManyCharacters(characters.count) }
        let numbers = Dictionary(uniqueKeysWithValues: characters.enumerated().map { ($1, WordLexicon.Pair($0)) })

        /// The first entry of each syllable, and the end, in entries sorted
        /// by syllable.
        func starts(_ syllables: some Sequence<Syllabary.ID>) -> [UInt32] {
            var starts = [UInt32](repeating: 0, count: syllabary.count + 1)
            for syllable in syllables { starts[Int(syllable) + 1] += 1 }
            for index in 1..<starts.count { starts[index] += starts[index - 1] }
            return starts
        }

        var data = Data()
        func write<T: BitwiseCopyable>(_ values: [T]) {
            data.append(Data(count: (WordLexicon.alignment - data.count % WordLexicon.alignment) % WordLexicon.alignment))
            values.withUnsafeBytes { data.append(contentsOf: $0) }
        }
        let longest = words.keys.map(\.count).max() ?? 0
        write([WordLexicon.magic, WordLexicon.version, UInt32(syllabary.count), UInt32(characters.count), UInt32(longest), 0, 0, 0])
        write(syllabary.names.flatMap { name in
            precondition(name.utf8.count <= 8)
            return Array(name.utf8) + [UInt8](repeating: 0, count: 8 - name.utf8.count)
        })
        write(starts(characters.lazy.map(\.syllable)))
        write(characters.map { $0.scalar.value | UInt32($0.tone) << 24 })
        var beginnings: [Unicode.Scalar: Float] = [:]
        for (word, cost) in words { beginnings[word[0].scalar, default: 0] += exp(-cost) }
        beginnings.merge(beginningsWithoutNames) { $1 }
        write(characters.map { WordLexicon.stored(cost: beginnings[$0.scalar].map { -log($0) } ?? .infinity) })

        struct Entry {
            var syllables: [Syllabary.ID]
            var pairs: [WordLexicon.Pair]
            var cost: Float
        }
        var tables = [[Entry]](repeating: [], count: longest)
        for (word, cost) in words {
            tables[word.count - 1].append(Entry(syllables: word.map(\.syllable), pairs: word.map { numbers[$0]! }, cost: cost))
        }
        write(tables.map { UInt32($0.count) })
        for entries in tables {
            let sorted = entries.sorted { a, b in
                if a.syllables != b.syllables { return a.syllables.lexicographicallyPrecedes(b.syllables) }
                return a.cost != b.cost ? a.cost < b.cost : a.pairs.lexicographicallyPrecedes(b.pairs)
            }
            write(starts(sorted.lazy.map { $0.syllables[0] }))
            write(sorted.flatMap(\.pairs))
            write(sorted.map { WordLexicon.stored(cost: $0.cost) })
        }
        return data
    }
}

// MARK: The bundled dictionary

extension WordLexiconBuilder {
    /// The characters of a word written with its reading in marked pinyin,
    /// a syllable each (`nǐ hǎo`); nil when they do not pair up.
    static func characters(_ word: some StringProtocol, reading: some StringProtocol, syllabary: Syllabary) -> [Character]? {
        let scalars = Array(word.unicodeScalars), syllables = reading.split(separator: " ")
        guard !scalars.isEmpty, scalars.count == syllables.count else { return nil }
        var result: [Character] = []
        for (scalar, syllable) in zip(scalars, syllables) {
            guard let (name, tone) = Self.syllable(syllable), let id = syllabary.id(of: name) else { return nil }
            result.append(Character(scalar, syllable: id, tone: tone))
        }
        return result
    }

    /// A syllable in marked pinyin as plain letters, ü as v, and its tone.
    static func syllable(_ marked: some StringProtocol) -> (name: String, tone: Int)? {
        var name = "", tone = WordLexicon.neutralTone
        for scalar in String(marked).decomposedStringWithCanonicalMapping.unicodeScalars {
            switch scalar.value {
            case 0x0304: tone = 1
            case 0x0301: tone = 2
            case 0x030C: tone = 3
            case 0x0300: tone = 4
            case 0x0308 where name.last == "u": name = name.dropLast() + "v"
            // ê, which only ê itself is read as.
            case 0x0302: break
            case 0x61...0x7A: name.unicodeScalars.append(scalar)
            default: return nil
            }
        }
        return name.isEmpty ? nil : (name, tone)
    }

    /// Words from Rime dictionaries, `word TAB marked pinyin TAB weight`
    /// after a header that ends with `...`. A word's probability is its
    /// share of all weight. Lines whose characters and syllables do not
    /// pair up are left out. `names` are added to them, read as their
    /// characters are there.
    public init(rimeDictionaries texts: [String], names lookedUp: [NameWord] = []) {
        struct Line {
            var word: Substring, reading: Substring, weight: Int
        }
        var lines: [Line] = []
        for text in texts {
            var isBody = false
            for line in text.split(whereSeparator: \.isNewline) {
                guard isBody else {
                    isBody = line == "..."
                    continue
                }
                let columns = line.split(separator: "\t")
                guard columns.count >= 2 else { continue }
                lines.append(Line(word: columns[0], reading: columns[1], weight: columns.count > 2 ? Int(columns[2]) ?? 0 : 0))
            }
        }
        var names = Set<String>()
        for line in lines where line.word.unicodeScalars.count == 1 {
            if let syllable = Self.syllable(line.reading) { names.insert(syllable.name) }
        }
        self.init(syllabary: Syllabary(names))
        // The same word and reading in two tables is one word, at the
        // higher weight.
        var weights: [[Character]: Int] = [:]
        for line in lines {
            guard let word = Self.characters(line.word, reading: line.reading, syllabary: syllabary) else { continue }
            weights[word] = max(weights[word] ?? 1, line.weight)
        }
        let total: Float
        if lookedUp.isEmpty {
            total = log(Float(weights.values.reduce(0, +)))
        } else {
            let dictionary = weights
            let reader = NameReader(weights: dictionary, syllabary: syllabary)
            var common: [[Syllabary.ID]: Int] = [:]
            for (word, weight) in weights where word.count > 1 && weight >= NameWord.commonWeight {
                common[word.map(\.syllable), default: 0] = max(common[word.map(\.syllable)] ?? 0, weight)
            }
            for name in lookedUp {
                guard let word = reader.characters(of: name) else { continue }
                guard let most = common[word.map(\.syllable)] else {
                    weights[word] = max(weights[word] ?? 1, name.weight)
                    continue
                }
                // One the dictionary has weighed keeps its place among words
                // that sound the same, 马里 after 玛丽, unless it is looked up
                // as much as they are used.
                if name.weight < most, let weight = dictionary[word], weight >= NameWord.weighedWeight { continue }
                weights[word] = max(weights[word] ?? 1, min(name.weight, most - 1))
            }
            total = log(Float(weights.values.reduce(0, +)))
            for (word, weight) in dictionary { beginningsWithoutNames[word[0].scalar, default: 0] += Float(weight) / exp(total) }
        }
        for (word, weight) in weights { add(word, cost: total - log(Float(weight))) }
    }
}
