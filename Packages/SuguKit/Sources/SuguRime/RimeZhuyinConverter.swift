import SuguCore

/// Zhuyin syllables converted by librime, which reads each as pinyin with
/// its tone and never sees Bopomofo, and respelled as for pinyin where the
/// characters that change are librime's under their tones.
@MainActor
public final class RimeZhuyinConverter: ZhuyinConverter {
    private let session: RimeSession
    /// librime's sentences by input, for the session: a choice or a new
    /// syllable reconverts only the run it changed.
    private var sentences = GenerationalCache<String, String>(limit: 512)
    /// Tells words from librime's sentences and respells them.
    public var respelling: ChineseRespelling? {
        didSet { respelled.removeAll() }
    }
    /// Respelled sentences by input and the text before them.
    private var respelled = GenerationalCache<String, String>(limit: 512)

    private static let singleCharacterLimit = 120
    private static let wordLimit = 20

    public init(runtime: RimeRuntime, script: ChineseScript = .simplified) {
        session = RimeSession(runtime: runtime, script: script)
    }

    // MARK: ZhuyinConverter

    public var script: ChineseScript {
        get { session.script }
        set {
            session.script = newValue
            sentences.removeAll()
        }
    }

    public func open() -> Bool { session.open() }

    public func reloadUserWords() -> Bool {
        session.destroy()
        sentences.removeAll()
        return session.open()
    }

    public func reads(_ code: String) -> Bool { sentence(for: code) != nil }

    public func sentence(for codes: [String], after context: String) -> String? {
        guard let sentence = sentence(for: Self.input(codes)) else { return nil }
        return sentence.count == codes.count ? respell(sentence, codes: codes, after: context) ?? sentence : sentence
    }

    public func words(for codes: [String], after context: String) -> [String] {
        session.clearComposition()
        session.setInput(Self.input(codes))
        defer { session.clearComposition() }
        let found = session.candidates(limit: codes.count == 1 ? Self.singleCharacterLimit : Self.wordLimit)
            .map(\.text).filter { $0.count == codes.count && $0.allSatisfy(\.isHan) }
        // librime makes a sentence only where no word covers all the
        // syllables, and then offers it alone.
        if codes.count > 1, found.count == 1, !isWord(found[0], readAs: Self.toneless(codes)) { return [] }
        return found
    }

    public func finish() { session.clearComposition() }

    /// The codes as librime reads them, split where the syllables are.
    private static func input(_ codes: [String]) -> String { codes.joined(separator: "'") }

    private static func toneless(_ codes: [String]) -> [String] {
        codes.compactMap { Zhuyin.syllables(ofCodes: $0)?.first?.pinyin }
    }

    private func sentence(for input: String) -> String? {
        if let known = sentences.value(for: input) { return known }
        guard let sentence = session.sentence(for: input) else { return nil }
        sentences.insert(sentence, for: input)
        return sentence
    }

    /// librime's sentence respelled where the model reads another spelling
    /// of its toneless syllables as clearly better and every character it
    /// changes is librime's under its tone. A sentence in another script
    /// is respelled in Simplified, and only the characters that changed
    /// are converted back.
    private func respell(_ sentence: String, codes: [String], after before: String) -> String? {
        guard let respelling, codes.count > 1 else { return nil }
        let context = String(before.suffix(respelling.respeller.contextLength))
        let key = Self.input(codes) + "\t" + context
        if let known = respelled.value(for: key) { return known.isEmpty ? nil : known }
        let result = respelling.respelled(sentence, readings: [Self.toneless(codes)], after: context, script: session.script)
            .flatMap { candidate -> String? in
                let new = Array(candidate), old = Array(sentence)
                guard new.count == old.count else { return nil }
                return new.indices.allSatisfy { new[$0] == old[$0] || types(new[$0], as: codes[$0]) } ? candidate : nil
            }
        respelled.insert(result ?? "", for: key)
        return result
    }

    /// Whether librime offers `character` for a syllable with its tone.
    private func types(_ character: Character, as code: String) -> Bool {
        session.clearComposition()
        session.setInput(code)
        defer { session.clearComposition() }
        return session.candidates(limit: Self.singleCharacterLimit).contains { $0.text == String(character) }
    }

    private func isWord(_ text: String, readAs syllables: [String]) -> Bool {
        respelling?.knows(text, readAs: syllables) ?? true
    }

    // MARK: Reconversion

    /// Codes that type `text`, read as toneless `syllables`, one per
    /// character, with the tones librime has for its words: a word of two
    /// or three characters takes the tones under which librime offers it
    /// whole, its later characters perhaps in the neutral tone (谢谢 xie4
    /// xie5); any other character the tone under which librime ranks it
    /// highest. Nil when a character is under none. Not while composing.
    public func codes(typing text: String, readAs syllables: [String]) -> String? {
        let characters = Array(text).map(String.init)
        guard characters.count == syllables.count, session.open() else { return nil }
        defer { session.clearComposition() }
        /// Where librime offers `text` for `codes`, and whether it is
        /// surely a word under those tones: librime's sentence comes
        /// alone at its length, so two or more there are all words.
        func rank(of text: String, typedAs codes: [String]) -> (rank: Int, sure: Bool)? {
            session.clearComposition()
            session.setInput(codes.joined(separator: "'"))
            let candidates = session.candidates(limit: codes.count == 1 ? Self.singleCharacterLimit : Self.wordLimit)
            guard let rank = candidates.firstIndex(where: { $0.text == text }) else { return nil }
            let sure = codes.count == 1 || candidates.filter { $0.text.count == codes.count }.count > 1
            if !sure, !isWord(text, readAs: Self.toneless(codes)) { return nil }
            return (rank, sure)
        }
        // Each character's tones, the likeliest first.
        var tones: [[String]] = []
        for (character, syllable) in zip(characters, syllables) {
            let ranked = Zhuyin.Tone.allCases.compactMap { tone -> (code: String, rank: Int)? in
                let code = syllable + String(tone.rawValue)
                guard Zhuyin.syllables(ofCodes: code) != nil, let found = rank(of: character, typedAs: [code]) else { return nil }
                return (code, found.rank)
            }.sorted { ($0.rank, $0.code.hasSuffix("5") ? 1 : 0, $0.code) < ($1.rank, $1.code.hasSuffix("5") ? 1 : 0, $1.code) }
            guard !ranked.isEmpty else { return nil }
            tones.append(ranked.map(\.code))
        }
        var codes: [String] = []
        var index = 0
        while index < characters.count {
            var best: (codes: [String], score: [Int])?
            for length in [3, 2] where index + length <= characters.count {
                let range = index..<(index + length)
                // The two likeliest tones of each, and the neutral after the first.
                var options: [[String]] = [[]]
                for position in range {
                    var choices = Array(tones[position].prefix(2))
                    let neutral = syllables[position] + String(Zhuyin.Tone.neutral.rawValue)
                    if position > index, !choices.contains(neutral), Zhuyin.syllables(ofCodes: neutral) != nil { choices.append(neutral) }
                    options = options.flatMap { prefix in choices.map { prefix + [$0] } }
                }
                let word = characters[range].joined()
                // A sure word first, then librime's rank, then fewer neutral tones.
                for option in options {
                    guard let found = rank(of: word, typedAs: option) else { continue }
                    let score = [found.sure ? 0 : 1, found.rank, option.filter { $0.hasSuffix("5") }.count]
                    if let best, best.score.lexicographicallyPrecedes(score) || best.score == score { continue }
                    best = (option, score)
                }
                if best != nil { break }
            }
            if let best {
                codes += best.codes
                index += best.codes.count
            } else {
                codes.append(tones[index][0])
                index += 1
            }
        }
        return codes.joined()
    }
}

extension ZhuyinEngine {
    /// Zhuyin converted by librime.
    public convenience init(runtime: RimeRuntime, script: ChineseScript = .simplified) {
        self.init(converter: RimeZhuyinConverter(runtime: runtime, script: script))
    }
}

extension ZhuyinEngine: ChineseEngine {
    @discardableResult public func openSession() -> Bool { converter.open() }
    public func reloadUserDictionary() -> Bool { reloadUserWords() }
    public var respelling: ChineseRespelling? {
        get { (converter as? RimeZhuyinConverter)?.respelling }
        set { (converter as? RimeZhuyinConverter)?.respelling = newValue }
    }
}
