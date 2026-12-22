/// A syllable typed whole and with its tone.
struct TonedSyllable: Hashable {
    var syllable: Syllabary.ID
    var tone: Int
}

/// The ways typed keys divide into syllables: which stretches of them can
/// be read as which syllables, and at what cost. Syllables typed whole
/// count as one key each.
///
/// It grows key by key. What a boundary can be reached by depends only on
/// the keys before it, so all that was worked out for the keys already
/// typed stays valid as more follow.
struct SyllableGraph {
    /// The keys between two boundaries, read as any of `syllables`.
    struct Edge: Equatable {
        var from: Int
        var syllables: Range<Syllabary.ID>
        var cost: Float
        /// The least any reading of these keys costs, which decides whether
        /// they are a syllable worth considering at all.
        var least: Float
    }

    static let separator = UInt8(ascii: "'")
    /// How much more than the cheapest way to read the same keys another
    /// may cost: less than one abbreviation, or every syllable typed in
    /// full would also be read letter by letter.
    static let slack: Float = 3.9

    private let spellings: PinyinSpellings
    private(set) var keys: [UInt8] = []
    /// The syllables read instead of keys, whose words must have their
    /// tones.
    private(set) var syllables: [TonedSyllable] = []
    /// By boundary, the number of keys before it: the edges that end there
    /// and the least cost of reaching it, infinite where no syllable ends.
    private var edges: [[Edge]] = [[]]
    private var costs: [Float] = [0]
    /// The edges that end with the last key, whose syllable may be
    /// unfinished.
    private(set) var lastEdges: [Edge] = []
    /// The cheapest reading of all keys, infinite when they have none.
    private(set) var cost: Float = 0

    init(spellings: PinyinSpellings) {
        self.spellings = spellings
    }

    /// The boundary all keys end at, separators typed after them aside.
    private(set) var end = 0

    func edges(into boundary: Int) -> [Edge] { edges[boundary] }
    func cost(of boundary: Int) -> Float { costs[boundary] }

    /// Reads `keys` instead; returns how many it shares with the last ones,
    /// up to where everything still holds.
    @discardableResult
    mutating func update(_ keys: [UInt8]) -> Int {
        let shared = zip(self.keys, keys).prefix { $0 == $1 }.count
        self.keys = keys
        edges.removeSubrange((shared + 1)...)
        costs.removeSubrange((shared + 1)...)
        for boundary in (shared + 1)..<max(shared + 1, keys.count + 1) {
            let found = keys[boundary - 1] == Self.separator ? ([], .infinity) : admitted(into: boundary, isLast: false)
            edges.append(found.edges)
            costs.append(found.cost)
        }
        end = (keys.lastIndex { $0 != Self.separator } ?? -1) + 1
        // A separator typed after a syllable says it is finished.
        let found = end < keys.count ? (edges[end], costs[end]) : admitted(into: end, isLast: true)
        lastEdges = found.0
        cost = found.1
        return shared
    }

    /// Reads `syllables` instead; returns as `update(_: [UInt8])` does.
    @discardableResult
    mutating func update(_ syllables: [TonedSyllable]) -> Int {
        let shared = zip(self.syllables, syllables).prefix { $0 == $1 }.count
        self.syllables = syllables
        edges.removeSubrange((shared + 1)...)
        for (index, syllable) in syllables.enumerated().dropFirst(shared) {
            edges.append([Edge(from: index, syllables: syllable.syllable..<(syllable.syllable + 1), cost: 0, least: 0)])
        }
        costs = [Float](repeating: 0, count: syllables.count + 1)
        end = syllables.count
        lastEdges = edges[end]
        cost = 0
        return shared
    }

    private func admitted(into boundary: Int, isLast: Bool) -> (edges: [Edge], cost: Float) {
        guard boundary > 0 else { return ([], 0) }
        var found: [Edge] = [], key: UInt64 = 0, best = Float.infinity
        var start = boundary
        // Backwards from the boundary, so the key grows at its front.
        while start > 0, boundary - start < spellings.longest, keys[start - 1] != Self.separator {
            start -= 1
            key |= UInt64(keys[start]) << UInt64(8 * (boundary - start - 1))
            // Separators before the syllable belong to the last boundary.
            var from = start
            while from > 0, keys[from - 1] == Self.separator { from -= 1 }
            guard costs[from].isFinite else { continue }
            let readings = spellings.readings(of: key, isLast: isLast)
            // They come cheapest first. Only the last keys keep the rest at
            // any cost: what follows would tell whether they were meant.
            guard let least = readings.first?.cost else { continue }
            best = min(best, costs[from] + least)
            for reading in readings { found.append(Edge(from: from, syllables: reading.syllables, cost: reading.cost, least: isLast ? least : reading.cost)) }
        }
        found.removeAll { costs[$0.from] + $0.least > best + Self.slack }
        return (found, best)
    }

    /// The boundaries on the readings of the keys up to `boundary` that are
    /// near the cheapest: those that sentences ending there run through.
    /// With `isLast`, the readings of all keys, the last syllable perhaps
    /// unfinished.
    func boundaries(leadingTo boundary: Int, isLast: Bool = false) -> [Int] {
        guard boundary > 0 else { return [] }
        var remaining = [Float](repeating: .infinity, count: boundary)
        for edge in isLast ? lastEdges : edges[boundary] { remaining[edge.from] = min(remaining[edge.from], edge.cost) }
        for middle in stride(from: boundary - 1, to: 0, by: -1) where remaining[middle].isFinite {
            for edge in edges[middle] { remaining[edge.from] = min(remaining[edge.from], edge.cost + remaining[middle]) }
        }
        let limit = (isLast ? cost : costs[boundary]) + Self.slack
        return remaining.indices.filter { costs[$0] + remaining[$0] <= limit }
    }

    /// Whether a key that is no letter finishes the syllable begun with the
    /// last of `keys`, itself not the end of one.
    func isFinal(_ key: UInt8, after keys: [UInt8]) -> Bool {
        guard let last = keys.last, last != Self.separator else { return false }
        // In double pinyin every syllable takes two keys.
        let open = keys.count - ((keys.lastIndex(of: Self.separator) ?? -1) + 1)
        return !open.isMultiple(of: 2) && !spellings.readings(of: PinyinSpellings.key([last, key]), isLast: false).isEmpty
    }

    /// Where the syllables of a word typed by the keys between two
    /// boundaries end, by the cheapest way to read them so; nil when they
    /// do not type it.
    func ends(of syllables: [Syllabary.ID], from start: Int, to end: Int) -> [Int]? {
        /// The least cost of reading the first syllables up to a boundary,
        /// and the boundary before it.
        var reached: [Int: Float] = [start: 0]
        var previous: [[Int: Int]] = []
        for (index, syllable) in syllables.enumerated() {
            var next: [Int: Float] = [:], from: [Int: Int] = [:]
            let isLast = index == syllables.count - 1
            for boundary in isLast ? [end] : Array((start + 1)..<max(start + 1, end)) {
                for edge in isLast && end == self.end ? lastEdges : edges[boundary] where edge.syllables.contains(syllable) {
                    guard let cost = reached[edge.from], cost + edge.cost < next[boundary] ?? .infinity else { continue }
                    next[boundary] = cost + edge.cost
                    from[boundary] = edge.from
                }
            }
            reached = next
            previous.append(from)
        }
        guard reached[end] != nil else { return nil }
        var ends = [end]
        for from in previous.dropFirst().reversed() { ends.append(from[ends.last!]!) }
        return ends.reversed()
    }
}
