import Foundation

/// A name, title or new word people look up, which the dictionary's own
/// tables may not have yet (`scripts/refresh-names.py`).
public struct NameWord: Sendable, Hashable {
    /// In Simplified.
    public var text: String
    /// How often it was looked up, in the hours sampled.
    public var views: Int
    /// A person's name, whose first character is read as a surname.
    public var isPerson: Bool

    public init(text: String, views: Int, isPerson: Bool) {
        self.text = text
        self.views = views
        self.isPerson = isPerson
    }

    /// On the scale of rime-wanxiang's weights, which give the names it has
    /// some 250 and hardly tell a famous one from another. Heavy enough to
    /// hold against two ordinary words inside a sentence.
    var weight: Int { min(50_000, Int(250 * max(0.2, Double(views)).squareRoot())) }

    /// Words of at least this weight keep their place before a name that
    /// sounds the same, 样子 before 杨紫.
    static let commonWeight = 1000
    /// From this weight on rime-wanxiang has counted a name, where most have
    /// the same 250 or so.
    static let weighedWeight = 300

    /// Lines of `word TAB views TAB h` for a person or `-`; others, and
    /// comments, are left out.
    public static func words(in table: String) -> [NameWord] {
        table.split(whereSeparator: \.isNewline).compactMap { line in
            let columns = line.split(separator: "\t")
            guard columns.count == 3, let views = Int(columns[1]) else { return nil }
            return NameWord(text: String(columns[0]), views: views, isPerson: columns[2] == "h")
        }
    }
}

/// Readings for words that come without one, from the words the dictionary
/// reads: the likeliest split into them, each character read as it is there.
struct NameReader {
    typealias Characters = [WordLexiconBuilder.Character]

    /// By text, its likeliest reading and how much weight that has.
    private var known: [Substring: (characters: Characters, weight: Int)] = [:]
    private let surnames: [(text: String, characters: Characters)]
    private var longest = 1
    private let total: Float

    init(weights: [Characters: Int], syllabary: Syllabary) {
        total = Float(weights.values.reduce(0, +))
        for (characters, weight) in weights {
            var scalars = Substring.UnicodeScalarView()
            scalars.append(contentsOf: characters.lazy.map(\.scalar))
            let text = Substring(scalars)
            // On a tie the same reading on every build.
            if let other = known[text], (other.weight, Self.order(characters)) >= (weight, Self.order(other.characters)) { continue }
            known[text] = (characters, weight)
            longest = max(longest, characters.count)
        }
        surnames = Self.surnames.compactMap { entry in
            let columns = entry.split(separator: " ", maxSplits: 1)
            return WordLexiconBuilder.characters(columns[0], reading: columns[1], syllabary: syllabary).map { (String(columns[0]), $0) }
        }
    }

    private static func order(_ characters: Characters) -> Int { characters.reduce(0) { $0 &* 8191 &+ Int($1.syllable) &* 8 &+ $1.tone } }

    /// Nil when a character has no reading.
    func characters(of name: NameWord) -> Characters? {
        // A name the dictionary knows whole is read as it is there.
        if let word = known[Substring(name.text)] { return word.characters }
        if name.isPerson, let surname = surnames.first(where: { name.text.hasPrefix($0.text) && name.text != $0.text }) {
            return characters(of: name.text.dropFirst(surname.text.count)).map { surname.characters + $0 }
        }
        return characters(of: Substring(name.text))
    }

    private func characters(of text: Substring) -> Characters? {
        let scalars = text.unicodeScalars, places = Array(scalars.indices) + [scalars.endIndex]
        var best: [(cost: Float, start: Int, characters: Characters)?] = Array(repeating: nil, count: places.count)
        best[0] = (0, 0, [])
        for start in places.indices.dropLast() {
            guard let before = best[start] else { continue }
            for end in (start + 1)...min(places.count - 1, start + longest) {
                guard let word = known[text[places[start]..<places[end]]] else { continue }
                let cost = before.cost + log(total / Float(max(1, word.weight)))
                if cost < best[end]?.cost ?? .infinity { best[end] = (cost, start, word.characters) }
            }
        }
        var result: Characters = [], end = places.count - 1
        while end > 0 {
            guard let word = best[end] else { return nil }
            result.insert(contentsOf: word.characters, at: 0)
            end = word.start
        }
        return result.isEmpty ? nil : result
    }

    /// Surnames read otherwise than the character mostly is; those of two
    /// characters first.
    private static let surnames = [
        "尉迟 yù chí", "万俟 mò qí", "长孙 zhǎng sūn", "澹台 tán tái", "单于 chán yú",
        "曾 zēng", "单 shàn", "解 xiè", "仇 qiú", "区 ōu", "任 rén", "查 zhā", "盖 gě", "华 huà", "朴 piáo", "翟 zhái",
        "冼 xiǎn", "洗 xiǎn", "乐 yuè", "缪 miào", "员 yùn", "燕 yān", "那 nā", "召 shào", "种 chóng", "覃 qín", "逄 páng",
        "宁 nìng", "纪 jǐ", "谌 chén", "晁 cháo", "繁 pó", "葛 gě", "车 chē", "都 dū", "曲 qū", "沈 shěn", "尹 yǐn", "訾 zī",
        "牟 mù", "撒 sà", "祭 zhài", "折 shé", "哈 hǎ", "过 guō", "应 yīng", "要 yāo", "钻 zuān", "令狐 líng hú",
    ]
}
