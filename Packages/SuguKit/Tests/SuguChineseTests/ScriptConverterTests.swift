import Foundation
@testable import SuguChinese
import SuguCore
import Testing

/// The rules on tables small enough to know all of, then the bundled ones.
@Suite struct ScriptConverterTests {
    private static let dictionaries = [
        "CJK_Compatibility_Ideographs": "\u{F900}\t豈\n",
        "JPShinjitaiCharacters": "国\t國\n弁\t辨 瓣 辯\n欠\t缺\n訳\t譯\n研\t硏\n郷\t鄕\n弍\t貳\n弐\t貳\n# @reverse-prefer: 貳 弐\n",
        "TSPhrases": "乾坤\t乾坤\n",
        "TSCharacters": "乾\t干 乾\n頭\t头\n髮\t发\n發\t发\n裏\t里\n麵\t面\n國\t国\n體\t体\n電\t电\n腦\t脑\n軟\t软\n# @tofu-risk: 鿁\n䲁\t䲁 鳚\n",
        "STPhrases": "头发\t頭髮\n干面\t乾麵\n",
        "STCharacters": "头\t頭\n发\t發 髮\n里\t裏 里\n国\t國\n体\t體\n电\t電\n脑\t腦\n软\t軟\n",
        "TWPhrases": "軟體包\t套件\n",
        "TWVariantsPhrases": "",
        "TWVariants": "裏\t裡\n",
        "HKPhrases": "",
        "HKVariantsPhrases": "",
        "HKVariants": "裏\t裏\n",
    ]

    private func tables() throws -> Data {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("sugu-scripts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for (name, text) in Self.dictionaries { try Data(text.utf8).write(to: folder.appendingPathComponent("\(name).txt")) }
        return try ScriptTablesBuilder(openCCDictionaries: folder).data()
    }

    @Test func longerWordsComeFirst() throws {
        let converter = try ScriptConverter(data: NSData(data: tables()))
        #expect(converter.convert("头发干面发", to: .traditional) == "頭髮乾麵發")
        #expect(converter.convert("乾坤頭髮乾", to: .simplified) == "乾坤头发干")
        // Of a character with several, the first.
        #expect(converter.convert("里", to: .traditional) == "裏")
    }

    @Test func regionsHaveTheirOwn() throws {
        let converter = try ScriptConverter(data: NSData(data: tables()))
        #expect(converter.convert("头里", to: .traditionalTaiwan) == "頭裡")
        #expect(converter.convert("头里", to: .traditionalHongKong) == "頭裏")
        // A region's word is found in text of any script.
        #expect(converter.convert("软体包", to: .traditionalTaiwan) == "套件")
        #expect(converter.convert("軟體包", to: .traditionalTaiwan) == "套件")
        #expect(converter.convert("软体", to: .traditionalTaiwan) == "軟體")
        #expect(converter.convert("国贰", to: .japanese) == "国贰")
        #expect(converter.convert("貳", to: .japanese) == "弐")
    }

    @Test func otherFormsAreReadToo() throws {
        let converter = try ScriptConverter(data: NSData(data: tables()))
        #expect(converter.convert("\u{F900}", to: .simplified) == "豈")
        #expect(converter.convert("䲁", to: .simplified) == "鳚")
        for script in ChineseScript.allCases {
            #expect(converter.convert("", to: script).isEmpty)
            #expect(converter.convert("abc 123", to: script) == "abc 123")
            // Outside the tables, and outside the plane they are in.
            #expect(converter.convert("かな👍🏽𠮷e\u{301}", to: script) == "かな👍🏽𠮷e\u{301}")
        }
    }

    /// What Chinese writes as another character is Japanese only in text
    /// known to be; old printing forms are read, never written.
    @Test func japaneseFormsLeaveChineseAlone() throws {
        let converter = try ScriptConverter(data: NSData(data: tables()))
        for script in [ChineseScript.simplified, .traditional] {
            #expect(converter.convert("欠弁研", to: script) == "欠弁研")
            #expect(converter.convert("欠弁研", from: .japanese, to: script) == "缺辨研")
            #expect(converter.convert("訳", to: script) == "譯")
            #expect(converter.convert("郷", to: script) == "鄉")
        }
        #expect(converter.convert("硏鄕", to: .simplified) == "研鄉")
        #expect(converter.convert("鄉", to: .japanese) == "郷")
    }

    /// A damaged file is refused, or read without harm.
    @Test func damageIsRefused() throws {
        let data = try tables()
        for length in [0, 3, 15, 16, 40, data.count / 2, data.count - 1] {
            #expect(throws: (any Error).self) { try ScriptConverter(data: NSData(data: data.prefix(length))) }
        }
        var random = Seeded(state: 7)
        for _ in 0..<3000 {
            var damaged = data
            damaged[Int.random(in: 0..<data.count, using: &random)] = UInt8.random(in: 0...255, using: &random)
            guard let converter = try? ScriptConverter(data: NSData(data: damaged)) else { continue }
            for script in ChineseScript.allCases { _ = converter.convert("头发干面里乾坤軟體包國\u{F900}", to: script) }
        }
        #expect(throws: (any Error).self) { try ScriptConverter(contentsOf: URL(fileURLWithPath: "/nonexistent")) }
    }

    @Test(.enabled(if: hasChineseData)) func bundledTablesConvert() throws {
        let converter = try ScriptConverter(contentsOf: chineseDataDirectory.appendingPathComponent(ChineseData.scriptsFile))
        func check(_ text: String, _ script: ChineseScript, _ expected: String, _ location: SourceLocation = #_sourceLocation) {
            #expect(converter.convert(text, to: script) == expected, sourceLocation: location)
        }
        check("头发和发现", .traditional, "頭髮和發現")
        check("这里的面条", .traditionalTaiwan, "這裡的麵條")
        check("头发", .traditionalHongKong, "頭髮")
        check("横滨的广场", .japanese, "横浜的広場")
        check("方便面", .japanese, "方便麺")
        check("這是歷史上的重大事件", .simplified, "这是历史上的重大事件")
        check("乾隆皇帝喝乾了", .simplified, "乾隆皇帝喝干了")
        let everyday = "研究概念翻译欠款给予停泊郎瓶萌慎"
        check(everyday, .simplified, everyday)
        check("研究概念翻译欠款给予停泊", .traditional, "研究概念翻譯欠款給予停泊")
        check("故乡的矿石", .japanese, "故郷的鉱石")
        #expect(converter.convert("神戸と渋谷の芸術", from: .japanese, to: .simplified) == "神户と涩谷の艺术")
    }

    /// Typed in any script, a word is stored as the dictionary has it.
    @Test(.enabled(if: hasChineseData)) func dictionaryWordsKeepTheirForm() throws {
        let converter = try ScriptConverter(contentsOf: chineseDataDirectory.appendingPathComponent(ChineseData.scriptsFile))
        let lexicon = try WordLexicon(contentsOf: chineseDataDirectory.appendingPathComponent(ChineseData.wordsFile))
        var words = 0, changed = 0
        for length in 1...lexicon.longestWord {
            for word in stride(from: 0, to: lexicon.tables[length - 1].count, by: 20) {
                let text = lexicon.text(length: length, word: word)
                words += 1
                if converter.convert(text, to: .simplified) != text { changed += 1 }
            }
        }
        // The few that change are Traditional or rare forms.
        #expect(changed * 200 < words)
    }
}
