import Foundation
import SuguCore
@testable import SuguChinese
import Testing

@MainActor
@Suite struct ChineseConverterTests {
    @Test func contextIsReadFromWhereItWasBegun() {
        func window(_ tokens: Range<Int32>, _ last: Range<Int32>) -> Range<Int32> {
            let window = ChineseConverter.window(of: Array(tokens), reading: Array(last))
            return window.isEmpty ? 0..<0 : window.first!..<(window.last! + 1)
        }
        #expect(window(0..<10, 0..<0) == 0..<10)
        #expect(window(0..<200, 0..<0) == 152..<200)
        // Typed on: the same beginning, until it is too long.
        #expect(window(0..<202, 152..<200) == 152..<202)
        #expect(window(0..<232, 152..<202) == 152..<232)
        #expect(window(0..<233, 152..<232) == 185..<233)
        // Deleted: shorter, down to the usual length.
        #expect(window(0..<201, 152..<202) == 152..<201)
        #expect(window(0..<190, 152..<202) == 142..<190)
    }

    /// The model reads a context once, not again for each word chosen or
    /// each question about it.
    @Test func whatWasReadIsKept() throws {
        let resources = ChineseResources(words: Sample.words, model: try SentenceDecoderTests.model())
        let converter = ChineseConverter(resources: resources)
        converter.setContext("你好")
        let read = converter.charactersRead
        converter.setContext("你好")
        #expect(converter.charactersRead == read)
        let sentence = converter.convert("zhongguoren").first?.text
        let converted = converter.charactersRead
        #expect(converter.convert("zhongguoren").first?.text == sentence)
        converter.setContext("你好")
        _ = converter.convert("zhongguoren")
        #expect(converter.charactersRead == converted)
        converter.setChosen("中国")
        converter.setChosen("")
        #expect(converter.convert("zhongguoren").first?.text == sentence)
    }
}

/// The whole engine on its bundled data.
@MainActor
@Suite(.enabled(if: hasChineseData))
struct ChineseEngineTests {
    private func engine(_ scheme: PinyinScheme = .fullPinyin, fuzzy: Set<FuzzyPinyin> = [], userWords: [UserWord] = []) throws -> PinyinEngine {
        let resources = try Bundled.resources.get()
        #expect(resources.model != nil)
        let words = userWords.isEmpty ? nil : UserWordReader(resources: resources, scheme: scheme).lexicon(of: userWords)
        return PinyinEngine(converter: ChineseConverter(resources: resources, scheme: scheme, fuzzy: fuzzy, userWords: words), scheme: scheme)
    }

    private func candidates(_ reading: String, after context: String = "", in engine: PinyinEngine) -> [String] {
        engine.clear()
        engine.setLeftContext(context)
        engine.insert(reading)
        return engine.state.candidates.map(\.text)
    }

    @Test func wordsAndSentences() throws {
        let engine = try engine()
        for (reading, text) in [
            ("nihao", "你好"), ("woaibeijingtiananmen", "我爱北京天安门"), ("zhonghuarenmingongheguo", "中华人民共和国"),
            ("jintiantianqihenhao", "今天天气很好"), ("mingtianxiawuliangdiankaihui", "明天下午两点开会"), ("xi'an", "西安"),
            ("womenyiqiquchifanba", "我们一起去吃饭吧"), ("lvse", "绿色"), ("nver", "女儿"), ("jisuanji", "计算机"),
        ] { #expect(candidates(reading, in: engine).first == text) }
    }

    @Test func initialsAndUnfinishedSyllables() throws {
        let engine = try engine()
        for (reading, text) in [
            ("wxq", "微信群"), ("sjk", "数据库"), ("woxq", "我想起"), ("wxiangq", "我想起"), ("woxiangzh", "我想知道"),
            ("tamenshibs", "他们是不是"), ("bjdx", "北京大学"), ("zgrmghg", "中国人民共和国"), ("wobuzhid", "我不知道"),
        ] { #expect(candidates(reading, in: engine).prefix(3).contains(text), "\(reading)") }
        #expect(candidates("woaq", in: engine).prefix(5).contains("我爱去"))
        // Every letter on the way to a word offers something.
        for length in 1...12 { #expect(!candidates(String("zhuangchuang".prefix(length)), in: engine).isEmpty) }
    }

    @Test func slipsAreRead() throws {
        let engine = try engine()
        for (reading, text) in [("nihoa", "你好"), ("zhogn", "中"), ("hzongguo", "中国"), ("zhongugo", "中国")] {
            #expect(candidates(reading, in: engine).prefix(3).contains(text), "\(reading)")
        }
    }

    /// The same keys after different text.
    @Test func contextDecides() throws {
        let engine = try engine()
        for (context, reading, text) in [
            ("这个问题的", "shizhi", "实质"), ("我把闹钟的", "shijian", "时间"), ("这是历史上的重大", "shijian", "事件"),
            ("他每天早上都去公园", "paobu", "跑步"), ("请把门", "guanshang", "关上"),
        ] { #expect(candidates(reading, after: context, in: engine).first == text, "\(context)|\(reading)") }
    }

    @Test func fuzzyAndDoublePinyin() throws {
        #expect(candidates("zongguo", in: try engine(fuzzy: [.zZh])).first == "中国")
        #expect(candidates("sisi", in: try engine(fuzzy: [.sSh])).contains("实施"))
        for (scheme, reading) in [(PinyinScheme.xiaohe, "nihcuijp"), (.ziranma, "nihkuijx"), (.microsoft, "nihkuijx"), (.sogou, "nihkuijx"),
                                  (.ziguang, "nihqiijd"), (.abc, "nihkvijx"), (.pinyinPlusPlus, "nihdiijm")] {
            #expect(candidates(reading, in: try engine(scheme)).first == "你好世界", "\(scheme)")
        }
    }

    /// A word the dictionary lacks, once typed, comes back in sentences.
    @Test func userWordsJoinSentences() throws {
        let sentence = "wogensuguyueshuo", text = "我跟苏谷粤说"
        #expect(candidates(sentence, in: try engine()).first != text)
        for reading in ["suguyue", "suguyt", "su1gu3yue4"] {
            #expect(candidates(sentence, in: try engine(userWords: [UserWord(reading: reading, text: "苏谷粤", uses: 1, isAdded: false)])).first == text, "\(reading)")
        }
        let doublePinyin = try engine(.xiaohe, userWords: [UserWord(reading: "suguyt", text: "苏谷粤", uses: 1, isAdded: false)])
        #expect(candidates("wogfsuguytuo", in: doublePinyin).first == text)
    }

    /// Typed key by key, long input stays within the memory and time a
    /// keystroke may take, and converts whole.
    @Test func longInputStaysBounded() throws {
        let engine = try engine()
        let keys = String(repeating: "womenjintianxiawuyiqiqugongyuansanbuba", count: 6)
        engine.setLeftContext("你好")
        for key in keys { engine.insert(String(key)) }
        #expect(engine.state.candidates.first?.text.count == 84)
        #expect(engine.commitConverted()?.reading == keys)
    }

    @Test func charactersKnowTheirReadings() throws {
        let words = try Bundled.resources.get().words
        func reading(_ text: String) -> String? { words.reading(of: text)?.map(\.name).joined(separator: " ") }
        #expect(reading("银行行长") == "yin hang hang zhang")
        #expect(reading("重庆很重要") == "chong qing hen zhong yao")
        #expect(reading("音乐让人快乐") == "yin yue rang ren kuai le")
    }
}
