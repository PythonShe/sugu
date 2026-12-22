import Foundation
import SuguCore
import SuguLM

/// What the engine reads from disk, once for the process.
public final class ChineseResources: Sendable {
    public let words: WordLexicon
    /// Nil when its file is missing or damaged: sentences then go by the
    /// dictionary's frequencies alone.
    public let model: CharacterModel?

    public init(words: WordLexicon, model: CharacterModel?) {
        self.words = words
        self.model = model
    }

    public convenience init(directory: URL) throws {
        self.init(words: try WordLexicon(contentsOf: directory.appendingPathComponent(ChineseData.wordsFile)),
                  model: CharacterModel(contentsOf: directory.appendingPathComponent(ChineseData.modelFile)))
        // Reads the weights in from disk now rather than on the first key.
        if let model { TextTree(model: model, threads: 1).setContext([CharacterModel.unknownToken]) }
    }
}

/// Typed keys to Chinese text after a context: the decoder with its model
/// and dictionaries, for the engines and for measuring. All text is in
/// Simplified, the dictionary's script.
@MainActor
public final class ChineseConverter {
    /// Characters of context the model reads. More makes it worse as well
    /// as slower: it learned from short passages. The context may grow to
    /// `longestContext` as text is committed, before it is cut to this
    /// again and read afresh.
    static let contextLength = 48
    static let longestContext = 80

    private(set) var decoder: SentenceDecoder
    private let resources: ChineseResources
    private let spellings: PinyinSpellings
    private let tree: TextTree?
    private var context = ""
    /// What the model has read of it.
    private var readContext: [Int32] = []
    /// Words chosen already, which the rest follows.
    private var chosen = ""
    /// The user's n-grams as sentences were last scored with them.
    private var personalVersion: Int?

    public init(resources: ChineseResources, scheme: PinyinScheme = .fullPinyin, fuzzy: Set<FuzzyPinyin> = [], userWords: WordLexicon? = nil, threads: Int = 0) {
        self.resources = resources
        spellings = PinyinSpellings(syllabary: resources.words.syllabary, scheme: scheme, fuzzy: fuzzy)
        tree = resources.model.map { TextTree(model: $0, threads: threads) }
        decoder = SentenceDecoder(lexicons: [resources.words] + (userWords.map { [$0] } ?? []), spellings: spellings, tree: tree)
    }

    /// The user's own words, in the dictionary's syllables.
    public func setUserWords(_ words: WordLexicon?) {
        let personal = decoder.personal
        decoder = SentenceDecoder(lexicons: [resources.words] + (words.map { [$0] } ?? []), spellings: spellings, tree: tree)
        decoder.personal = personal
        setRoot()
    }

    public var personal: PersonalNGrams? {
        get { decoder.personal }
        set { decoder.personal = newValue }
    }

    // MARK: What comes before

    /// The text before what is typed.
    public func setContext(_ text: String) {
        let version = decoder.personal?.version
        let isLarge = (tree?.nodeCount ?? 0) > Self.nodesKept
        guard text != context || !chosen.isEmpty || version != personalVersion || isLarge else { return }
        context = text
        chosen = ""
        personalVersion = version
        if let tree {
            let tokens = text.unicodeScalars.filter { !$0.properties.isWhitespace }.suffix(200).map { tree.model.token(of: $0) }
            readContext = Self.window(of: tokens, reading: readContext)
            tree.setContext(readContext)
        }
        setRoot()
    }

    /// Characters read that are kept, about 30 KB each: from one
    /// composition to the next, and while one goes on, which takes four or
    /// five for each key.
    private static let nodesKept = 300
    private static let mostNodes = 2000

    /// Reads other keys, or syllables typed whole, after the same text.
    func update(_ keys: [UInt8]) {
        makeRoom()
        decoder.update(keys)
    }

    func update(_ syllables: [TonedSyllable]) {
        makeRoom()
        decoder.update(syllables)
    }

    private func makeRoom() {
        guard let tree, tree.nodeCount >= Self.mostNodes else { return }
        tree.setContext(readContext)
        setRoot()
    }

    /// The end of `tokens` to read: from where the last context read began
    /// while that is not too far back, as text is typed at its end, so only
    /// what is new is read; otherwise the last `contextLength`.
    static func window(of tokens: [Int32], reading last: [Int32]) -> [Int32] {
        guard !last.isEmpty else { return Array(tokens.suffix(contextLength)) }
        let shortest = min(tokens.count, contextLength), longest = min(tokens.count, longestContext)
        for length in stride(from: longest, through: shortest, by: -1) {
            let window = tokens.suffix(length)
            if window.count >= last.count ? window.starts(with: last) : last.starts(with: window) { return Array(window) }
        }
        return Array(tokens.suffix(contextLength))
    }

    /// Words the user chose for the first keys typed.
    func setChosen(_ text: String) {
        guard text != chosen else { return }
        chosen = text
        setRoot()
    }

    private func setRoot() {
        var node = tree?.root
        if let tree, !chosen.isEmpty {
            for scalar in chosen.unicodeScalars { node = node.flatMap { tree.child(of: $0, tree.model.token(of: scalar)) } }
            tree.evaluate()
        }
        decoder.setRoot(node, text: (context + chosen).suffix(8))
    }

    // MARK: Measuring

    public struct Conversion {
        public var text: String
        /// Natural log probability by the model, and what its words cost.
        public var reading: Float
        public var cost: Float
    }

    /// The conversions of all of `keys`, best first.
    public func convert(_ keys: String, limit: Int = 12) -> [Conversion] {
        update(Array(keys.utf8))
        return decoder.sentences().prefix(limit).map { sentence in
            Conversion(text: text(of: sentence, endingAt: decoder.graph.end), reading: sentence.reading, cost: sentence.cost)
        }
    }

    func text(of sentence: SentenceDecoder.Sentence, endingAt end: Int) -> String {
        decoder.pieces(of: sentence, endingAt: end).map { decoder.text(of: $0.word) }.joined()
    }

    public var charactersRead: Int { tree?.nodesRun ?? 0 }

    /// Beam, sentences read and word weight.
    public func set(_ values: [Float]) {
        decoder.settings.beam = Int(values[0])
        decoder.settings.read = Int(values[1])
        decoder.settings.wordWeight = values[2]
    }
}
