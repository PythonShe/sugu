import SuguCore

extension PinyinScheme {
    /// Whether ; is a final (ing), not punctuation, after an initial.
    var typesWithSemicolon: Bool { DoublePinyin.layout(of: self)?.hasSemicolon ?? false }
}

/// A double-pinyin layout: two keys for every syllable, one for its
/// initial and one for its final.
struct DoublePinyin: Sendable {
    /// How a syllable without an initial is typed.
    private enum ZeroInitial {
        /// Two letters as spelled (ai, er), a single letter twice (aa), and
        /// the first letter and the final's key for -ng (ah).
        case spelled
        /// o, then the final's key.
        case o
        /// The first letter or o, then the final's key; ou also as spelled.
        case firstLetterOrO
    }

    private let retroflex: [String: Character]
    private let finals: [String: String]
    private let zeroInitial: ZeroInitial

    /// `finals` lists each key with the finals on it; a final that is not
    /// listed is on its own letter.
    private init(zh: Character, ch: Character, sh: Character, zeroInitial: ZeroInitial, finals: [Character: [String]]) {
        retroflex = ["zh": zh, "ch": ch, "sh": sh]
        self.zeroInitial = zeroInitial
        var keys: [String: String] = ["a": "a", "e": "e", "i": "i", "o": "o", "u": "u", "v": "v"]
        var listed = Set<String>()
        for (key, finals) in finals.sorted(by: { $0.key < $1.key }) {
            for final in finals {
                keys[final] = (listed.insert(final).inserted ? "" : keys[final]!) + String(key)
            }
        }
        self.finals = keys
    }

    fileprivate var hasSemicolon: Bool { finals.values.contains { $0.contains(";") } }

    static func layout(of scheme: PinyinScheme) -> DoublePinyin? { layouts[scheme] }

    /// The key pairs that type a syllable, or a fuzzy neighbour of one that
    /// is no syllable itself; none for hm, m, n and ng.
    func keys(for syllable: String) -> [String] {
        let initial = syllable.prefix(["zh", "ch", "sh"].contains(syllable.prefix(2)) ? 2 : 1)
        guard syllable.contains(where: "aeiouv".contains) else { return [] }
        if "aeo".contains(initial) {
            let final = finals[syllable].map { $0.map(String.init) } ?? []
            switch zeroInitial {
            case .spelled:
                if syllable.count == 1 { return [syllable + syllable] }
                return syllable.count == 2 ? [syllable] : final.map { initial + $0 }
            case .o: return final.map { "o" + $0 }
            case .firstLetterOrO: return final.flatMap { Set([initial + $0, "o" + $0]).sorted() } + (syllable == "ou" ? ["ou"] : [])
            }
        }
        let final = String(syllable.dropFirst(initial.count))
        let first = retroflex[String(initial)].map(String.init) ?? String(initial)
        var seconds = finals[final].map(Array.init) ?? []
        // ü after j, q, x and y is written u and typed as either.
        if final == "u", "jqxy".contains(initial) { seconds += finals["v"].map(Array.init) ?? [] }
        return seconds.map { first + String($0) }
    }

    private static let layouts: [PinyinScheme: DoublePinyin] = [
        .xiaohe: DoublePinyin(zh: "v", ch: "i", sh: "u", zeroInitial: .spelled, finals: [
            "q": ["iu"], "w": ["ei"], "r": ["uan"], "t": ["ue", "ve"], "y": ["un"], "o": ["uo", "o"], "p": ["ie"],
            "s": ["ong", "iong"], "d": ["ai"], "f": ["en"], "g": ["eng"], "h": ["ang"], "j": ["an"], "k": ["ing", "uai"], "l": ["iang", "uang"],
            "z": ["ou"], "x": ["ia", "ua"], "c": ["ao"], "v": ["ui", "v"], "b": ["in"], "n": ["iao"], "m": ["ian"],
        ]),
        .ziranma: DoublePinyin(zh: "v", ch: "i", sh: "u", zeroInitial: .spelled, finals: [
            "q": ["iu"], "w": ["ia", "ua"], "r": ["uan"], "t": ["ue", "ve"], "y": ["ing", "uai"], "o": ["uo", "o"], "p": ["un"],
            "s": ["ong", "iong"], "d": ["iang", "uang"], "f": ["en"], "g": ["eng"], "h": ["ang"], "j": ["an"], "k": ["ao"], "l": ["ai"],
            "z": ["ei"], "x": ["ie"], "c": ["iao"], "v": ["ui", "v"], "b": ["ou"], "n": ["in"], "m": ["ian"],
        ]),
        .sogou: DoublePinyin(zh: "v", ch: "i", sh: "u", zeroInitial: .o, finals: sogou),
        .microsoft: DoublePinyin(zh: "v", ch: "i", sh: "u", zeroInitial: .o, finals: sogou.merging(["v": ["ui", "ue", "ve"]]) { $1 }),
        .ziguang: DoublePinyin(zh: "u", ch: "a", sh: "i", zeroInitial: .o, finals: [
            "q": ["ao"], "w": ["en"], "r": ["an"], "t": ["eng"], "y": ["in", "uai"], "o": ["uo", "o"], "p": ["ai"],
            "s": ["ang"], "d": ["ie"], "f": ["ian"], "g": ["iang", "uang"], "h": ["ong", "iong"], "j": ["iu", "er"], "k": ["ei"], "l": ["uan"], ";": ["ing"],
            "z": ["ou"], "x": ["ia", "ua"], "b": ["iao"], "n": ["ui", "ue", "ve"], "m": ["un"],
        ]),
        .abc: DoublePinyin(zh: "a", ch: "e", sh: "v", zeroInitial: .o, finals: [
            "q": ["ei"], "w": ["ian"], "r": ["iu", "er"], "t": ["iang", "uang"], "y": ["ing"], "o": ["uo", "o"], "p": ["uan"],
            "s": ["ong", "iong"], "d": ["ia", "ua"], "f": ["en"], "g": ["eng"], "h": ["ang"], "j": ["an"], "k": ["ao"], "l": ["ai"],
            "z": ["iao"], "x": ["ie"], "c": ["in", "uai"], "b": ["ou"], "n": ["un"], "m": ["ui", "ue", "ve"],
        ]),
        .pinyinPlusPlus: DoublePinyin(zh: "v", ch: "u", sh: "i", zeroInitial: .firstLetterOrO, finals: [
            "q": ["ing", "er"], "w": ["ei"], "r": ["en"], "t": ["eng"], "y": ["ong", "iong"], "o": ["uo", "o"], "p": ["ou"],
            "s": ["ai"], "d": ["ao"], "f": ["an"], "g": ["ang"], "h": ["iang", "uang"], "j": ["ian"], "k": ["iao"], "l": ["in"],
            "z": ["un"], "x": ["uai", "ue", "ve"], "c": ["uan"], "v": ["ui", "v"], "b": ["ia", "ua"], "n": ["iu"], "m": ["ie"],
        ]),
    ]

    private static let sogou: [Character: [String]] = [
        "q": ["iu"], "w": ["ia", "ua"], "r": ["uan", "er"], "t": ["ue", "ve"], "y": ["uai", "v"], "o": ["uo", "o"], "p": ["un"],
        "s": ["ong", "iong"], "d": ["iang", "uang"], "f": ["en"], "g": ["eng"], "h": ["ang"], "j": ["an"], "k": ["ao"], "l": ["ai"], ";": ["ing"],
        "z": ["ei"], "x": ["ie"], "c": ["iao"], "v": ["ui"], "b": ["ou"], "n": ["in"], "m": ["ian"],
    ]
}
