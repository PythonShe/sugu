import SuguCore

/// What each run of typed letters can stand for: the syllables under a
/// pinyin scheme, their fuzzy neighbours and likely slips, and the
/// abbreviations and unfinished beginnings of syllables. Every reading has
/// a cost in nats, 0 for a syllable typed in full, which counts against
/// the sentences that read the letters so.
struct PinyinSpellings: Sendable {
    /// Syllables that begin alike are a run of numbers, so an abbreviation
    /// is one or two of these.
    struct Reading: Sendable, Equatable {
        var syllables: Range<Syllabary.ID>
        var cost: Float
    }

    enum Cost {
        /// A syllable by its initial alone, wherever it stands.
        static let abbreviation: Float = 4
        /// a, e or o for a longer syllable, though each is one itself.
        static let vowelAbbreviation: Float = 3
        /// In double pinyin one key per syllable is not a way to type, only
        /// what is left when the keys pair up no other way.
        static let doublePinyinAbbreviation: Float = 6
        /// The last syllable, taken as still being typed: by its initial
        /// alone, or by more of its letters.
        static let unfinishedInitial: Float = 6
        static let unfinished: Float = 5.5
        /// On top of that where the letters are a syllable already, which
        /// then comes first: ya is seldom the beginning of yan.
        static let unfinishedThoughWhole: Float = 4
        static let fuzzy: Float = 1.5
        /// Letters in the wrong order, or the g left off -ng.
        static let slip: Float = 6
    }

    /// Readings of whole syllables, for letters with more after them.
    private let inside: [UInt64: [Reading]]
    /// Readings for the last letters, whose syllable may be unfinished.
    private let last: [UInt64: [Reading]]
    /// The most letters a syllable takes.
    let longest: Int

    init(syllabary: Syllabary, scheme: PinyinScheme = .fullPinyin, fuzzy: Set<FuzzyPinyin> = []) {
        var inside = Collector(), last = Collector()
        for (index, syllable) in syllabary.names.enumerated() {
            let id = Syllabary.ID(index)
            // The interjections hm, m, n and ng spell like abbreviations;
            // at no cost they would split xian as xia n.
            let isWhole = syllable.contains(where: "aeiouv".contains)
            for (written, isFuzzy) in Self.pronunciations(of: syllable, fuzzy: fuzzy) {
                let base: Float = isFuzzy ? Cost.fuzzy : 0
                if let layout = DoublePinyin.layout(of: scheme) {
                    for keys in layout.keys(for: written) {
                        inside.add(keys, id, base)
                        last.add(keys, id, base)
                        inside.add(String(keys.prefix(1)), id, base + Cost.doublePinyinAbbreviation)
                        last.add(String(keys.prefix(1)), id, base + Cost.unfinishedInitial)
                    }
                    continue
                }
                let spellings = Self.fullPinyin(written)
                for letters in spellings {
                    inside.add(letters, id, base + (isWhole ? 0 : Cost.abbreviation))
                    last.add(letters, id, base + (isWhole ? 0 : Cost.unfinishedInitial))
                    for abbreviation in Self.abbreviations(of: letters) {
                        inside.add(abbreviation, id, base + ("aeo".contains(abbreviation) ? Cost.vowelAbbreviation : Cost.abbreviation))
                        last.add(abbreviation, id, base + Cost.unfinishedInitial)
                    }
                    for length in 2..<max(2, letters.count) {
                        last.add(String(letters.prefix(length)), id, base + Cost.unfinished)
                    }
                }
                guard !isFuzzy, isWhole else { continue }
                for letters in Self.slips(of: written) where syllabary.id(of: letters) == nil {
                    inside.add(letters, id, Cost.slip)
                    last.add(letters, id, Cost.slip)
                }
            }
        }
        self.inside = inside.readings()
        self.last = last.readings()
        longest = min(8, max(inside.longest, last.longest))
    }

    /// The readings of a run of letters, given as `key` packs them.
    func readings(of key: UInt64, isLast: Bool) -> [Reading] { (isLast ? last : inside)[key] ?? [] }

    /// Up to eight letters as one number.
    static func key(_ letters: some Sequence<UInt8>) -> UInt64 { letters.reduce(0) { $0 << 8 | UInt64($1) } }

    // MARK: Full pinyin

    /// The letters that type a syllable: itself, and either way of typing
    /// ü where only one is standard.
    private static func fullPinyin(_ syllable: String) -> [String] {
        if syllable.hasPrefix("lve") || syllable.hasPrefix("nve") { return [syllable, "\(syllable.prefix(1))ue"] }
        if let first = syllable.first, "jqxy".contains(first), syllable.dropFirst().first == "u" {
            return [syllable, "\(first)v\(syllable.dropFirst(2))"]
        }
        return [syllable]
    }

    /// z and zh for zhong; a for an.
    private static func abbreviations(of letters: String) -> [String] {
        guard letters.count > 1 else { return [] }
        let first = String(letters.prefix(1))
        return ["zh", "ch", "sh"].contains(String(letters.prefix(2))) && letters.count > 2 ? [first, String(letters.prefix(2))] : [first]
    }

    private static func slips(of syllable: String) -> [String] {
        let letters = Array(syllable)
        var slips: [String] = []
        for index in letters.indices.dropLast() where letters[index] != letters[index + 1] {
            var swapped = letters
            swapped.swapAt(index, index + 1)
            slips.append(String(swapped))
        }
        if syllable.count > 3, syllable.hasSuffix("ng") { slips.append(String(syllable.dropLast())) }
        return slips
    }

    // MARK: Fuzzy pinyin

    /// A syllable and what it may be pronounced as by someone who does not
    /// tell the chosen sounds apart. Each pair applies to the results of
    /// the ones before it, so sen is sheng with both sSh and enEng.
    static func pronunciations(of syllable: String, fuzzy: Set<FuzzyPinyin>) -> [(written: String, isFuzzy: Bool)] {
        var written = [syllable]
        for pair in FuzzyPinyin.allCases where fuzzy.contains(pair) {
            for known in written {
                if let other = pair.other(known), !written.contains(other) { written.append(other) }
            }
        }
        return written.map { ($0, $0 != syllable) }
    }

    /// Gathers syllables by letters and cost, then writes them as runs.
    private struct Collector {
        private var costs: [UInt64: [Syllabary.ID: Float]] = [:]
        private(set) var longest = 0

        mutating func add(_ letters: String, _ syllable: Syllabary.ID, _ cost: Float) {
            guard !letters.isEmpty, letters.utf8.count <= 8 else { return }
            longest = max(longest, letters.utf8.count)
            let key = PinyinSpellings.key(letters.utf8)
            costs[key, default: [:]][syllable] = min(costs[key]?[syllable] ?? .infinity, cost)
        }

        func readings() -> [UInt64: [Reading]] {
            costs.mapValues { costs in
                let isWhole = costs.values.contains(0)
                var readings: [Reading] = []
                for (syllable, cost) in costs.sorted(by: { ($0.value, $0.key) < ($1.value, $1.key) }) {
                    let cost = isWhole && cost >= Cost.unfinished ? cost + Cost.unfinishedThoughWhole : cost
                    if let previous = readings.last, previous.cost == cost, previous.syllables.upperBound == syllable {
                        readings[readings.count - 1].syllables = previous.syllables.lowerBound..<(syllable + 1)
                    } else {
                        readings.append(Reading(syllables: syllable..<(syllable + 1), cost: cost))
                    }
                }
                return readings
            }
        }
    }
}

extension FuzzyPinyin {
    /// The syllable with this pair's sound exchanged; nil when it has
    /// neither.
    fileprivate func other(_ syllable: String) -> String? {
        func initial(_ a: String, _ b: String) -> String? {
            // The longer first: zh begins with z.
            for (from, to) in [(a, b), (b, a)] where syllable.hasPrefix(from) { return to + syllable.dropFirst(from.count) }
            return nil
        }
        func final(_ short: String) -> String? {
            if syllable.hasSuffix(short + "g") { return String(syllable.dropLast()) }
            return syllable.hasSuffix(short) ? syllable + "g" : nil
        }
        switch self {
        case .zZh: return initial("zh", "z")
        case .cCh: return initial("ch", "c")
        case .sSh: return initial("sh", "s")
        case .nL: return initial("n", "l")
        case .fH: return initial("f", "h")
        case .rL: return initial("r", "l")
        case .rY: return initial("r", "y")
        case .kG: return initial("k", "g")
        case .enEng: return final("en")
        case .inIng: return final("in")
        }
    }
}
