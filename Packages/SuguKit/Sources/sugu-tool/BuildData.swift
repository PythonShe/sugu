import Foundation
import SuguChinese
import SuguCore

/// Builds the Chinese engine's data (`ChineseData`) and the word lists
/// (`Lexicon`) from their sources.
enum BuildData {
    /// rime-wanxiang's tables of Chinese words; `scripts/fetch-data.sh`
    /// downloads them (`WANXIANG_DICTS`).
    private static let wordTables = ["zi", "jichu", "cuoyin", "duoyin", "diming", "mingren", "yiren"]

    static func run(wanxiang: URL, openCC: URL, cldr: URL, model: URL, names: [URL], output: URL) throws {
        func table(_ name: String) throws -> String {
            try String(contentsOf: wanxiang.appendingPathComponent("dicts/\(name).dict.yaml"), encoding: .utf8)
        }
        let chinese = output.appendingPathComponent(ChineseData.folder), lists = output.appendingPathComponent("Lexicon")
        for folder in [chinese, lists] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }

        // Names come in the script each region writes them in.
        let scripts = chinese.appendingPathComponent(ChineseData.scriptsFile)
        try ScriptTablesBuilder(openCCDictionaries: openCC).data().write(to: scripts, options: .atomic)
        let converter = try ScriptConverter(contentsOf: scripts)
        let nameWords = try names.flatMap { NameWord.words(in: try list($0)) }.map { name in
            var name = name
            name.text = converter.convert(name.text, from: nil, to: .simplified)
            return name
        }

        let words = chinese.appendingPathComponent(ChineseData.wordsFile)
        try WordLexiconBuilder(rimeDictionaries: wordTables.map(table), names: nameWords).data().write(to: words, options: .atomic)
        let lexicon = try WordLexicon(contentsOf: words)
        print("\(lexicon.wordCount) words, \(nameWords.count) of them looked up, of up to \(lexicon.longestWord) characters, \(lexicon.syllabary.count) syllables")
        try BuildTransformer.run(directory: model, output: chinese.appendingPathComponent(ChineseData.modelFile))
        let annotations = try ["zh.xml", "zh_Hant.xml"].map { try Data(contentsOf: cldr.appendingPathComponent($0)) }
        try write(EmojiNames.table(fromAnnotations: annotations), to: chinese.appendingPathComponent(ChineseData.emojiFile))

        let syllables = Lexicon.syllables(fromRimeDictionary: try table("zi")).sorted()
        try write(syllables.joined(separator: "\n") + "\n", to: lists.appendingPathComponent(Lexicon.syllablesFile))
        let english = Lexicon.englishWords(fromRimeDictionary: try table("en"), abbreviations: try table("mixed"), limit: 30_000)
        try write(english.joined(separator: "\n") + "\n", to: lists.appendingPathComponent(Lexicon.englishWordsFile))
        print("word lists: \(syllables.count) syllables, \(english.count) English words")
    }

    /// A tracked word list, compressed when its name ends in `xz`.
    static func list(_ url: URL) throws -> String {
        guard url.pathExtension == "xz" else { return try String(contentsOf: url, encoding: .utf8) }
        return String(decoding: try (try NSData(contentsOf: url)).decompressed(using: .lzma), as: UTF8.self)
    }

    private static func write(_ text: String, to url: URL) throws { try text.write(to: url, atomically: true, encoding: .utf8) }
}
