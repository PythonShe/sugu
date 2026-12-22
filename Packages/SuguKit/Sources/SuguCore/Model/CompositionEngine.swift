/// Caret motions inside a composition.
public enum CaretMotion: Sendable {
    case left, right, start, end
}

/// The result of choosing a candidate.
public enum SelectionResult: Sendable, Equatable {
    /// Part of the input was fixed; the composition continues.
    case continued
    /// The whole composition is done; `text` goes to the document.
    case committed(Commit)
}

/// Text leaving a composition, with what was typed to produce it.
public struct Commit: Sendable, Equatable {
    public var text: String
    public var reading: String
    /// The reading as far as it was typed, where the text reads further (a
    /// prediction): what undoing goes back to.
    public var typedReading: String?
    /// Clause-level pairs (reading → text) when the engine knows them; used
    /// for learning. Empty when only the whole commit is known.
    public var clauses: [Clause]
    /// Whether the whole commit may be learned as a word; not when it holds
    /// text typed as is, such as punctuation in a Zhuyin sentence.
    public var mayBeWord: Bool
    /// The text Sugu typed just before this commit, up to a few characters,
    /// which the commit's n-grams are learned after (D-079); nil when they
    /// are not learned. Never text read from the document.
    public var context: String?
    /// What Sugu offered first for all of it, when the engine knows.
    public var offered: String?

    public struct Clause: Sendable, Equatable {
        public var reading: String
        public var text: String
        /// What Sugu offered first, where the user chose `text` instead.
        public var chosenOver: String?
        public init(reading: String, text: String, chosenOver: String? = nil) {
            self.reading = reading
            self.text = text
            self.chosenOver = chosenOver == text ? nil : chosenOver
        }
    }

    public init(text: String, reading: String, clauses: [Clause] = [], mayBeWord: Bool = true) {
        self.text = text
        self.reading = reading
        self.clauses = clauses
        self.mayBeWord = mayBeWord
    }

    /// Longest word taken for one spelled out in single characters.
    static let longestSpelledOut = 6

    /// The whole as one word, when each character was chosen by itself and
    /// Sugu had offered another for one of them: how a name no dictionary
    /// has is typed.
    public var spelledOut: Clause? {
        guard (2...Self.longestSpelledOut).contains(clauses.count),
              clauses.allSatisfy({ $0.text.count == 1 && $0.text.allSatisfy(\.isHan) }), clauses.contains(where: { $0.chosenOver != nil }),
              clauses.map(\.text).joined() == text else { return nil }
        return Clause(reading: reading, text: text, chosenOver: offered ?? clauses.map { $0.chosenOver ?? $0.text }.joined())
    }

    /// This commit with the start of its composition, which was let go of
    /// (`CompositionEngine.takeOverflow`).
    public func following(_ head: Commit?) -> Commit {
        guard let head else { return self }
        return Commit(text: head.text + text, reading: head.reading + reading, clauses: head.clauses + clauses, mayBeWord: false)
    }
}

/// How an engine composes, which decides how the input session binds keys
/// and treats what it commits.
public struct EngineTraits: Sendable, Equatable {
    public enum Composition: Sendable, Equatable {
        /// Candidates are live while typing and the first is chosen by
        /// default (pinyin, expressions).
        case live
        /// Typing shows predictions and Space converts in a phase of its
        /// own, clause by clause (Japanese).
        case staged
        /// The whole input stays converted as it is typed, and the
        /// candidate window opens on the words at the caret (Zhuyin).
        case sentence
    }

    public var composition: Composition
    /// Commits teach the learned store and ⌃⌫ can take them back into the
    /// engine.
    public var learnsCommits: Bool
    /// Sugu adds its own candidates (learned, computed, Latin) to the
    /// engine's.
    public var takesSuguCandidates: Bool
    /// The composition stands for text already in the document (a selection
    /// being translated): Esc puts it back as it was.
    public var revisesText: Bool
    /// The engine's own order already takes in the text before the
    /// composition and the words the user chose before.
    public var readsContext: Bool

    public init(composition: Composition, learnsCommits: Bool, takesSuguCandidates: Bool, revisesText: Bool = false, readsContext: Bool = false) {
        self.composition = composition
        self.learnsCommits = learnsCommits
        self.takesSuguCandidates = takesSuguCandidates
        self.revisesText = revisesText
        self.readsContext = readsContext
    }
}

/// One language engine driving one composition. Implementations own the raw
/// input and conversion state; Sugu's input session owns key bindings,
/// modes, punctuation, and candidates that do not come from the engine.
@MainActor
public protocol CompositionEngine: AnyObject {
    var traits: EngineTraits { get }
    var state: CompositionState { get }

    /// Characters this engine accepts as input in the current state.
    func accepts(_ character: Character) -> Bool
    func insert(_ text: String)
    func deleteBackward()
    func deleteForward()
    func moveCaret(_ motion: CaretMotion)

    /// Enters the converting phase. Returns false if there is nothing to
    /// convert.
    @discardableResult func convert() -> Bool
    /// Leaves the converting phase, back to plain input.
    func cancelConversion()
    func highlight(_ index: Int)
    /// Adds candidates to the end of the list until it holds the one at
    /// `index`; false when there are no more.
    func loadCandidates(upTo index: Int) -> Bool
    func select(_ index: Int) -> SelectionResult
    /// Chooses where the list began with `suggestion`, which need not be
    /// the engine's own first; nil when it did.
    func select(_ index: Int, insteadOf suggestion: String?) -> SelectionResult
    /// The input the field goes on with when the candidate at `index` is
    /// chosen while typing; empty when the candidate takes all of it.
    func rest(after index: Int) -> String
    /// Chooses only the first or last character of a word; nil when the
    /// engine does not.
    func selectCharacter(_ index: Int, last: Bool) -> SelectionResult?
    /// Moves the focus to the neighboring clause (Japanese).
    func moveFocus(forward: Bool)
    /// Grows or shrinks the focused clause by one character (Japanese).
    func resizeFocus(by delta: Int)

    /// Commits what is shown: converted clauses, or the best conversion.
    func commitConverted() -> Commit?
    /// Commits the reading as typed: letters for Chinese, kana for Japanese.
    func commitRaw() -> Commit?
    func clear()
    /// Starts a composition from a reading, as after undo-after-commit.
    func restore(reading: String)
    /// Committed text left of the caret, to inform ranking.
    func setLeftContext(_ text: String)
    /// Drops input not yet part of the composition's text (a half-typed
    /// Zhuyin syllable); false when there is none.
    func clearPending() -> Bool
    /// Text the composition let go of from its start (a long sentence), to
    /// commit while the rest composes on.
    func takeOverflow() -> Commit?
    /// Puts text typed as is (punctuation, a Latin letter) into the
    /// composition at the caret; false when the engine does not keep it.
    func insertLiteral(_ text: String) -> Bool
}

extension CompositionEngine {
    public func loadCandidates(upTo index: Int) -> Bool { false }
    public func select(_ index: Int, insteadOf suggestion: String?) -> SelectionResult { select(index) }
    public func rest(after index: Int) -> String { "" }
    public func selectCharacter(_ index: Int, last: Bool) -> SelectionResult? { nil }
    public func clearPending() -> Bool { false }
    public func takeOverflow() -> Commit? { nil }
    public func insertLiteral(_ text: String) -> Bool { false }
}
