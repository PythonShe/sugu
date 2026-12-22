/// Makes text of syllables for `ZhuyinEngine`. A syllable is given as its
/// code, pinyin with the tone (`ni3`); text is in the script in use.
@MainActor
public protocol ZhuyinConverter: AnyObject {
    var script: ChineseScript { get set }
    /// Whether any character is read so.
    func reads(_ code: String) -> Bool
    /// The text before the composition that begins.
    func setContext(_ text: String)
    /// The syllables as a sentence that follows `settled`, the composition's
    /// own text before them; nil when one of them is none.
    func sentence(for codes: [String], after settled: String) -> String?
    /// The words that are read exactly so, best first; empty when only a
    /// sentence is.
    func words(for codes: [String], after settled: String) -> [String]
}

/// Chinese typed in Zhuyin, composed as Taiwanese input methods compose
/// (D-073): each syllable ends with its tone, the sentence stays converted
/// as it grows, and choosing a word at the caret fixes it while the
/// converter converts the rest around it.
@MainActor
public final class ZhuyinEngine: CompositionEngine {
    public let traits = EngineTraits(composition: .sentence, learnsCommits: true, takesSuguCandidates: false)
    public private(set) var state = CompositionState.empty

    public let converter: any ZhuyinConverter
    /// The toned syllables typed, and the text shown for each: one
    /// character as a rule, all of a word on its first syllable when the
    /// text does not split one per syllable.
    private var syllables: [Zhuyin.Syllable] = []
    private var texts: [String] = []
    /// Text typed as is, by position, where `syllables` has an empty
    /// syllable: punctuation and Latin letters stay in the sentence and
    /// split it into runs converted apart.
    private var literals: [String?] = []
    /// The syllable being typed, before the caret's syllable.
    private var pending = Zhuyin.Syllable()
    /// Position among the syllables.
    private var caret = 0
    /// Words the user chose, by the syllables they cover; only the runs
    /// between them are converted.
    private var fixed: [Fixed] = []
    /// The words offered at the caret while the candidate window is open,
    /// with the syllables each covers.
    private var choices: [Fixed] = []
    private var highlighted: Int?
    /// The last commit's choices and literals, for a commit taken back.
    private var lastCommit: (reading: String, syllables: [Zhuyin.Syllable], literals: [String?], fixed: [Fixed])?
    /// The start of a sentence grown past `longestSentence`, let go of.
    private var overflow: Commit?

    /// The user's words for a reading in codes (`ni3hao3`), best first and
    /// in the script in use: learned or added in Zhuyin, they lead the
    /// other words of their length at the caret.
    public var learnedWords: ((String) -> [String])?
    /// Text of this composition let go of already, which the rest follows.
    private var passed = ""

    /// Syllables converted together, and what they follow.
    private struct Run: Hashable {
        var codes: [String]
        var settled: String
    }
    /// The runs as last converted, so a key converts only the run it
    /// changes.
    private var converted: [Run: String?] = [:]

    private struct Fixed: Equatable {
        var range: Range<Int>
        var text: String
        /// What the sentence had there before the choice.
        var offered: String?

        func moved(by distance: Int) -> Fixed {
            Fixed(range: (range.lowerBound + distance)..<(range.upperBound + distance), text: text, offered: offered)
        }
    }

    /// Longest word offered at the caret, in syllables.
    private static let longestChoice = 6
    /// Syllables a sentence holds before its start is committed, as in
    /// McBopomofo; all of an unchosen run is converted again on each one.
    static let longestSentence = 20

    public init(converter: any ZhuyinConverter) {
        self.converter = converter
    }

    public func setScript(_ script: ChineseScript) {
        guard script != converter.script else { return }
        converter.script = script
        // Chosen words, and those offered, are in the old script; the
        // converter chooses afresh.
        fixed = []
        lastCommit = nil
        converted = [:]
        closeChoices()
        guard !syllables.isEmpty else { return }
        reconvert()
        update()
    }

    // MARK: CompositionEngine

    /// Symbols, and tones: one ends the pending syllable or, with none,
    /// changes the tone of the syllable before the caret (Space, the first
    /// tone, opens the candidate window there instead).
    public func accepts(_ character: Character) -> Bool {
        if Zhuyin.keyboard[character] != nil { return true }
        guard Zhuyin.toneKeys[character] != nil else { return false }
        return !pending.isEmpty || (character != " " && caret > 0)
    }

    public func insert(_ text: String) {
        closeChoices()
        for character in text {
            if let symbol = Zhuyin.keyboard[character] {
                pending.type(symbol)
            } else if let tone = Zhuyin.toneKeys[character] {
                if !pending.isEmpty { finishPending(tone) } else if character != " ", caret > 0 { retone(caret - 1, tone) }
            }
        }
        update()
    }

    /// Ends the pending syllable with `tone` when characters are read so;
    /// otherwise it stays pending, as in the standard input methods.
    private func finishPending(_ tone: Zhuyin.Tone) {
        var syllable = pending
        syllable.tone = tone
        guard let code = syllable.code, converter.reads(code) else { return }
        pending = Zhuyin.Syllable()
        add(syllable, literal: nil)
    }

    /// Ends the pending syllable with the first tone, then keeps `text`;
    /// false when the pending syllable cannot end.
    public func insertLiteral(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        closeChoices()
        if !pending.isEmpty { finishPending(.first) }
        guard pending.isEmpty else { return false }
        add(Zhuyin.Syllable(), literal: text)
        update()
        return true
    }

    private func add(_ syllable: Zhuyin.Syllable, literal: String?) {
        // Typing inside a chosen word undoes the choice.
        fixed.removeAll { $0.range.lowerBound < caret && caret < $0.range.upperBound }
        fixed = fixed.map { $0.range.lowerBound >= caret ? $0.moved(by: 1) : $0 }
        syllables.insert(syllable, at: caret)
        literals.insert(literal, at: caret)
        texts.insert(literal ?? "", at: caret)
        caret += 1
        reconvert()
        letGoOfStart()
    }

    /// Gives the syllable at `index` another tone when characters are read so.
    private func retone(_ index: Int, _ tone: Zhuyin.Tone) {
        guard literals[index] == nil else { return }
        var syllable = syllables[index]
        guard syllable.tone != tone else { return }
        syllable.tone = tone
        guard let code = syllable.code, converter.reads(code) else { return }
        syllables[index] = syllable
        fixed.removeAll { $0.range.contains(index) }
        reconvert()
    }

    /// Commits the start of a sentence past `longestSentence` syllables,
    /// not splitting a chosen word, while the caret is past it.
    private func letGoOfStart() {
        guard syllables.count > Self.longestSentence else { return }
        var cut = syllables.count - Self.longestSentence
        if let word = fixed.first(where: { $0.range.lowerBound < cut && cut < $0.range.upperBound }) { cut = word.range.upperBound }
        guard cut <= caret else { return }
        let head = 0..<cut
        // A guess, not yet the user's; only chosen words teach.
        var commit = self.commit(of: head)
        commit.mayBeWord = false
        overflow = commit.following(overflow)
        passed += commit.text
        syllables.removeSubrange(head)
        literals.removeSubrange(head)
        texts.removeSubrange(head)
        caret -= cut
        fixed = fixed.filter { $0.range.lowerBound >= cut }.map { $0.moved(by: -cut) }
        // What is left of a run cut in two stays as it was converted.
        let rest = 0..<min(literals.firstIndex { $0 != nil } ?? syllables.count, fixed.first?.range.lowerBound ?? syllables.count)
        if !rest.isEmpty, texts[rest].allSatisfy({ $0.count == 1 }) {
            converted[Run(codes: syllables[rest].compactMap(\.code), settled: passed)] = .some(text(of: rest))
        }
        reconvert()
    }

    public func clearPending() -> Bool {
        guard !pending.isEmpty else { return false }
        pending = Zhuyin.Syllable()
        update()
        return true
    }

    public func takeOverflow() -> Commit? {
        defer { overflow = nil }
        return overflow
    }

    public func deleteBackward() {
        closeChoices()
        if !pending.isEmpty {
            pending.deleteLast()
        } else if caret > 0 {
            removeSyllable(at: caret - 1)
            caret -= 1
            reconvert()
        }
        update()
    }

    public func deleteForward() {
        closeChoices()
        if pending.isEmpty, caret < syllables.count {
            removeSyllable(at: caret)
            reconvert()
        }
        update()
    }

    private func removeSyllable(at index: Int) {
        syllables.remove(at: index)
        literals.remove(at: index)
        texts.remove(at: index)
        fixed.removeAll { $0.range.contains(index) }
        fixed = fixed.map { $0.range.lowerBound > index ? $0.moved(by: -1) : $0 }
    }

    public func moveCaret(_ motion: CaretMotion) {
        guard pending.isEmpty else { return }
        closeChoices()
        switch motion {
        case .left: caret = max(0, caret - 1)
        case .right: caret = min(syllables.count, caret + 1)
        case .start: caret = 0
        case .end: caret = syllables.count
        }
        update()
    }

    /// Opens the candidate window on the words at the caret.
    @discardableResult public func convert() -> Bool {
        guard pending.isEmpty, !syllables.isEmpty else { return false }
        choices = words(at: caret)
        guard !choices.isEmpty else { return false }
        // The word shown there already, when it is among them.
        highlighted = choices.firstIndex { text(of: $0.range) == $0.text } ?? 0
        update()
        return true
    }

    public func cancelConversion() {
        closeChoices()
        update()
    }

    private func closeChoices() {
        choices = []
        highlighted = nil
    }

    public func moveFocus(forward: Bool) {}
    public func resizeFocus(by delta: Int) {}

    public func highlight(_ index: Int) {
        guard choices.indices.contains(index) else { return }
        highlighted = index
        update()
    }

    public func select(_ index: Int) -> SelectionResult {
        guard choices.indices.contains(index) else { return .continued }
        var choice = choices[index]
        let earlier = fixed.first { $0.range == choice.range }
        choice.offered = earlier?.offered ?? text(of: choice.range)
        fixed.removeAll { $0.range.overlaps(choice.range) }
        fixed.append(choice)
        fixed.sort { $0.range.lowerBound < $1.range.lowerBound }
        closeChoices()
        reconvert()
        update()
        return .continued
    }

    public func commitConverted() -> Commit? {
        if !pending.isEmpty { finishPending(.first) }
        guard !syllables.isEmpty else { return nil }
        if let highlighted, choices.indices.contains(highlighted) { _ = select(highlighted) }
        // Symbols that end no syllable go as written, and the commit
        // teaches nothing.
        if !pending.isEmpty {
            let text = texts.joined() + pending.symbols
            clear()
            return Commit(text: text, reading: text)
        }
        var commit = commit(of: syllables.indices)
        lastCommit = (commit.reading, syllables, literals, fixed)
        // Ending the pending syllable may have let go of the start.
        if let head = takeOverflow() {
            commit = commit.following(head)
            lastCommit = nil
        }
        clear()
        return commit
    }

    /// The text of `range`, read as its codes with its literals as typed,
    /// teaching the words chosen in it; the whole only without literals.
    private func commit(of range: Range<Int>) -> Commit {
        Commit(
            text: text(of: range),
            reading: reading(of: range),
            clauses: fixed.filter { $0.range.upperBound <= range.upperBound && $0.range.lowerBound >= range.lowerBound }
                .map { Commit.Clause(reading: reading(of: $0.range), text: $0.text, chosenOver: $0.offered) },
            mayBeWord: literals[range].allSatisfy { $0 == nil }
        )
    }

    /// The syllables as written in Bopomofo, which teaches nothing.
    public func commitRaw() -> Commit? {
        guard !state.isEmpty else { return nil }
        let raw = syllables.indices.map { literals[$0] ?? syllables[$0].text }.joined() + pending.symbols
        clear()
        return Commit(text: raw, reading: raw)
    }

    public func clear() {
        overflow = nil
        passed = ""
        converted = [:]
        syllables = []
        literals = []
        texts = []
        pending = Zhuyin.Syllable()
        caret = 0
        fixed = []
        closeChoices()
        state = .empty
    }

    /// Restores a reading written as codes (`ni3hao3`), any literals as
    /// typed, with the choices it was committed with when it is the last
    /// commit.
    public func restore(reading: String) {
        clear()
        if let lastCommit, lastCommit.reading == reading {
            (syllables, literals, fixed) = (lastCommit.syllables, lastCommit.literals, lastCommit.fixed)
        } else {
            guard let restored = Zhuyin.syllables(ofCodes: reading) else { return }
            syllables = restored
            literals = Array(repeating: nil, count: restored.count)
        }
        texts = Array(repeating: "", count: syllables.count)
        caret = syllables.count
        reconvert()
        update()
    }

    public func setLeftContext(_ text: String) {
        converter.setContext(text)
        converted = [:]
    }

    // MARK: Conversion

    private func reading(of range: some Sequence<Int>) -> String {
        range.compactMap { literals[$0] ?? syllables[$0].code }.joined()
    }

    private func text(of range: Range<Int>) -> String {
        texts[range].joined()
    }

    /// Converts every run of syllables between the chosen words and the
    /// literals.
    private func reconvert() {
        let last = converted
        converted = [:]
        var start = 0
        let literalSpans = literals.indices.compactMap { index in literals[index].map { Fixed(range: index..<(index + 1), text: $0) } }
        let spans = (fixed + literalSpans).sorted { $0.range.lowerBound < $1.range.lowerBound }
        for span in spans + [Fixed(range: syllables.count..<syllables.count, text: "")] {
            if start < span.range.lowerBound { convertRun(start..<span.range.lowerBound, unlessIn: last) }
            place(span.text, in: span.range)
            start = span.range.upperBound
        }
    }

    private func convertRun(_ range: Range<Int>, unlessIn last: [Run: String?]) {
        func sentence(_ range: Range<Int>) -> String? {
            let run = Run(codes: syllables[range].compactMap(\.code), settled: passed + text(of: 0..<range.lowerBound))
            let sentence = last[run] ?? converter.sentence(for: run.codes, after: run.settled)
            converted[run] = .some(sentence)
            return sentence
        }
        if let sentence = sentence(range), sentence.count == range.count {
            place(sentence, in: range)
            return
        }
        // Text that does not split one character per syllable goes
        // syllable by syllable.
        for index in range { place(sentence(index..<(index + 1)) ?? syllables[index].text, in: index..<(index + 1)) }
    }

    private func place(_ text: String, in range: Range<Int>) {
        guard !range.isEmpty else { return }
        let characters = Array(text)
        if characters.count == range.count {
            for (offset, character) in characters.enumerated() { texts[range.lowerBound + offset] = String(character) }
        } else {
            texts[range.lowerBound] = text
            for index in range.dropFirst() { texts[index] = "" }
        }
    }

    /// The dictionary's words and the user's that end at `position`, or
    /// start there at the start of the composition; the longest first.
    private func words(at position: Int) -> [Fixed] {
        var result: [Fixed] = []
        // Words stop at literals.
        let reach = position == 0
            ? (literals.firstIndex { $0 != nil } ?? syllables.count)
            : position - ((literals[..<position].lastIndex { $0 != nil }).map { $0 + 1 } ?? 0)
        let longest = min(Self.longestChoice, reach)
        guard longest > 0 else { return [] }
        for length in stride(from: longest, through: 1, by: -1) {
            let range = position == 0 ? 0..<length : (position - length)..<position
            let learned = (learnedWords?(reading(of: range)) ?? []).filter { $0.count == length }
            let words = converter.words(for: syllables[range].compactMap(\.code), after: passed + text(of: 0..<range.lowerBound))
                .filter { $0.count == length && $0.allSatisfy(\.isHan) && !learned.contains($0) }
            result += (learned + words).map { Fixed(range: range, text: $0) }
        }
        return result
    }

    // MARK: State

    private func update() {
        guard !syllables.isEmpty || !pending.isEmpty else {
            state = .empty
            return
        }
        var segments: [CompositionSegment] = []
        func add(_ text: String, _ role: CompositionSegment.Role) {
            if !text.isEmpty { segments.append(CompositionSegment(text, role: role)) }
        }
        let shownCaret: Int
        var candidates: [Candidate] = []
        if let highlighted, choices.indices.contains(highlighted) {
            let choice = choices[highlighted]
            add(text(of: 0..<choice.range.lowerBound), .converted)
            add(choice.text, .focused)
            add(text(of: choice.range.upperBound..<syllables.count), .converted)
            shownCaret = text(of: 0..<choice.range.lowerBound).count + choice.text.count
            candidates = choices.enumerated().map { Candidate(text: $0.element.text, source: .engine(index: $0.offset)) }
        } else {
            let before = text(of: 0..<caret)
            add(before, .converted)
            add(pending.symbols, .input)
            add(text(of: caret..<syllables.count), .converted)
            shownCaret = before.count + pending.symbols.count
        }
        state = CompositionState(
            segments: segments,
            caret: shownCaret,
            candidates: candidates,
            highlightedIndex: highlighted,
            phase: highlighted == nil ? .composing : .converting,
            reading: reading(of: syllables.indices)
        )
    }
}
