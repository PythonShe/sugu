import Foundation
import SuguCore
@testable import SuguChinese

/// The engine's bundled data, built by `scripts/build-data.sh`. Tests of
/// what it converts are skipped without it.
let chineseDataDirectory = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Data/\(ChineseData.folder)")
let hasChineseData = FileManager.default.fileExists(atPath: chineseDataDirectory.appendingPathComponent(ChineseData.modelFile).path)

enum Bundled {
    static let resources = Result { try ChineseResources(directory: chineseDataDirectory) }
}

/// A dictionary small enough to know all of.
enum Sample {
    static let dictionary = """
    ---
    name: sample
    ...
    你\tnǐ\t9000
    好\thǎo\t9000
    好\thào\t300
    号\thào\t3000
    是\tshì\t9500
    事\tshì\t3000
    市\tshì\t2500
    时\tshí\t2600
    十\tshí\t2400
    吗\tma\t4000
    妈\tmā\t2000
    麻\tmá\t500
    西\txī\t2000
    安\tān\t2000
    先\txiān\t2500
    现\txiàn\t2400
    线\txiàn\t1500
    呀\tya\t900
    眼\tyǎn\t1500
    中\tzhōng\t5000
    国\tguó\t5000
    人\trén\t8000
    总\tzǒng\t1500
    绿\tlǜ\t700
    色\tsè\t1500
    女\tnǚ\t2200
    儿\tér\t2000
    爱\tài\t3000
    啊\ta\t1500
    恩\tēn\t500
    方\tfāng\t2100
    案\tàn\t1000
    反\tfǎn\t900
    感\tgǎn\t1400
    嗯\tng\t100
    呣\tm\t50
    学\txué\t3000
    生\tshēng\t4000
    声\tshēng\t2000
    身\tshēn\t2000
    前\tqián\t2500
    英\tyīng\t1500
    你好\tnǐ hǎo\t5000
    时候\tshí hòu\t3000
    候\thòu\t700
    西安\txī ān\t1200
    中国\tzhōng guó\t6000
    中国人\tzhōng guó rén\t2000
    女儿\tnǚ ér\t1500
    绿色\tlǜ sè\t1000
    方案\tfāng àn\t1500
    反感\tfǎn gǎn\t300
    学生\txué shēng\t2500
    妈妈\tmā ma\t2500
    先生\txiān sheng\t2500
    生\tsheng\t20
    身\tshen\t10
    broken line
    坏\tbad reading\t9
    """

    static let resources: ChineseResources = {
        let builder = WordLexiconBuilder(rimeDictionaries: [dictionary])
        return ChineseResources(words: try! builder.lexicon(), model: nil)
    }()

    static var words: WordLexicon { resources.words }
    static var syllabary: Syllabary { words.syllabary }

    static func id(_ name: String) -> Syllabary.ID { syllabary.id(of: name)! }
}

/// The same numbers on every run.
struct Seeded: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

func temporaryFile(_ data: Data) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("sugu-chinese-\(UUID().uuidString)")
    try data.write(to: url)
    return url
}
