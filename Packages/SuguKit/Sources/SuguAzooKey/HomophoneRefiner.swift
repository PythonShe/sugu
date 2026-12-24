import Foundation
internal import KanaKanjiConverterModuleWithDefaultDictionary
import SuguCore
import SuguLM

/// Rewrites words of a converted sentence as other spellings of the same
/// reading when the language model reads the result as more natural
/// (ADR 0005, decision 7). The converter proposes only its best few
/// sentences, so one that differs from them in a single word, 雪が for 行きが,
/// is often missing although the model would prefer it.
@MainActor
final class HomophoneRefiner {
    private let dictionary: DicdataStore
    /// Looks up spellings; separate from the converter that composes, whose
    /// lattice is reused from keystroke to keystroke.
    private let lookup: KanaKanjiConverter
    private let options: ConvertRequestOptions
    /// Spellings by reading, kept for the session: a lookup is a small
    /// conversion and costs most of a millisecond. Each holds dictionary
    /// entries, so fewer are kept than readings typed in a long session.
    private var spellings = GenerationalCache<String, [[DicdataElement]]>(limit: 2048)

    init(dictionary: DicdataStore, options: ConvertRequestOptions) {
        self.dictionary = dictionary
        lookup = KanaKanjiConverter(dicdataStore: dictionary)
        var options = options
        options.N_best = 10
        options.needTypoCorrection = false
        options.zenzaiMode = .off
        options.requireJapanesePrediction = false
        options.fullWidthRomanCandidate = false
        options.halfWidthKanaCandidate = false
        options.specialCandidateProviders = []
        options.textReplacer = .empty
        self.options = options
    }

    /// `sentence` with each content word replaced by the spelling of its
    /// reading that scores best, by the converter's cost of the words and
    /// their connections plus the model's log probability after `history`.
    /// Words from the user's dictionary and learned words stay, also where
    /// the converter spelled one out of several words.
    func refined(_ sentence: KanaKanjiConverterModule.Candidate, after history: String, model: BlendedLanguageModel) -> KanaKanjiConverterModule.Candidate {
        guard !sentence.data.isEmpty, sentence.data.map(\.word).joined() == sentence.text else { return sentence }
        var words: [DicdataElement] = []
        // Whether each word stands in for one of another class, which it is
        // only compared with spellings of its own classes, and with its
        // reading in kana: the same word, priced the same, so the model
        // alone decides (沢山 or たくさん).
        var standIns: [Bool] = []
        for element in sentence.data {
            let parts = split(element) ?? (elements: [element], standIn: false)
            words += parts.elements
            standIns += parts.elements.indices.map { parts.standIn && $0 > 0 }
        }
        let kept = userWordCharacters(in: sentence.text)
        // Where the word at `index` starts in `sentence.text`; words after
        // `index` are still the sentence's own.
        var start = 0
        var value = sentence.value
        var score = value + model.logProbability(of: words, after: history)
        var index = 0
        while index < words.count {
            let word = words[index]
            let span = start..<(start + word.word.count)
            start = span.upperBound
            guard Self.mayRespell(word), !kept.intersects(integersIn: span) else {
                index += 1
                continue
            }
            let previous = index > 0 ? words[index - 1].rcid : CIDData.BOS.cid
            let next = index + 1 < words.count ? words[index + 1].lcid : CIDData.EOS.cid
            let base = cost(of: [word], between: previous, and: next)
            // The model reads each character after the four before it, so a
            // spelling changes only its own characters' scores and those of
            // the four after it.
            let before = (history.isEmpty ? Self.start : history) + words[..<index].map(\.word).joined()
            let after = String(words[(index + 1)...].map(\.word).joined().prefix(model.order - 1))
            func local(_ words: [DicdataElement]) -> Float { model.logProbability(of: words, before: after, after: String(before.suffix(model.order - 1))) }
            let baseLocal = local([word])
            var choice: (elements: [DicdataElement], value: PValue, score: Float)?
            var candidates = spellings(of: word.ruby)
            // A typo correction the converter read the word through (げにん
            // as 原因) took this off its value; its other spellings come
            // from the same keys, so they pay it too.
            let penalty = min(0, word.adjust)
            if standIns[index] {
                let kana = WidthConversion.hiragana(word.ruby)
                candidates.append([DicdataElement(word: kana, ruby: word.ruby, lcid: word.lcid, rcid: word.rcid, mid: word.mid, value: word.value())])
            }
            for spelling in candidates where spelling.map(\.word).joined() != word.word {
                // What the converter makes of any kana says nothing against a
                // name it knows.
                if word.isWholeName, spelling.count == 1, spelling[0].isUnreadKana { continue }
                if standIns[index], spelling[0].lcid != word.lcid || spelling[spelling.count - 1].rcid != word.rcid { continue }
                let trialValue = value - base + cost(of: spelling, between: previous, and: next) + penalty
                let trialScore = score - value + trialValue - baseLocal + local(spelling)
                if trialScore > choice?.score ?? score { choice = (spelling, trialValue, trialScore) }
            }
            guard let choice else {
                index += 1
                continue
            }
            words.replaceSubrange(index...index, with: choice.elements)
            standIns.replaceSubrange(index...index, with: repeatElement(false, count: choice.elements.count))
            value = choice.value
            score = choice.score
            index += choice.elements.count
        }
        guard words.map(\.word).joined() != sentence.text else { return sentence }
        return KanaKanjiConverterModule.Candidate(text: words.map(\.word).joined(), value: value, composingCount: sentence.composingCount, lastMid: sentence.lastMid, data: words)
    }

    /// The model's start-of-text marker, before a sentence with nothing
    /// before it.
    private static let start = String(repeating: "\u{2}", count: 8)

    /// Texts of the user's dictionary and learned words.
    var userWords: Set<String> = [] {
        didSet { longestUserWord = userWords.map(\.count).max() ?? 0 }
    }
    private var longestUserWord = 0

    /// Character offsets of `text` inside a user word it contains.
    private func userWordCharacters(in text: String) -> IndexSet {
        var kept = IndexSet()
        guard longestUserWord > 0 else { return kept }
        let characters = Array(text)
        for start in characters.indices {
            for end in (start + 1)...min(characters.count, start + longestUserWord) where userWords.contains(String(characters[start..<end])) {
                kept.insert(integersIn: start..<end)
            }
        }
        return kept
    }

    /// A particle and the word after it as two elements, where the
    /// converter wrote them as one (を引き, が早い): the particle's class on
    /// the left and the word's on the right. The word is the dictionary's
    /// entry for its reading, so it is priced and respelled like any other;
    /// `standIn` when no entry ends in the element's class and one of
    /// another class takes its place (引き as a noun for the verb's stem).
    private func split(_ element: DicdataElement) -> (elements: [DicdataElement], standIn: Bool)? {
        guard Self.isFunctionWord(element.lcid), !Self.isFunctionWord(element.rcid), element.metadata.isEmpty else { return nil }
        let ruby = Array(element.ruby)
        let text = Array(element.word)
        guard ruby.count >= 3 else { return nil }
        for length in stride(from: min(3, ruby.count - 2), through: 1, by: -1) {
            let particleRuby = String(ruby[..<length])
            let particle = WidthConversion.hiragana(particleRuby)
            guard text.count > length, String(text[..<length]) == particle else { continue }
            let rest = String(text[length...])
            let entries = spellings(of: String(ruby[length...])).filter { $0.map(\.word).joined() == rest }
            let exact = entries.first { $0.last?.rcid == element.rcid }
            guard let word = exact ?? entries.first(where: { $0.count == 1 }) else { continue }
            let value = element.value() - word.map { $0.value() }.reduce(0, +)
            return ([DicdataElement(word: particle, ruby: particleRuby, cid: element.lcid, mid: element.mid, value: value)] + word, exact == nil)
        }
        return nil
    }

    /// Particles and auxiliaries, 147...554 in the dictionary's word classes.
    nonisolated static func isFunctionWord(_ cid: Int) -> Bool {
        (147...554).contains(cid)
    }

    /// Content words of two to six kana; particles and auxiliaries have no
    /// spellings worth a lookup.
    private static func mayRespell(_ word: DicdataElement) -> Bool {
        (2...6).contains(word.ruby.count) && word.metadata.isEmpty && !isFunctionWord(word.lcid)
    }

    /// The words' own costs and the connections into, between, and out of
    /// them, as the converter's lattice adds them.
    private func cost(of elements: [DicdataElement], between previous: Int, and next: Int) -> PValue {
        var total = dictionary.getCCValue(previous, elements[0].lcid) + dictionary.getCCValue(elements[elements.count - 1].rcid, next)
        for (offset, element) in elements.enumerated() {
            total += element.value()
            if offset > 0 { total += dictionary.getCCValue(elements[offset - 1].rcid, element.lcid) }
        }
        return total
    }

    /// Ways to write a reading (katakana) as one or more dictionary words.
    private func spellings(of ruby: String) -> [[DicdataElement]] {
        if let known = spellings.value(for: ruby) { return known }
        var text = ComposingText()
        text.insertAtCursorPosition(WidthConversion.hiragana(ruby), inputStyle: .direct)
        let result = lookup.requestCandidates(text, options: options)
        lookup.stopComposition()
        var seen = Set<[String]>()
        let found = (result.mainResults + result.firstClauseResults)
            .filter { !$0.data.isEmpty && $0.data.map(\.ruby).joined() == ruby && $0.data.map(\.word).joined() == $0.text }
            .map(\.data)
            .filter { seen.insert($0.map { "\($0.word)\t\($0.lcid)\t\($0.rcid)" }).inserted }
        spellings.insert(found, for: ruby)
        return found
    }
}

extension BlendedLanguageModel {
    /// The model's log probability of a sentence, names as below.
    @MainActor
    func logProbability(of sentence: KanaKanjiConverterModule.Candidate, after history: String) -> Float {
        guard sentence.data.map(\.word).joined() == sentence.text else { return logProbability(of: sentence.text, after: history) }
        return logProbability(of: sentence.data, after: history)
    }

    /// The model's log probability of a sentence's words, and of `following`
    /// after them. A name counts at least as much as its reading in kana:
    /// the model has read few names, and by their characters alone it would
    /// write most of them in kana, 今田美桜 as いまだみお. Between a name and its
    /// kana the converter's own cost decides.
    @MainActor
    func logProbability(of words: [DicdataElement], before following: String = "", after history: String) -> Float {
        let written = logProbability(of: words.map(\.word).joined() + following, after: history)
        guard words.contains(where: \.isWholeName) else { return written }
        func spelled(_ kana: (String) -> String) -> Float {
            logProbability(of: words.map { $0.isWholeName ? kana($0.ruby) : $0.word }.joined() + following, after: history)
        }
        return max(written, spelled { $0 }, spelled(WidthConversion.hiragana))
    }
}

extension DicdataElement {
    /// A person's full name, a title, or a name of another kind that is one
    /// word of the dictionary. In kanji, or in parts, エマ・ワトソン: those in
    /// Latin letters are mostly everyday words in another spelling, BBQ for
    /// バーベキュー, and many in katakana are too, アイマス for 会います.
    fileprivate var isWholeName: Bool {
        Self.wholeNames.contains(lcid) && word.unicodeScalars.contains { $0.properties.isIdeographic || $0 == "・" }
    }

    /// The reading itself, which the converter offers for whatever is typed
    /// and also calls a name.
    fileprivate var isUnreadKana: Bool {
        lcid == CIDData.固有名詞.cid && WidthConversion.hiragana(word) == WidthConversion.hiragana(ruby)
    }

    private static let wholeNames: Set<Int> = Set([CIDData.固有名詞, .人名一般, .固有名詞組織].map(\.cid))
}
