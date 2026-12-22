import Foundation
import SuguChinese
import SuguRime

/// Builds the Chinese engine's data: its dictionary from rime-wanxiang's
/// tables, and the language model it reads sentences with.
enum BuildChinese {
    static func run(wanxiang: URL, model: URL, output: URL) throws {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let texts = try RimeSharedData.importedTables.map {
            try String(contentsOf: wanxiang.appendingPathComponent("dicts/\($0).dict.yaml"), encoding: .utf8)
        }
        let words = output.appendingPathComponent(ChineseData.wordsFile)
        try WordLexiconBuilder(rimeDictionaries: texts).data().write(to: words, options: .atomic)
        let lexicon = try WordLexicon(contentsOf: words)
        print("\(lexicon.wordCount) words of up to \(lexicon.longestWord) characters, \(lexicon.syllabary.count) syllables -> \(words.path)")
        try BuildTransformer.run(directory: model, output: output.appendingPathComponent(ChineseData.modelFile))
    }
}
