/// Finds the dictionary words that stretches of the keys type, by following
/// the syllable graph through the lexicons' tables. Like the graph, it
/// keeps what it found for the keys already typed.
final class WordMatcher {
    /// A word of one of the lexicons.
    struct Word {
        var lexicon: UInt8
        var length: UInt8
        var index: UInt32
        /// Its own cost and that of reading the keys as it.
        var cost: Float
        var readingCost: Float
    }

    /// Words of one length that agree with the syllables read so far.
    private struct Run {
        var lexicon: UInt8
        var length: UInt8
        /// Whether they also agree with each other on all of them. They do
        /// not when the last was an abbreviation.
        var isSettled: Bool
        var words: Range<Int>
    }

    /// The words that begin with one reading of the keys between two
    /// boundaries, whole or longer.
    private struct Match {
        var depth: Int
        var cost: Float
        var runs: [Run]
    }

    /// The matches from one boundary, by where they end.
    private struct Frontier {
        var start: Int
        var matches: [[Match]]
        var reached: Int { start + matches.count - 1 }
    }

    let lexicons: [WordLexicon]
    private var frontiers: [Int: Frontier] = [:]
    private let whole: Match

    /// Runs a match may hold: only initials alone divide the words into
    /// this many.
    private static let maximumRuns = 4096
    /// Words looked through for the likeliest of those that match initials.
    private static let maximumScan = 30_000

    init(lexicons: [WordLexicon]) {
        self.lexicons = lexicons
        whole = Match(depth: 0, cost: 0, runs: lexicons.enumerated().flatMap { index, lexicon in
            lexicon.tables.filter { $0.count > 0 }.map { Run(lexicon: UInt8(index), length: UInt8($0.length), isSettled: true, words: 0..<$0.count) }
        })
    }

    /// Forgets everything past the first `shared` keys.
    func truncate(to shared: Int) {
        frontiers = frontiers.compactMapValues { frontier in
            guard frontier.start <= shared else { return nil }
            var frontier = frontier
            frontier.matches.removeSubrange(min(frontier.matches.count, shared - frontier.start + 1)...)
            return frontier
        }
    }

    // MARK: Lookup

    /// The likeliest `limit` words the keys between two boundaries type.
    /// With `isLast`, those from `start` to the last key.
    func words(from start: Int, to end: Int, in graph: SyllableGraph, isLast: Bool = false, limit: Int) -> [Word] {
        var found = Best(limit: limit)
        for match in matches(from: start, to: end, in: graph, isLast: isLast) {
            for run in match.runs where Int(run.length) == match.depth { collect(run, of: match, tones: graph.syllables.dropFirst(start), scanning: Self.maximumScan, into: &found) }
        }
        return found.words()
    }

    /// Words that begin with all the keys from `start` and go on, by up to
    /// `beyond` syllables.
    func completions(from start: Int, in graph: SyllableGraph, beyond: Int, scanning maximum: Int, limit: Int) -> [Word] {
        var found = Best(limit: limit)
        for match in matches(from: start, to: graph.end, in: graph, isLast: true) {
            for run in match.runs where Int(run.length) > match.depth && Int(run.length) <= match.depth + beyond {
                // Words that go on differ in what follows, so none of
                // their order helps: only few enough to look at each.
                guard run.words.count <= maximum else { continue }
                collect(Run(lexicon: run.lexicon, length: run.length, isSettled: false, words: run.words), of: match, tones: [], scanning: maximum, into: &found)
            }
        }
        return found.words()
    }

    private func collect(_ run: Run, of match: Match, tones: ArraySlice<TonedSyllable>, scanning maximum: Int, into found: inout Best) {
        let lexicon = lexicons[Int(run.lexicon)], table = lexicon.tables[Int(run.length) - 1]
        var taken = 0
        for word in run.words.prefix(maximum) {
            let cost = table.cost(word)
            if cost + match.cost >= found.worst {
                // Settled words come in order of cost.
                if run.isSettled { break }
                continue
            }
            var readingCost = match.cost
            if !tones.isEmpty {
                guard let cost = Self.cost(ofReading: word, of: table, in: lexicon, with: tones) else { continue }
                readingCost += cost
            }
            found.add(Word(lexicon: run.lexicon, length: run.length, index: UInt32(word), cost: cost, readingCost: readingCost))
            taken += 1
            if run.isSettled, taken == found.limit { break }
        }
    }

    /// What a word costs when read with these tones; nil when it is not.
    /// A character the dictionary has in the neutral tone within a word may
    /// be typed in one it has by itself, as Taiwan reads most of them.
    private static func cost(ofReading word: Int, of table: WordLexicon.Table, in lexicon: WordLexicon, with tones: ArraySlice<TonedSyllable>) -> Float? {
        var cost: Float = 0
        for position in 0..<table.length {
            let pair = table.pair(word, position), tone = tones[tones.startIndex + position].tone
            if lexicon.tone(of: pair) == tone { continue }
            guard position > 0, lexicon.tone(of: pair) == WordLexicon.neutralTone, lexicon.hasTone(tone, likePair: pair) else { return nil }
            cost += neutralToneCost
        }
        return cost
    }

    private static let neutralToneCost: Float = 0.5

    // MARK: Following the graph

    private func matches(from start: Int, to end: Int, in graph: SyllableGraph, isLast: Bool) -> [Match] {
        var frontier = frontiers.removeValue(forKey: start) ?? Frontier(start: start, matches: [[whole]])
        defer { frontiers[start] = frontier }
        let limit = isLast ? end - 1 : end
        while frontier.reached < limit {
            let boundary = frontier.reached + 1
            frontier.matches.append(matches(into: boundary, along: graph.edges(into: boundary), limit: graph.cost(of: boundary) + SyllableGraph.slack, of: frontier, in: graph))
        }
        if isLast { return matches(into: end, along: graph.lastEdges, limit: graph.cost + SyllableGraph.slack, of: frontier, in: graph) }
        return frontier.matches[end - start]
    }

    private func matches(into boundary: Int, along edges: [SyllableGraph.Edge], limit: Float, of frontier: Frontier, in graph: SyllableGraph) -> [Match] {
        var found: [Match] = []
        for edge in edges where edge.from >= frontier.start {
            for match in frontier.matches[edge.from - frontier.start]
            where graph.cost(of: frontier.start) + match.cost + edge.least <= limit {
                if let match = extended(match, by: edge) { found.append(match) }
            }
        }
        return found
    }

    private func extended(_ match: Match, by edge: SyllableGraph.Edge) -> Match? {
        let depth = match.depth
        var runs: [Run] = []
        for run in match.runs where Int(run.length) > depth && runs.count < Self.maximumRuns {
            let lexicon = lexicons[Int(run.lexicon)]
            let table = lexicon.tables[Int(run.length) - 1]
            func add(_ words: Range<Int>) {
                let words = lexicon.narrow(words, of: table, at: depth, to: edge.syllables)
                guard !words.isEmpty else { return }
                let isSettled = edge.syllables.count == 1
                    || lexicon.syllable(of: table.pair(words.lowerBound, depth)) == lexicon.syllable(of: table.pair(words.upperBound - 1, depth))
                runs.append(Run(lexicon: run.lexicon, length: run.length, isSettled: isSettled, words: words))
            }
            if run.isSettled {
                add(run.words)
                continue
            }
            // Only words that agree so far are in order of the next
            // syllable: each last syllable's words in turn.
            var start = run.words.lowerBound
            while start < run.words.upperBound, runs.count < Self.maximumRuns {
                let last = lexicon.syllable(of: table.pair(start, depth - 1))
                let end = lexicon.narrow(start..<run.words.upperBound, of: table, at: depth - 1, to: last..<(last + 1)).upperBound
                add(start..<end)
                // A damaged table may be out of order, and must still end.
                start = max(end, start + 1)
            }
        }
        return runs.isEmpty ? nil : Match(depth: depth + 1, cost: match.cost + edge.cost, runs: runs)
    }

    /// The cheapest words seen, up to a limit.
    private struct Best {
        let limit: Int
        private var kept: [Word] = []
        /// A word at this cost or above is not among the best.
        private(set) var worst = Float.infinity

        init(limit: Int) {
            self.limit = limit
        }

        mutating func add(_ word: Word) {
            kept.append(word)
            if kept.count >= limit * 4 { trim() }
        }

        private mutating func trim() {
            kept.sort { ($0.cost + $0.readingCost, $0.lexicon, $0.index) < ($1.cost + $1.readingCost, $1.lexicon, $1.index) }
            guard kept.count > limit else { return }
            kept.removeSubrange(limit...)
            worst = kept[limit - 1].cost + kept[limit - 1].readingCost
        }

        mutating func words() -> [Word] {
            trim()
            return kept
        }
    }
}
