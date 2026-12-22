import SuguCore

/// Zhuyin syllables converted by Sugu's decoder.
@MainActor
public final class ChineseZhuyinConverter: ZhuyinConverter {
    private let converter: ChineseConverter
    private let words: WordLexicon
    /// Converts text from Simplified to a script, and any text to
    /// Simplified.
    private let convert: (String, ChineseScript) -> String

    public var script: ChineseScript

    public init(converter: ChineseConverter, resources: ChineseResources, script: ChineseScript = .simplified, convert: @escaping (String, ChineseScript) -> String) {
        self.converter = converter
        words = resources.words
        self.script = script
        self.convert = convert
    }

    public func open() -> Bool { true }
    /// They are given to the converter as they change.
    public func reloadUserWords() -> Bool { true }
    public func finish() {}

    public func reads(_ code: String) -> Bool {
        syllables(of: [code]).map { words.reads($0[0]) } ?? false
    }

    public func sentence(for codes: [String], after context: String) -> String? {
        guard let syllables = syllables(of: codes), syllables.allSatisfy(words.reads) else { return nil }
        converter.setContext(convert(context, .simplified))
        converter.update(syllables)
        return converter.decoder.sentences().first.map { shown(converter.text(of: $0, endingAt: syllables.count)) }
    }

    public func words(for codes: [String], after context: String) -> [String] {
        guard let syllables = syllables(of: codes) else { return [] }
        converter.setContext(convert(context, .simplified))
        converter.update(syllables)
        var seen = Set<String>()
        return converter.decoder.sentences().filter { $0.start == 0 }
            .map { shown(converter.text(of: $0, endingAt: syllables.count)) }
            .filter { seen.insert($0).inserted }
    }

    private func shown(_ text: String) -> String { script == .simplified ? text : convert(text, script) }

    private func syllables(of codes: [String]) -> [TonedSyllable]? {
        var result: [TonedSyllable] = []
        for code in codes {
            guard let syllable = Zhuyin.syllables(ofCodes: code)?.first, let name = syllable.pinyin, let id = words.syllabary.id(of: name) else { return nil }
            result.append(TonedSyllable(syllable: id, tone: syllable.tone?.rawValue ?? WordLexicon.neutralTone))
        }
        return result
    }
}
