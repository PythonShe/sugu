import Foundation
import SuguLM

/// Converts typed keys to Chinese: of all the ways to read them as words,
/// the sentences that the language model and the dictionary together find
/// likeliest.
///
/// The model takes part in the search itself: at each syllable boundary it
/// reads the few sentences the dictionary's frequencies leave in question,
/// and only the best go on. That finds sentences that a list ranked
/// afterwards would no longer hold, and as each boundary's sentences are
/// kept, a key typed costs the reading of about a syllable's worth of them.
@MainActor
final class SentenceDecoder {
    struct Settings {
        /// Sentences carried on from each boundary.
        var beam = 8
        /// Sentences the model reads in full at each boundary.
        var read = 12
        /// Weight of a word's cost against the model's.
        var wordWeight: Float = 0.6
        /// What the model is taken to give a character when there is no
        /// room left for it to read more.
        var unread: Float = -4
        /// Taken from the model's score of a character it does not know:
        /// all of them share one, too high for any.
        var unknownPenalty: Float = 8
        /// How much less likely than by the dictionary alone the model can
        /// make a word. It has read few names, and by their characters
        /// alone it would write nonsense for most, 马加奇 for 马嘉祺.
        var leastReading: Float = 6
        /// Words looked at for one stretch of keys.
        var words = 48
    }

    /// A conversion of the keys up to a boundary.
    struct Sentence {
        /// The boundary the last word begins at, and the sentence before
        /// it among that boundary's.
        fileprivate(set) var start: Int
        fileprivate(set) var previous: Int
        fileprivate(set) var word: WordMatcher.Word
        /// What its words and the reading of the keys cost.
        fileprivate(set) var cost: Float
        /// Natural log probability of its text, by the model.
        fileprivate(set) var reading: Float
        fileprivate(set) var length: Int
        fileprivate var hash: UInt64
        /// The end of the text, context included, as the user's n-grams
        /// are looked up; empty while there are none.
        fileprivate var recent: [UInt32]
        /// The text less its last character, and once needed all of it.
        fileprivate var stem: TextTree.Node?
        fileprivate var node: TextTree.Node?

        var score: Float { reading - cost }
    }

    /// One word of a conversion and the keys it stands for.
    struct Piece {
        var word: WordMatcher.Word
        var start: Int
        var end: Int
    }

    var settings = Settings()
    private(set) var graph: SyllableGraph
    let matcher: WordMatcher
    private let tree: TextTree?
    /// What the user typed before, which is as likely again as the model
    /// and they themselves make it.
    var personal: PersonalNGrams? {
        didSet { beams = [:] }
    }
    private var usesPersonal: Bool { personal.map { !$0.isEmpty } ?? false }
    /// Every pair's token, for each lexicon (`tokens(of:in:)`).
    private let tokens: [[Int32]]
    /// The text sentences follow: the context, and words chosen already.
    private var root: TextTree.Node?
    /// The end of that text.
    private var recent: [UInt32] = []
    /// The kept sentences of the boundaries worked out so far.
    private var beams: [Int: [Sentence]] = [:]

    /// `tokens` are the lexicons' own, where they are known already: the
    /// dictionary's take a while to look up.
    init(lexicons: [WordLexicon], tokens: [[Int32]] = [], spellings: PinyinSpellings, tree: TextTree?) {
        graph = SyllableGraph(spellings: spellings)
        matcher = WordMatcher(lexicons: lexicons)
        self.tree = tree
        self.tokens = tokens + lexicons.dropFirst(tokens.count).map { Self.tokens(of: $0, in: tree?.model) }
        root = tree?.root
    }

    nonisolated static func tokens(of lexicon: WordLexicon, in model: CharacterModel?) -> [Int32] {
        (0..<lexicon.pairCount).map { model?.token(of: lexicon.scalar(of: WordLexicon.Pair($0))) ?? CharacterModel.unknownToken }
    }

    // MARK: Input

    /// Starts over after `text`, whose node this is; nil when the model
    /// has no room for more.
    func setRoot(_ node: TextTree.Node?, text: some StringProtocol) {
        root = node
        recent = CharacterLanguageModel.scalars(String(text.suffix(8))).suffix(Self.recentLength).map { $0 }
        beams = [:]
    }

    /// The characters before one that the user's n-grams tell apart.
    private static let recentLength = 4

    func update(_ keys: [UInt8]) {
        keep(graph.update(keys))
    }

    func update(_ syllables: [TonedSyllable]) {
        keep(graph.update(syllables))
    }

    private func keep(_ shared: Int) {
        matcher.truncate(to: shared)
        beams = beams.filter { $0.key <= shared }
    }

    // MARK: Results

    /// Conversions of all keys, best first: the ones the model read, then
    /// single words it only looked at.
    func sentences() -> [Sentence] {
        guard graph.end > 0, graph.cost.isFinite else { return [] }
        let read = extend(to: graph.end, isLast: true, limit: settings.read), hashes = Set(read.map(\.hash))
        let words = matcher.words(from: 0, to: graph.end, in: graph, isLast: true, limit: Self.homophones)
        return read + glanced(words, limit: Self.homophones).filter { !hashes.contains($0.hash) }
    }

    /// Words that begin the keys and stop short of the end, the longest
    /// stretch of keys first and the likeliest first within it.
    func beginnings(limit: Int) -> [(word: Sentence, end: Int)] {
        var found: [(word: Sentence, end: Int)] = []
        for end in graph.boundaries(leadingTo: graph.end, isLast: true).reversed() where end > 0 && end < graph.end {
            guard found.count < limit else { break }
            // As many of each whatever the limit, so asking for more only
            // adds to the end.
            found += glanced(matcher.words(from: 0, to: end, in: graph, limit: Self.homophones), limit: Self.homophones).map { ($0, end) }
        }
        return found
    }

    /// Words offered for the same keys, at most.
    static let homophones = 600

    /// Words that begin with all the keys and go on.
    func completions(limit: Int) -> [Sentence] {
        glanced(matcher.completions(from: 0, in: graph, beyond: 4, scanning: 4000, limit: limit), limit: limit)
    }

    func pieces(of sentence: Sentence, endingAt end: Int) -> [Piece] {
        var pieces = [Piece(word: sentence.word, start: sentence.start, end: end)]
        var sentence = sentence
        while sentence.start > 0 {
            let end = sentence.start
            sentence = beams[end]![sentence.previous]
            pieces.append(Piece(word: sentence.word, start: sentence.start, end: end))
        }
        return pieces.reversed()
    }

    func text(of word: WordMatcher.Word) -> String {
        matcher.lexicons[Int(word.lexicon)].text(length: Int(word.length), word: Int(word.index))
    }

    func syllables(of word: WordMatcher.Word) -> [Syllabary.ID] {
        let lexicon = matcher.lexicons[Int(word.lexicon)], table = lexicon.tables[Int(word.length) - 1]
        return (0..<Int(word.length)).map { lexicon.syllable(of: table.pair(Int(word.index), $0)) }
    }

    // MARK: Search

    private func beam(at boundary: Int) -> [Sentence] {
        if let known = beams[boundary] { return known }
        let sentences = extend(to: boundary, isLast: false, limit: settings.beam)
        beams[boundary] = sentences
        return sentences
    }

    /// The words from one boundary, and the sentences they carry on.
    private struct Source {
        var start: Int
        var words: [WordMatcher.Word]
        /// Each word's first character, by its place in `first`.
        var firstPlace: [Int]
        var first: [Character]
    }

    /// A character as the model and the user's n-grams know it.
    private struct Character {
        var token: Int32
        var scalar: UInt32
    }

    /// One word after one sentence.
    private struct Arc {
        var score: Float
        var source: Int32
        var sentence: Int32
        var word: Int32
    }

    private func extend(to end: Int, isLast: Bool, limit: Int) -> [Sentence] {
        var sources: [Source] = []
        for start in graph.boundaries(leadingTo: end, isLast: isLast) {
            let words = matcher.words(from: start, to: end, in: graph, isLast: isLast, limit: settings.words)
            guard !words.isEmpty, start == 0 || !beam(at: start).isEmpty else { continue }
            var places: [UInt32: Int] = [:], first: [Character] = []
            let firstPlace = words.map { word in
                let character = character(of: word, at: 0)
                if let place = places[character.scalar] { return place }
                places[character.scalar] = first.count
                first.append(character)
                return first.count - 1
            }
            sources.append(Source(start: start, words: words, firstPlace: firstPlace, first: first))
        }
        guard !sources.isEmpty else { return [] }
        readBeams(of: sources)

        // Every word after every sentence, by what is known without the
        // model reading it: the best few are worth reading.
        var arcs = BestArcs(limit: settings.read * 3)
        var probabilities: [Float] = []
        for (sourceIndex, source) in sources.enumerated() {
            for index in 0..<count(at: source.start) {
                let sentence = sentence(index, at: source.start)
                score(source.first, after: sentence.node, recent: sentence.recent, into: &probabilities)
                let base = sentence.reading - sentence.cost
                for (wordIndex, word) in source.words.enumerated() {
                    let score = base + probabilities[source.firstPlace[wordIndex]] - cost(of: word) + unread(word)
                    if score > arcs.worst { arcs.add(Arc(score: score, source: Int32(sourceIndex), sentence: Int32(index), word: Int32(wordIndex))) }
                }
            }
        }

        var chosen: [Sentence] = [], places: [UInt64: Int] = [:]
        for arc in arcs.sorted() {
            let source = sources[Int(arc.source)], word = source.words[Int(arc.word)]
            let previous = sentence(Int(arc.sentence), at: source.start)
            let hash = hash(of: word, after: previous.hash), cost = previous.cost + cost(of: word)
            if let place = places[hash] {
                // The same text by other words: the cheaper ones stand.
                guard cost < chosen[place].cost else { continue }
            } else if chosen.count == settings.read {
                continue
            }
            let sentence = Sentence(start: source.start, previous: Int(arc.sentence), word: word, cost: cost, reading: previous.reading,
                                    length: previous.length + Int(word.length), hash: hash, recent: recent(previous.recent, then: word), stem: previous.node, node: nil)
            if let place = places[hash] {
                chosen[place] = sentence
            } else {
                places[hash] = chosen.count
                chosen.append(sentence)
            }
        }
        read(&chosen)
        chosen.sort { $0.score > $1.score }
        return Array(chosen.prefix(limit))
    }

    /// Words from the first key, by the model's score of their first
    /// character alone.
    private func glanced(_ words: [WordMatcher.Word], limit: Int) -> [Sentence] {
        guard !words.isEmpty else { return [] }
        let origin = sentence(0, at: 0)
        var probabilities: [Float] = []
        score(words.map { character(of: $0, at: 0) }, after: origin.node, recent: origin.recent, into: &probabilities)
        var seen = Set<UInt64>()
        return zip(words, probabilities).map { word, probability in
            Sentence(start: 0, previous: 0, word: word, cost: cost(of: word), reading: probability + unread(word),
                     length: Int(word.length), hash: hash(of: word, after: origin.hash), recent: [], stem: root, node: nil)
        }
        .sorted { $0.score > $1.score }
        .filter { seen.insert($0.hash).inserted }
        .prefix(limit).map { $0 }
    }

    private func count(at boundary: Int) -> Int { boundary == 0 ? 1 : beams[boundary]!.count }

    private func sentence(_ index: Int, at boundary: Int) -> Sentence {
        if boundary > 0 { return beams[boundary]![index] }
        return Sentence(start: 0, previous: 0, word: .init(lexicon: 0, length: 0, index: 0, cost: 0, readingCost: 0),
                        cost: 0, reading: 0, length: 0, hash: 0xCBF2_9CE4_8422_2325, recent: usesPersonal ? recent : [], stem: root, node: root)
    }

    private func cost(of word: WordMatcher.Word) -> Float { settings.wordWeight * word.cost + word.readingCost }

    /// What the model is taken to give a word after its first character,
    /// before it reads it: the share the word has of the words that begin
    /// so.
    private func unread(_ word: WordMatcher.Word) -> Float {
        guard tree != nil, word.length > 1 else { return 0 }
        let lexicon = matcher.lexicons[Int(word.lexicon)], table = lexicon.tables[Int(word.length) - 1]
        return min(0, lexicon.beginningCost(of: table.pair(Int(word.index), 0)) - word.cost)
    }

    private func character(of word: WordMatcher.Word, at position: Int) -> Character {
        let lexicon = matcher.lexicons[Int(word.lexicon)], pair = lexicon.tables[Int(word.length) - 1].pair(Int(word.index), position)
        return Character(token: tokens[Int(word.lexicon)][lexicon.checked(pair)], scalar: lexicon.scalar(of: pair).value)
    }

    private func recent(_ recent: [UInt32], then word: WordMatcher.Word) -> [UInt32] {
        guard usesPersonal else { return [] }
        return (recent + (0..<Int(word.length)).map { character(of: word, at: $0).scalar }).suffix(Self.recentLength).map { $0 }
    }

    private func hash(of word: WordMatcher.Word, after hash: UInt64) -> UInt64 {
        let lexicon = matcher.lexicons[Int(word.lexicon)], table = lexicon.tables[Int(word.length) - 1]
        var hash = hash
        for position in 0..<Int(word.length) {
            hash = (hash ^ UInt64(lexicon.scalar(of: table.pair(Int(word.index), position)).value)) &* 0x0000_0100_0000_01B3
            hash ^= hash >> 29
        }
        return hash
    }

    // MARK: The model

    /// Has the model read the sentences that these words carry on.
    private func readBeams(of sources: [Source]) {
        guard let tree else { return }
        var isNew = false
        for source in sources where source.start > 0 {
            for index in beams[source.start]!.indices {
                let sentence = beams[source.start]![index]
                guard sentence.node == nil else { continue }
                beams[source.start]![index].node = sentence.stem.flatMap { tree.child(of: $0, character(of: sentence.word, at: Int(sentence.word.length) - 1).token) }
                isNew = true
            }
        }
        if isNew { tree.evaluate() }
    }

    /// Scores each sentence's last word, the model reading all but its last
    /// character.
    private func read(_ sentences: inout [Sentence]) {
        guard let tree else { return }
        var paths: [[TextTree.Node?]] = []
        for sentence in sentences {
            var path: [TextTree.Node?] = [sentence.stem]
            for position in 0..<(Int(sentence.word.length) - 1) {
                path.append(path.last!.flatMap { tree.child(of: $0, character(of: sentence.word, at: position).token) })
            }
            paths.append(path)
        }
        tree.evaluate()
        var probabilities: [Float] = []
        for (index, path) in paths.enumerated() {
            let word = sentences[index].word
            var recent = usesPersonal ? sentence(sentences[index].previous, at: sentences[index].start).recent : []
            var first: Float = 0, rest: Float = 0
            for (position, node) in path.enumerated() {
                let character = character(of: word, at: position)
                score([character], after: node, recent: recent, into: &probabilities)
                if position == 0 { first = probabilities[0] } else { rest += probabilities[0] }
                if usesPersonal { recent = (recent + [character.scalar]).suffix(Self.recentLength).map { $0 } }
            }
            sentences[index].reading += first + max(rest, unread(word) - settings.leastReading)
            sentences[index].stem = path.last!
        }
    }

    /// Log probabilities of characters after a text. With no model every
    /// character is as likely, and where it has no room left to read, as
    /// unlikely.
    private func score(_ characters: [Character], after node: TextTree.Node?, recent: [UInt32], into result: inout [Float]) {
        guard let tree else {
            result = [Float](repeating: 0, count: characters.count)
            return
        }
        if let node {
            if result.count != characters.count { result = [Float](repeating: 0, count: characters.count) }
            characters.map(\.token).withUnsafeBufferPointer { tokens in
                result.withUnsafeMutableBufferPointer { tree.logProbabilities(of: tokens, after: node, into: $0) }
            }
        } else {
            result = [Float](repeating: settings.unread, count: characters.count)
        }
        for index in characters.indices where characters[index].token == CharacterModel.unknownToken { result[index] -= settings.unknownPenalty }
        guard usesPersonal, let personal, let history = personal.history(after: recent) else { return }
        for index in characters.indices {
            let own = personal.probability(of: characters[index].scalar, in: history)
            result[index] = log((1 - history.weight) * exp(result[index]) + history.weight * own)
        }
    }

    /// The best arcs seen, up to a limit.
    private struct BestArcs {
        let limit: Int
        private var kept: [Arc] = []
        private(set) var worst = -Float.infinity

        init(limit: Int) {
            self.limit = limit
            kept.reserveCapacity(limit * 4)
        }

        mutating func add(_ arc: Arc) {
            kept.append(arc)
            if kept.count == limit * 4 { _ = sorted() }
        }

        mutating func sorted() -> [Arc] {
            kept.sort { $0.score > $1.score }
            if kept.count > limit {
                kept.removeSubrange(limit...)
                worst = kept[limit - 1].score
            }
            return kept
        }
    }
}
