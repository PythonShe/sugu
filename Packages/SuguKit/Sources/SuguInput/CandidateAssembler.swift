import SuguCore
import SuguLearning

/// Builds the list the user sees from the engine's candidates plus Sugu's
/// own: learned and user words, computed candidates, and the typed letters
/// as Latin text. Also applies left-context ranking.
@MainActor
struct CandidateAssembler {
    var computed: ComputedCandidates
    var latin: LatinInference?
    var store: LearnedStore?

    struct Input {
        var mode: InputMode
        /// Whether the engine takes Sugu's candidates (not an expression).
        var includesSuguCandidates = true
        var state: CompositionState
        /// Text left of the caret whose words should rank first; empty for
        /// an engine that reads it itself.
        var context: String
        /// Space commits the engine's first candidate: the context brings
        /// words up behind it, as it does behind a conversion.
        var firstStays = false
        /// The engine has the user's words and ranks them itself
        /// (`EngineTraits.readsContext`).
        var ranksLearnedWords = false
        /// Text elsewhere in the field whose words should also rank first.
        var vocabulary = ""
        /// Rows per page, so the Latin candidate stays on the first page.
        var pageSize: Int
        /// The script Chinese is typed in, which learned words are shown in.
        var chineseScript: ChineseScript = .simplified
        /// Chinese text in the script in use (see `EngineSource`).
        var chineseText: (String) -> String? = { _ in nil }
        /// Whether Japanese names also offer their Chinese form.
        var offersChineseForms = false
        /// Katakana for foreign words typed in Japanese mode; nil when off.
        var foreignWords: ForeignWords?
    }

    /// Learned words brought up behind the first choice of an engine that
    /// ranks them itself: with time most characters of a reading are
    /// learned, and all of them would fill the page.
    private static let broughtUp = 2

    func assemble(_ input: Input) -> [Candidate] {
        let state = input.state
        guard input.includesSuguCandidates else { return state.candidates }
        var engine = state.candidates
        if !input.context.isEmpty || !input.vocabulary.isEmpty {
            let ranked = rerank(engine, context: input.context, vocabulary: input.vocabulary)
            engine = input.firstStays ? engine.prefix(1) + ranked.filter { $0 != engine[0] } : ranked
        }
        // Sugu's candidates replace the whole reading, so they only apply
        // while nothing in the composition has been converted yet.
        let wholeReading = !state.segments.contains { $0.role == .converted } && !state.reading.isEmpty
        guard wholeReading else { return engine }

        // In the script in use, as the engine gives its own candidates.
        var learned = (store?.lookup(state.reading, mode: input.mode) ?? []).map { word in
            (candidate: Candidate(text: store?.text(of: word, in: input.chineseScript) ?? word.shown, source: .learned), isEstablished: word.isEstablished,
             isAdded: word.pinned || word.kind == .user)
        }
        if input.ranksLearnedWords, !learned.isEmpty {
            // Where the engine put them stands, unless the user added them
            // or they are past its first page. Nothing here depends on how
            // much of its list is loaded, or the order would change as more
            // of it is.
            let offered = Set(engine.prefix(input.pageSize).map(\.text))
            learned.removeAll { !$0.isAdded && offered.contains($0.candidate.text) }
        }
        var computedCandidates = computed.candidates(for: state.reading, mode: input.mode)
        if input.mode == .chinese {
            computedCandidates = computedCandidates.map { candidate in
                var candidate = candidate
                candidate.text = input.chineseText(candidate.text) ?? candidate.text
                return candidate
            }
        }
        var latinFirst: Candidate?
        var latinLast: Candidate?
        if input.mode == .chinese, let latin, state.phase == .composing {
            let typed = state.reading
            let candidate = Candidate(text: typed, source: .latin)
            switch latin.placement(for: typed) {
            case .first: latinFirst = candidate
            case .last: latinLast = candidate
            }
        } else if input.mode == .japanese, let latin, state.phase == .composing, latin.isEnglishWord(state.typedText) {
            latinLast = Candidate(text: state.typedText, source: .latin)
        }

        let foreign = input.mode == .japanese && state.phase == .composing ? foreignCandidates(typed: state.typedText, in: input) : ForeignCandidates()

        var seen = Set<String>()
        var result: [Candidate] = []
        func append(_ candidate: Candidate) {
            if seen.insert(candidate.text).inserted { result.append(candidate) }
        }
        latinFirst.map(append)
        // Established words lead; a word chosen once follows the engine's
        // first choice (`LearnedWord.isEstablished`), as all but the words
        // the user added do where the engine ranks them itself.
        let leads = learned.map { input.ranksLearnedWords ? $0.isAdded : $0.isEstablished }
        zip(learned, leads).forEach { if $1 { append($0.candidate) } }
        foreign.established.forEach(append)
        foreign.leading.forEach(append)
        if let first = engine.first { append(first) }
        let following = zip(learned, leads).filter { !$1 }.map(\.0.candidate), broughtUp = input.ranksLearnedWords ? Self.broughtUp : following.count
        following.prefix(broughtUp).forEach(append)
        foreign.taught.forEach(append)
        computedCandidates.forEach(append)
        // Symbols by name come after the words of the same reading the
        // engine likes best (やじるし: 矢印, then →).
        let symbols = input.mode == .japanese ? JapaneseSymbolNames.symbols(for: state.reading).map { Candidate(text: $0, source: .computed) } : []
        engine.dropFirst().prefix(1).forEach(append)
        symbols.forEach(append)
        foreign.following.forEach(append)
        engine.dropFirst(2).prefix(input.pageSize).forEach(append)
        following.dropFirst(broughtUp).forEach(append)
        engine.dropFirst(2 + input.pageSize).forEach(append)
        // The best guess goes near the page's end, where the eye finds it
        // without it ever passing for the engine's choice.
        if let guess = foreign.guess, seen.insert(guess.text).inserted {
            result.insert(guess, at: min(result.count, max(1, input.pageSize - 2)))
        }
        foreign.otherGuesses.forEach(append)
        if let latinLast {
            if seen.insert(latinLast.text).inserted {
                result.insert(latinLast, at: min(result.count, max(1, input.pageSize - 1)))
            }
        }
        if input.mode == .japanese, input.offersChineseForms {
            result = withChineseForms(result, pageSize: input.pageSize, chineseText: input.chineseText, seen: &seen)
        }
        return result
    }

    /// A foreign word's candidates, by where they go in the list.
    private struct ForeignCandidates {
        /// Words the user chose under this spelling more than once.
        var established: [Candidate] = []
        /// Dictionary words that lead: the letters are not a Japanese word.
        var leading: [Candidate] = []
        /// Words chosen once, which follow the engine's first choice.
        var taught: [Candidate] = []
        /// Dictionary words that stay behind the ordinary conversions.
        var following: [Candidate] = []
        var guess: Candidate?
        var otherGuesses: [Candidate] = []
    }

    /// Spellings shorter than this are too often just the start of a Japanese
    /// word to lead the list.
    private static let leadingSpellingLength = 3

    private func foreignCandidates(typed: String, in input: Input) -> ForeignCandidates {
        guard let match = input.foreignWords?.match(typed: typed) else { return ForeignCandidates() }
        func candidate(_ text: String) -> Candidate { Candidate(text: text, source: .foreignWord(spelling: match.spelling)) }
        var result = ForeignCandidates()
        for word in store?.lookup(match.spelling, mode: input.mode) ?? [] {
            if word.isEstablished { result.established.append(candidate(word.shown)) } else { result.taught.append(candidate(word.shown)) }
        }
        let words = match.words.map(candidate)
        if match.alsoJapanese || match.spelling.count < Self.leadingSpellingLength {
            result.following = words
        } else {
            result.leading = words
        }
        result.guess = match.guesses.first.map(candidate)
        result.otherGuesses = match.guesses.dropFirst().map(candidate)
        return result
    }

    /// Puts the Chinese form of each name on the first page right after it
    /// (東京 → 东京), for writing about Japan in Chinese.
    private func withChineseForms(_ candidates: [Candidate], pageSize: Int, chineseText: (String) -> String?, seen: inout Set<String>) -> [Candidate] {
        var result: [Candidate] = []
        for (index, candidate) in candidates.enumerated() {
            result.append(candidate)
            guard index < pageSize, candidate.isProperNoun, let form = chineseText(candidate.text),
                  form != candidate.text, seen.insert(form).inserted else { continue }
            result.append(Candidate(text: form, annotation: candidate.annotation, source: .chineseForm))
        }
        return result
    }

    /// Moves candidates that already appear in the context or vocabulary
    /// ahead of the engine's first choice when they plausibly cover the same
    /// input (same length as the first candidate, two or more characters).
    func rerank(_ candidates: [Candidate], context: String, vocabulary: String = "") -> [Candidate] {
        guard let first = candidates.first, first.text.count >= 2 else { return candidates }
        func appears(_ text: String) -> Bool { context.contains(text) || vocabulary.contains(text) }
        let window = candidates.prefix(10)
        let hits = window.filter { $0.text.count == first.text.count && $0.text != first.text && appears($0.text) }
        guard !hits.isEmpty, !appears(first.text) else { return candidates }
        let hitTexts = Set(hits.map(\.text))
        return hits + candidates.filter { !hitTexts.contains($0.text) }
    }
}
