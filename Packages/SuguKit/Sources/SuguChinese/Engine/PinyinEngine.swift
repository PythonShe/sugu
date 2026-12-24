import Foundation
import SuguCore

/// Chinese typed in pinyin, on Sugu's own decoder. The keys stay as typed
/// while the candidates follow every one of them; a word chosen for the
/// first keys stands, and the rest converts after it.
@MainActor
public final class PinyinEngine: CompositionEngine {
    public let traits = EngineTraits(composition: .live, learnsCommits: true, takesSuguCandidates: true, readsContext: true)
    public private(set) var state = CompositionState.empty

    /// Converts candidates from Simplified to the script in use; nil leaves
    /// them.
    public var toScript: ((String) -> String)? {
        didSet {
            inScript = [:]
            refresh()
        }
    }
    /// Converts the text before the composition to Simplified, which the
    /// model reads best.
    public var toSimplified: ((String) -> String)?
    public var emoji: EmojiTable?

    private let converter: ChineseConverter
    private var decoder: SentenceDecoder { converter.decoder }
    /// Whether ; finishes a syllable in this layout.
    private let finals: Set<UInt8>

    private var keys: [UInt8] = []
    /// Keys before the caret. Those after it wait: candidates are for the
    /// keys up to the caret.
    private var caret = 0
    private var chosen: [Chosen] = []
    /// ⌫ right after a choice takes the choice back, not a key.
    private var justChose = false
    private var choices: [Choice] = []
    /// Where the words chosen end among the keys, which `choices` begin at.
    private var start: Int { chosen.last?.end ?? 0 }
    /// How many candidates are shown; more as the list is paged through.
    private var limit = PinyinEngine.initialLimit
    private var hasMore = false
    private var highlighted = 0
    /// Texts converted to the script in use, for the composition.
    private var inScript: [String: String] = [:]
    /// The start of a composition grown past `longest`, let go of, and all
    /// that was let go of in this one, as the dictionary writes it.
    private var overflow: Commit?
    private var passed = ""

    /// Keys converted together, some 25 syllables. Past that a composition
    /// commits its start, down to about `kept` keys, as a Zhuyin sentence
    /// does: each key would cost more than the last (a key held down types
    /// thirty a second).
    static let longest = 80
    private static let kept = 60

    private static let initialLimit = 60
    /// Sentences of several words offered after the first, and how much
    /// less likely than it they may be.
    private static let alternatives = 4
    private static let alternativeGap: Float = 6
    /// Longer words offered for keys that are only their beginning.
    private static let completions = 2
    private static let completionGap: Float = 2.25

    /// A word chosen for some of the keys.
    private struct Chosen {
        /// As the dictionary writes it.
        var word: String
        /// An emoji taken for it.
        var emoji: String?
        /// What was offered first for its keys, in the script in use.
        var offered: String
        /// What was offered first for all the keys from its first on, and
        /// where those ended.
        var offeredRest: (text: String, end: Int)
        /// The one character of it taken, its last or else its first.
        var takesLast: Bool?
        /// The keys it was typed by.
        var keys: Range<Int>
        var end: Int

        /// What the rest follows.
        var text: String { part(of: word) }

        func part(of word: String) -> String {
            guard let takesLast else { return word }
            return (takesLast ? word.last : word.first).map(String.init) ?? ""
        }
    }

    private struct Choice {
        var text: String
        /// An emoji offered for `text`.
        var emoji: String?
        /// The keys it stands for, from `start`.
        var length: Int
        /// Whether the keys are only its beginning.
        var isCompletion = false
    }

    public init(converter: ChineseConverter, scheme: PinyinScheme = .fullPinyin) {
        self.converter = converter
        finals = scheme.typesWithSemicolon ? [UInt8(ascii: ";")] : []
    }

    // MARK: CompositionEngine

    public func accepts(_ character: Character) -> Bool {
        if character.isASCIILowercaseLetter { return true }
        if character == "'" { return !state.isEmpty }
        // ; is punctuation unless a syllable waits for its final.
        guard let key = character.asciiValue, finals.contains(key), caret > start else { return false }
        return decoder.graph.isFinal(key, after: Array(keys[start..<caret]))
    }

    public func insert(_ text: String) {
        let typed = text.utf8.filter { $0 < 0x80 && $0 > 0x20 }
        keys.insert(contentsOf: typed, at: caret)
        caret += typed.count
        edited()
    }

    /// Commits the words chosen and the first of the rest; false when they
    /// cannot be read.
    private func letGoOfStart() -> Bool {
        read(keys[start..<(start + Self.longest)])
        guard let best = decoder.sentences().first else { return false }
        let pieces = decoder.pieces(of: best, endingAt: decoder.graph.end)
        // The first at least, however many keys it has.
        let going = pieces.prefix { $0.start < Self.longest - Self.kept }
        let text = going.map { decoder.text(of: $0.word) }.joined()
        var cut = start + going.last!.end
        while cut < caret, keys[cut] == SyllableGraph.separator { cut += 1 }
        // Only chosen words teach; the rest is a guess, not yet the user's.
        let head = Commit(text: shownBefore + inScript(text), reading: String(decoding: keys[..<cut], as: UTF8.self), clauses: clauses, mayBeWord: false)
        overflow = head.following(overflow)
        passed += chosen.map(\.text).joined() + text
        keys.removeFirst(cut)
        caret -= cut
        chosen = []
        return true
    }

    public func takeOverflow() -> Commit? {
        defer { overflow = nil }
        return overflow
    }

    public func deleteBackward() {
        if chosen.isEmpty ? caret == 0 : justChose || caret == start {
            reopen()
        } else {
            keys.remove(at: caret - 1)
            caret -= 1
            edited()
            // With nothing left to convert, the last choice is what stands
            // to be changed.
            if !chosen.isEmpty, start == keys.count { reopen() }
        }
    }

    public func deleteForward() {
        guard caret < keys.count else { return }
        keys.remove(at: caret)
        edited()
        if !chosen.isEmpty, start == keys.count { reopen() }
    }

    public func moveCaret(_ motion: CaretMotion) {
        switch motion {
        case .left where caret == start: reopen()
        case .left: caret -= 1
        case .right: caret = min(keys.count, caret + 1)
        case .start where caret == start:
            chosen = []
            caret = 0
        case .start: caret = start
        case .end: caret = keys.count
        }
        edited()
    }

    /// Candidates are live while typing; there is no separate conversion
    /// step.
    public func convert() -> Bool { !state.isEmpty }
    public func cancelConversion() {}
    public func moveFocus(forward: Bool) {}
    public func resizeFocus(by delta: Int) {}

    public func highlight(_ index: Int) {
        guard choices.indices.contains(index) else { return }
        highlighted = index
        state.highlightedIndex = index
    }

    public func loadCandidates(upTo index: Int) -> Bool {
        guard hasMore, index >= state.candidates.count else { return false }
        limit *= 2
        let highlighted = highlighted
        refresh()
        highlight(highlighted)
        return true
    }

    public func select(_ index: Int) -> SelectionResult { select(index, takesLast: nil) }

    public func select(_ index: Int, insteadOf suggestion: String?) -> SelectionResult { select(index, takesLast: nil, insteadOf: suggestion) }

    public func selectCharacter(_ index: Int, last: Bool) -> SelectionResult? { select(index, takesLast: last) }

    private func select(_ index: Int, takesLast: Bool?, insteadOf suggestion: String? = nil) -> SelectionResult {
        guard choices.indices.contains(index) else { return .continued }
        let choice = choices[index]
        let typed = start..<(start + choice.length)
        var end = typed.upperBound
        while end < keys.count, keys[end] == SyllableGraph.separator { end += 1 }
        chosen.append(Chosen(word: choice.text, emoji: takesLast == nil ? choice.emoji : nil, offered: offered(for: choice, first: suggestion),
                             offeredRest: (suggestion ?? inScript(choices[0].text), caret), takesLast: takesLast, keys: typed, end: end))
        if end == keys.count { return .committed(finish()) }
        // Keys after the caret waited for these.
        if end >= caret { caret = keys.count }
        justChose = true
        limit = Self.initialLimit
        refresh()
        return .continued
    }

    /// What was offered first for the keys of a choice, `first` when the
    /// list began with another text than the engine's. A word finished
    /// early is chosen over nothing.
    private func offered(for choice: Choice, first: String?) -> String {
        guard !choice.isCompletion, let best = decoder.sentences().first else { return inScript(choice.text) }
        let own = inScript(choices[0].text), first = first ?? own
        guard choice.length < choices[0].length else { return first }
        let pieces = decoder.pieces(of: best, endingAt: decoder.graph.end)
        if first == own, let last = pieces.firstIndex(where: { $0.end == choice.length }) {
            return inScript(pieces[...last].map { decoder.text(of: $0.word) }.joined())
        }
        // The choice ends inside a word: a character is a syllable.
        return String(first.prefix(choice.text.count))
    }

    public func commitConverted() -> Commit? {
        guard !keys.isEmpty else { return nil }
        while true {
            if choices.isEmpty {
                guard caret < keys.count else { return finish() }
                caret = keys.count
                refresh()
                if choices.isEmpty { return finish() }
            }
            if case .committed(let commit) = select(min(highlighted, choices.count - 1)) { return commit }
        }
    }

    public func commitRaw() -> Commit? {
        guard !keys.isEmpty else { return nil }
        let typed = String(decoding: keys, as: UTF8.self)
        let head = overflow
        clear()
        return Commit(text: typed, reading: typed).following(head)
    }

    public func clear() {
        keys = []
        caret = 0
        chosen = []
        choices = []
        justChose = false
        limit = Self.initialLimit
        highlighted = 0
        inScript = [:]
        overflow = nil
        passed = ""
        state = .empty
    }

    public func restore(reading: String) {
        clear()
        insert(reading)
    }

    public func setLeftContext(_ text: String) {
        converter.setContext(toSimplified?(text) ?? text)
    }

    // MARK: Composing

    /// The words chosen, and whatever keys are left as typed, as the commit
    /// that ends the composition.
    private func finish() -> Commit {
        let reading = String(decoding: keys, as: UTF8.self), rest = String(decoding: keys[start...], as: UTF8.self)
        // Words chosen one at a time are each a word; what they make up
        // together is not (but see `Commit.spelledOut`), nor is a character
        // taken from one.
        let isWord = chosen.count == 1 && rest.isEmpty && chosen[0].takesLast == nil
        var commit = Commit(text: shownBefore + rest, reading: reading, clauses: clauses, mayBeWord: isWord)
        if let first = chosen.first?.offeredRest, first.end == keys.count { commit.offered = first.text }
        let head = overflow
        clear()
        return commit.following(head)
    }

    /// The words chosen, in the script in use.
    private var shownBefore: String { chosen.map(shown).joined() }

    private var clauses: [Commit.Clause] {
        chosen.filter { $0.takesLast == nil }.map { choice in
            Commit.Clause(reading: String(decoding: keys[choice.keys], as: UTF8.self), text: shown(choice), chosenOver: choice.emoji == nil ? choice.offered : nil)
        }
    }

    private func shown(_ chosen: Chosen) -> String { chosen.emoji ?? chosen.part(of: inScript(chosen.word)) }

    /// Takes back the last word chosen, whose keys convert again.
    private func reopen() {
        guard let last = chosen.popLast() else { return }
        // The keys after it wait again only if they did before.
        caret = max(caret, last.end)
        // With too many to convert at once, the rest waits for this word.
        if caret - start > Self.longest { caret = last.end }
        edited()
    }

    private func edited() {
        justChose = false
        limit = Self.initialLimit
        refresh()
    }

    private func inScript(_ text: String) -> String {
        guard let toScript else { return text }
        if let known = inScript[text] { return known }
        let converted = toScript(text)
        inScript[text] = converted
        return converted
    }

    /// Reads keys after the words chosen; those that no syllable begins
    /// with, and any after them, are left out.
    private func read(_ typed: ArraySlice<UInt8>) {
        converter.setSettled(passed + chosen.map(\.text).joined())
        converter.update(Array(typed))
        var typed = typed
        while !decoder.graph.cost.isFinite, !typed.isEmpty {
            typed.removeLast()
            decoder.update(Array(typed))
        }
    }

    private func refresh() {
        guard !keys.isEmpty else {
            clear()
            return
        }
        while caret - start > Self.longest, letGoOfStart() {}
        // Keys that cannot be read are left as typed, after what could.
        read(keys[start..<min(caret, start + Self.longest)])
        let typed = decoder.graph.keys
        let conversions = decoder.sentences()
        // Two of the dictionary's words can be one in another script.
        var seen = Set<String>()
        choices = choices(from: conversions).filter { seen.insert($0.emoji ?? inScript($0.text)).inserted }
        highlighted = 0
        let candidates = choices.enumerated().map { Candidate(text: $1.emoji ?? inScript($1.text), source: .engine(index: $0)) }
        var segments: [CompositionSegment] = []
        let before = shownBefore, active = conversions.first.map(spaced) ?? String(decoding: typed, as: UTF8.self)
        let unread = String(decoding: keys[(start + typed.count)..<caret], as: UTF8.self), after = String(decoding: keys[caret...], as: UTF8.self)
        if !before.isEmpty { segments.append(CompositionSegment(before, role: .converted)) }
        if !(active + unread).isEmpty { segments.append(CompositionSegment(active + unread, role: .input)) }
        if !after.isEmpty { segments.append(CompositionSegment(after, role: .input)) }
        state = CompositionState(segments: segments, caret: before.count + active.count + unread.count, candidates: candidates,
                                 highlightedIndex: candidates.isEmpty ? nil : 0, phase: .composing, reading: String(decoding: keys, as: UTF8.self))
    }

    /// What to offer for the keys, in order: conversions of all of them,
    /// then words that begin them, the longest first; each emoji after the
    /// word that names it.
    private func choices(from conversions: [SentenceDecoder.Sentence]) -> [Choice] {
        hasMore = false
        guard let best = conversions.first else { return [] }
        let end = decoder.graph.end
        var texts: [Choice] = []
        var sentences = 0
        for conversion in conversions {
            if conversion.start > 0 {
                // Sentences are many and mostly much alike.
                guard sentences == 0 || (sentences <= Self.alternatives && conversion.score > best.score - Self.alternativeGap) else { continue }
            }
            sentences += 1
            texts.append(Choice(text: converter.text(of: conversion, endingAt: end), length: end))
        }
        let longer = decoder.completions(limit: Self.completions).filter { $0.score > best.score - Self.completionGap }
        texts.insert(contentsOf: longer.map { Choice(text: decoder.text(of: $0.word), length: end, isCompletion: true) }, at: 1)
        if texts.count < limit {
            texts += decoder.beginnings(limit: limit - texts.count).map { Choice(text: decoder.text(of: $0.word.word), length: $0.end) }
        }
        hasMore = texts.count >= limit
        var choices: [Choice] = [], seen = Set<String>()
        for choice in texts.prefix(limit) where seen.insert(choice.text).inserted {
            choices.append(choice)
            for emoji in emoji?.emoji(for: choice.text) ?? [] { choices.append(Choice(text: choice.text, emoji: emoji, length: choice.length)) }
        }
        return choices
    }

    /// The keys a conversion reads, with a space between syllables that no
    /// separator divides.
    private func spaced(_ conversion: SentenceDecoder.Sentence) -> String {
        let keys = decoder.graph.keys
        var breaks = Set<Int>()
        for piece in decoder.pieces(of: conversion, endingAt: decoder.graph.end) {
            breaks.formUnion(decoder.graph.ends(of: decoder.syllables(of: piece.word), from: piece.start, to: piece.end) ?? [piece.end])
        }
        var text = ""
        for (index, key) in keys.enumerated() {
            if breaks.contains(index), key != SyllableGraph.separator { text.append(" ") }
            text.unicodeScalars.append(Unicode.Scalar(key))
        }
        return text
    }
}
