import Foundation
import SuguCore
import SuguLM

/// What the engine reads from disk, once for the process.
public final class ChineseResources: Sendable {
    public let words: WordLexicon
    /// Nil when its file is missing or damaged, or was not asked for:
    /// sentences then go by the dictionary's frequencies alone.
    public let model: CharacterModel?
    /// The model's token for each of the dictionary's characters.
    let tokens: [Int32]

    public init(words: WordLexicon, model: CharacterModel?) {
        self.words = words
        self.model = model
        tokens = SentenceDecoder.tokens(of: words, in: model)
    }

    public convenience init(directory: URL, usesModel: Bool = true) throws {
        self.init(words: try WordLexicon(contentsOf: directory.appendingPathComponent(ChineseData.wordsFile)),
                  model: usesModel ? CharacterModel(contentsOf: directory.appendingPathComponent(ChineseData.modelFile)) : nil)
        // Reads the weights in from disk now rather than on the first key.
        if let model { TextTree(model: model, threads: 1).setContext([CharacterModel.unknownToken]) }
    }
}

/// Typed keys to Chinese text after a context: the decoder with its model
/// and dictionaries, for the engines and for measuring. All text is in
/// Simplified, the dictionary's script.
@MainActor
public final class ChineseConverter {
    /// Characters of context the model reads, as many as it learned from:
    /// fewer lose some of what came before, more are slower and no better.
    /// The context may grow to `longestContext` as text is committed,
    /// before it is cut to this again and read afresh.
    static let contextLength = 64
    static let longestContext = 96

    private(set) var decoder: SentenceDecoder
    private let resources: ChineseResources
    private let spellings: PinyinSpellings
    private let tree: TextTree?
    /// The text before the composition.
    private var context = ""
    /// The composition's own text before the keys read: words chosen, and
    /// a start already let go of.
    private var settled = ""
    /// What of `settled` the tree's root stands for already, besides the
    /// context.
    private var rooted = ""
    /// What the model has read of the text the root stands for.
    private var readContext: [Int32] = []
    /// The user's words from the next composition on.
    private var nextUserWords: WordLexicon??
    /// The user's n-grams as sentences were last scored with them.
    private var personalVersion: Int?

    public init(resources: ChineseResources, scheme: PinyinScheme = .fullPinyin, fuzzy: Set<FuzzyPinyin> = [], userWords: WordLexicon? = nil, threads: Int = 0) {
        self.resources = resources
        spellings = PinyinSpellings(syllabary: resources.words.syllabary, scheme: scheme, fuzzy: fuzzy)
        tree = resources.model.map { TextTree(model: $0, threads: threads) }
        decoder = SentenceDecoder(lexicons: [resources.words] + (userWords.map { [$0] } ?? []), tokens: [resources.tokens], spellings: spellings, tree: tree)
    }

    /// The user's own words, in the dictionary's syllables. A composition
    /// in progress keeps the old ones, which its candidates are made of.
    public func setUserWords(_ words: WordLexicon?, isComposing: Bool = false) {
        guard !isComposing else { return nextUserWords = .some(words) }
        nextUserWords = nil
        let last = decoder
        decoder = SentenceDecoder(lexicons: [resources.words] + (words.map { [$0] } ?? []), tokens: [resources.tokens], spellings: spellings, tree: tree)
        decoder.personal = last.personal
        decoder.settings = last.settings
        setRoot()
    }

    public var personal: PersonalNGrams? {
        get { decoder.personal }
        set { decoder.personal = newValue }
    }

    // MARK: What comes before

    /// Begins a composition after `text`.
    public func setContext(_ text: String) {
        if let nextUserWords { setUserWords(nextUserWords) }
        let version = decoder.personal?.version
        let isLarge = (tree?.nodeCount ?? 0) > Self.nodesKept
        guard text != context || !settled.isEmpty || version != personalVersion || isLarge else { return }
        context = text
        settled = ""
        personalVersion = version
        read("")
        setRoot()
    }

    /// The composition's text that the keys read next follow.
    func setSettled(_ text: String) {
        guard text != settled else { return }
        settled = text
        // Taken back, or grown too long for a path below the root. With much
        // read already there would soon be no room for more, and all of it
        // would be read once now and once again then.
        if !text.hasPrefix(rooted) || text.unicodeScalars.count - rooted.unicodeScalars.count > Self.longestPath || (tree?.nodeCount ?? 0) > Self.mostNodes / 2 { read(text) }
        setRoot()
    }

    /// Has the model read the context and `settled` as one text, which
    /// drops all it read after them.
    private func read(_ settled: String) {
        rooted = settled
        room = Self.mostNodes
        guard let tree else { return }
        let tokens = (context + settled).unicodeScalars.filter { !$0.properties.isWhitespace }.suffix(200).map { tree.model.token(of: $0) }
        readContext = Self.window(of: tokens, reading: readContext)
        tree.setContext(readContext)
    }

    /// Settled characters below the root, at most: with the context and as
    /// many keys as an engine converts at once, they fit in the positions
    /// the model has.
    private static let longestPath = 48

    /// Characters read that are kept, about 30 KB each: from one
    /// composition to the next, and while one goes on, which takes four or
    /// five for each key.
    private static let nodesKept = 300
    private static let mostNodes = 1500
    /// Those kept now. More than `mostNodes` when the keys being read need
    /// them: dropped, they would only be read again for the next key.
    private var room = mostNodes
    private var justMadeRoom = false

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
        guard let tree else { return }
        if justMadeRoom {
            justMadeRoom = false
            room = max(Self.mostNodes, 2 * tree.nodeCount)
        }
        guard tree.nodeCount >= room else { return }
        read(settled)
        setRoot()
        justMadeRoom = true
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

    private func setRoot() {
        var node = tree?.root
        let path = settled.unicodeScalars.dropFirst(rooted.unicodeScalars.count)
        if let tree, !path.isEmpty {
            for scalar in path { node = node.flatMap { tree.child(of: $0, tree.model.token(of: scalar)) } }
            tree.evaluate()
        }
        decoder.setRoot(node, text: (context + settled).suffix(8))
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
    /// Those kept, which take the memory.
    var charactersKept: Int { tree?.nodeCount ?? 0 }

    public func set(beam: Int, read: Int, wordWeight: Float) {
        decoder.settings.beam = beam
        decoder.settings.read = read
        decoder.settings.wordWeight = wordWeight
    }
}
