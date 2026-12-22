import Foundation

/// Words by the syllables they are read as.
///
/// The words of each length are one table, sorted by their syllables, and
/// within the same syllables from the likeliest down. The words that begin
/// with given syllables are therefore a run of the table, found by binary
/// search one syllable at a time; so are the words of a syllable typed only
/// in part. A word is stored as its characters' numbers among the pairs of
/// character and toned syllable, two bytes each.
///
/// The file is read in place from a memory map:
///
///     UInt32[8]  magic, version, syllables, pairs, longest word, 0, 0, 0
///     [UInt8; 8][syllables]     names, padded with zeros
///     UInt32[syllables + 1]     first pair of each syllable
///     UInt32[pairs]             scalar | tone << 24
///     UInt16[pairs]             cost of a word beginning with the character
///     UInt32[longest word]      words of each length
///     for each length:
///       UInt32[syllables + 1]   first word of each first syllable
///       UInt16[words][length]   pairs
///       UInt16[words]           cost
///
/// Costs are negative natural log probabilities in units of 1 / 2560. Each
/// section starts at a multiple of 8 bytes.
///
/// Unchecked: the pointers read `data`, which never changes.
public final class WordLexicon: @unchecked Sendable {
    public typealias Pair = UInt16

    /// Tones 1 to 4, and 5 for the neutral tone or none given.
    public static let neutralTone = 5

    static let magic: UInt32 = 0x4C57_4753 // "SGWL"
    static let version: UInt32 = 1
    static let headerCount = 8
    static let alignment = 8
    static let costUnit: Float = 1 / 2560

    static func stored(cost: Float) -> UInt16 { UInt16(max(0, min(Float(UInt16.max), (cost / costUnit).rounded()))) }

    /// The words of one length.
    struct Table {
        let length: Int
        let count: Int
        let starts: UnsafePointer<UInt32>
        let pairs: UnsafePointer<Pair>
        let costs: UnsafePointer<UInt16>

        @inline(__always) func pair(_ word: Int, _ position: Int) -> Pair { pairs[word * length + position] }
        /// Negative natural log probability.
        @inline(__always) func cost(_ word: Int) -> Float { Float(costs[word]) * WordLexicon.costUnit }
    }

    public let syllabary: Syllabary
    /// By length less one.
    let tables: [Table]
    let pairCount: Int
    private let scalars: UnsafePointer<UInt32>
    private let beginningCosts: UnsafePointer<UInt16>
    private let firstPairs: UnsafePointer<UInt32>
    private let syllableOfPair: [Syllabary.ID]
    /// Keeps the bytes the pointers read.
    private let data: NSData

    public enum FormatError: Error { case malformed }

    public convenience init(contentsOf url: URL) throws {
        try self.init(data: NSData(contentsOf: url, options: .alwaysMapped))
    }

    /// Checks every size and index it will follow, so a damaged file is
    /// refused rather than read out of bounds.
    init(data: NSData) throws {
        self.data = data
        let base = data.bytes, size = data.length
        var offset = 0
        func take<T: BitwiseCopyable>(_ type: T.Type, _ count: Int) throws -> UnsafePointer<T> {
            offset = (offset + Self.alignment - 1) / Self.alignment * Self.alignment
            guard count >= 0, offset <= size, count <= (size - offset) / MemoryLayout<T>.stride else { throw FormatError.malformed }
            defer { offset += count * MemoryLayout<T>.stride }
            return (base + offset).assumingMemoryBound(to: T.self)
        }
        guard Int(bitPattern: base) % Self.alignment == 0 else { throw FormatError.malformed }
        let header = try take(UInt32.self, Self.headerCount)
        guard header[0] == Self.magic, header[1] == Self.version else { throw FormatError.malformed }
        let syllables = Int(header[2]), pairs = Int(header[3]), longest = Int(header[4])
        guard (1..<Int(Syllabary.ID.max)).contains(syllables), (1...Int(Pair.max) + 1).contains(pairs), longest <= 64 else { throw FormatError.malformed }

        let nameBytes = try take(UInt8.self, syllables * 8)
        let names = (0..<syllables).map { index in
            String(decoding: UnsafeBufferPointer(start: nameBytes + index * 8, count: 8).prefix { $0 != 0 }, as: UTF8.self)
        }
        syllabary = Syllabary(names)
        guard syllabary.names == names else { throw FormatError.malformed }

        func checkStarts(_ starts: UnsafePointer<UInt32>, total: Int) throws {
            guard starts[0] == 0, starts[syllables] == total, (0..<syllables).allSatisfy({ starts[$0] <= starts[$0 + 1] }) else { throw FormatError.malformed }
        }
        firstPairs = try take(UInt32.self, syllables + 1)
        try checkStarts(firstPairs, total: pairs)
        scalars = try take(UInt32.self, pairs)
        beginningCosts = try take(UInt16.self, pairs)
        pairCount = pairs
        var owners: [Syllabary.ID] = []
        owners.reserveCapacity(pairs)
        for syllable in 0..<syllables {
            owners.append(contentsOf: repeatElement(Syllabary.ID(syllable), count: Int(firstPairs[syllable + 1] - firstPairs[syllable])))
        }
        syllableOfPair = owners

        let counts = try take(UInt32.self, longest)
        var tables: [Table] = []
        for length in 1...max(1, longest) where length <= longest {
            let count = Int(counts[length - 1])
            let starts = try take(UInt32.self, syllables + 1)
            try checkStarts(starts, total: count)
            let words = try take(Pair.self, count * length)
            tables.append(Table(length: length, count: count, starts: starts, pairs: words, costs: try take(UInt16.self, count)))
        }
        self.tables = tables
    }

    public var longestWord: Int { tables.count }
    public var wordCount: Int { tables.reduce(0) { $0 + $1.count } }

    /// The pairs read as the syllables of a range.
    @inline(__always) func pairs(of syllables: Range<Syllabary.ID>) -> Range<UInt32> {
        firstPairs[Int(syllables.lowerBound)]..<firstPairs[Int(syllables.upperBound)]
    }

    /// Pair numbers come from the file: those past the table are only
    /// possible in a damaged one, and read as the first.
    @inline(__always) func checked(_ pair: Pair) -> Int { Int(pair) < pairCount ? Int(pair) : 0 }

    @inline(__always) func syllable(of pair: Pair) -> Syllabary.ID { syllableOfPair[checked(pair)] }
    @inline(__always) func scalar(of pair: Pair) -> Unicode.Scalar { Unicode.Scalar(scalars[checked(pair)] & 0xFF_FFFF) ?? "\u{FFFD}" }
    @inline(__always) func tone(of pair: Pair) -> Int { Int(scalars[checked(pair)] >> 24) }

    /// Whether the pair's character is also read as its syllable with
    /// `tone`: pairs of one character and syllable are side by side.
    func hasTone(_ tone: Int, likePair pair: Pair) -> Bool {
        let syllable = syllable(of: pair), scalar = scalars[checked(pair)] & 0xFF_FFFF
        for step in [-1, 1] {
            var other = checked(pair) + step
            while other >= 0, other < pairCount, syllableOfPair[other] == syllable, scalars[other] & 0xFF_FFFF == scalar {
                if scalars[other] >> 24 == tone { return true }
                other += step
            }
        }
        return false
    }

    /// The cost of any word that begins with the pair's character, however
    /// it is read: a word's own cost less this is what its first character
    /// leaves open.
    @inline(__always) func beginningCost(of pair: Pair) -> Float { Float(beginningCosts[checked(pair)]) * Self.costUnit }

    func text(length: Int, word: Int) -> String {
        let table = tables[length - 1]
        var view = String.UnicodeScalarView()
        for position in 0..<length { view.append(scalar(of: table.pair(word, position))) }
        return String(view)
    }

    // MARK: Lookup

    /// The words of `range` whose syllable at `position` is one of
    /// `syllables`. All of the range's words must agree on the syllables
    /// before `position`, which puts them in order of the one at it.
    func narrow(_ range: Range<Int>, of table: Table, at position: Int, to syllables: Range<Syllabary.ID>) -> Range<Int> {
        if position == 0 {
            let start = Int(table.starts[Int(syllables.lowerBound)]), end = Int(table.starts[Int(syllables.upperBound)])
            return max(range.lowerBound, start)..<max(max(range.lowerBound, start), min(range.upperBound, end))
        }
        let wanted = pairs(of: syllables)
        let start = firstWord(in: range, of: table, at: position, reaching: wanted.lowerBound)
        let end = firstWord(in: start..<range.upperBound, of: table, at: position, reaching: wanted.upperBound)
        return start..<end
    }

    @inline(__always)
    private func firstWord(in range: Range<Int>, of table: Table, at position: Int, reaching pair: UInt32) -> Int {
        var low = range.lowerBound, remaining = range.count
        while remaining > 0 {
            let half = remaining / 2
            if UInt32(table.pair(low + half, position)) >= pair {
                remaining = half
            } else {
                low += half + 1
                remaining -= half + 1
            }
        }
        return low
    }

    /// Whether any character is read as a syllable with its tone.
    func reads(_ syllable: TonedSyllable) -> Bool {
        pairs(of: syllable.syllable..<(syllable.syllable + 1)).contains { scalars[Int($0)] >> 24 == syllable.tone }
    }

    /// Calls `body` with each word read exactly as `syllables`, likeliest
    /// first.
    public func forEachWord(readAs syllables: [Syllabary.ID], _ body: (_ text: String, _ cost: Float) -> Void) {
        guard !syllables.isEmpty, syllables.count <= tables.count else { return }
        let table = tables[syllables.count - 1]
        var range = 0..<table.count
        for (position, syllable) in syllables.enumerated() { range = narrow(range, of: table, at: position, to: syllable..<(syllable + 1)) }
        for word in range { body(text(length: table.length, word: word), table.cost(word)) }
    }
}
