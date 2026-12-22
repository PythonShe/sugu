import Foundation
@testable import SuguChinese
import SuguCore
@testable import SuguEngines
import SuguInput
import SuguLearning
@testable import SuguRime
import Testing

/// Sugu's own Chinese engine as the hub sets it up, on the bundled data.
/// librime is never started: it keeps process-wide state, which
/// `RimeEngineTests` has.
@MainActor
@Suite(.enabled(if: hasEngineData && FileManager.default.fileExists(atPath: engineDataDirectory.appendingPathComponent("Chinese/model.bin").path)))
struct ChineseHostTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("sugu-host-tests-\(UUID().uuidString)")

    private var locations: EngineHub.Locations {
        .init(chinese: engineDataDirectory.appendingPathComponent("Chinese"), rimeShared: engineDataDirectory.appendingPathComponent("Rime"), rimeUser: root.appendingPathComponent("Rime"),
              azooKey: root.appendingPathComponent("AzooKey"), models: root.appendingPathComponent("Models"), lexicon: engineDataDirectory.appendingPathComponent("Lexicon"))
    }

    private func makeStore() throws -> LearnedStore { try LearnedStore(url: root.appendingPathComponent("learned.sqlite")) }

    private func hub(store: LearnedStore? = nil, _ change: (inout Preferences) -> Void = { _ in }) async -> EngineHub {
        var preferences = Preferences()
        change(&preferences)
        let hub = EngineHub(locations: locations, preferences: preferences, store: store, version: "test", chineseWordsDelay: .zero)
        await hub.waitUntilReady()
        return hub
    }

    private func first(_ keys: String, after context: String = "", in hub: EngineHub) throws -> String? {
        let engine = try #require(hub.engine(for: .chinese))
        defer { engine.clear() }
        engine.setLeftContext(context)
        engine.insert(keys)
        return engine.traits.composition == .sentence ? engine.state.markedText : engine.state.candidates.first?.text
    }

    @Test func itIsReadyWithoutLibrime() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let hub = await hub()
        #expect(hub.engine(for: .chinese) is PinyinEngine)
        #expect(try first("nihao", in: hub) == "你好")
        #expect(!hub.isFailing(.chinese))
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("Rime").path))
        // Engines are asked for before one is there: the caller is told.
        var ready: [InputMode] = []
        let late = EngineHub(locations: locations, preferences: Preferences(), store: nil, version: "test")
        late.onEngineReady = { ready.append($0) }
        #expect(late.engine(for: .chinese) == nil)
        await late.waitUntilReady()
        #expect(ready == [.chinese] && late.engine(for: .chinese) != nil)
    }

    @Test func settingsMakeAnotherEngine() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let hub = await hub()
        var preferences = Preferences()
        preferences.pinyinScheme = .xiaohe
        hub.apply(preferences)
        #expect(try first("nihc", in: hub) == "你好")
        preferences.pinyinScheme = .fullPinyin
        preferences.fuzzyPinyin = [.zZh]
        hub.apply(preferences)
        #expect(try first("zongguo", in: hub) == "中国")
        preferences.chineseKeyboard = .zhuyin
        hub.apply(preferences)
        #expect(try first("su3cl3", in: hub) == "你好")
        // One asked for during a composition waits for its end.
        let composing = try #require(hub.engine(for: .chinese))
        composing.insert("su3")
        preferences.chineseKeyboard = .pinyin
        hub.apply(preferences)
        #expect(hub.engine(for: .chinese) === composing && composing.state.markedText == "你")
        composing.clear()
        while hub.engine(for: .chinese) === composing { try await Task.sleep(for: .milliseconds(20)) }
        #expect(hub.engine(for: .chinese) is PinyinEngine)
    }

    @Test func textIsInTheScriptInUse() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let hub = await hub { $0.chineseScript = .traditional }
        #expect(try first("zhongguo", in: hub) == "中國")
        // What came before reads the same in either script.
        #expect(try first("shijian", after: "這是歷史上的重大", in: hub) == "事件")
        hub.setChineseScript(.japanese)
        #expect(try first("dongjing", in: hub) == "東京")
        #expect(try first("hengbin", in: hub) == "横浜")
        hub.setChineseScript(.simplified)
        #expect(try first("zhongguo", in: hub) == "中国")
        let traditional = await self.hub { $0.chineseScript = .traditional; $0.chineseKeyboard = .zhuyin }
        #expect(try first("5j/ eji6", in: traditional) == "中國")
    }

    /// Words from the store take part in sentences, in the script in use,
    /// and leave with the store's.
    @Test func learnedWordsJoinSentences() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(), hub = await hub(store: store)
        #expect(try first("wogensuguyueshuo", in: hub) != "我跟苏谷粤说")
        store.learn(Commit(text: "蘇谷粵", reading: "suguyue"), mode: .chinese, script: .traditional)
        hub.learnedWordsDidChange()
        await hub.waitForLearnedWords()
        #expect(try first("wogensuguyueshuo", in: hub) == "我跟苏谷粤说")
        hub.setChineseScript(.traditional)
        #expect(try first("wogensuguyueshuo", in: hub) == "我跟蘇谷粵說")
        hub.setChineseScript(.simplified)
        // They outlast the engine they were given to.
        var preferences = Preferences()
        preferences.pinyinScheme = .xiaohe
        hub.apply(preferences)
        await hub.waitForLearnedWords()
        #expect(try first("wogfsuguytuo", in: hub) == "我跟苏谷粤说")
        store.deleteAll(mode: .chinese)
        hub.learnedWordsDidChange()
        await hub.waitForLearnedWords()
        #expect(try first("wogfsuguytuo", in: hub) != "我跟苏谷粤说")
    }

    /// Deleted words do not stay behind in the file librime read them from.
    @Test func librimesWordsAreRemoved() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try RimeUserDictionary.write("苏谷粤\tsu gu yue\t1\n", in: locations.rimeUser)
        let hub = await hub(store: try makeStore())
        let file = RimeUserDictionary.file(in: locations.rimeUser)
        for _ in 0..<100 where FileManager.default.fileExists(atPath: file.path) { try await Task.sleep(for: .milliseconds(20)) }
        #expect(!FileManager.default.fileExists(atPath: file.path))
        withExtendedLifetime(hub) {}
    }

    @Test func textIsReadBackAsKeys() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let hub = await hub()
        #expect(hub.chineseReading(of: "西安银行") == "xi'anyinhang")
        #expect(hub.chineseReading(of: "銀行") == "yinhang")
        #expect(hub.pinyin(of: "绿色") == "lvse")
        #expect(hub.chineseReading(of: "abc") == nil)
        #expect(await self.hub { $0.pinyinScheme = .xiaohe }.chineseReading(of: "中国") == "vsgo")
        #expect(await self.hub { $0.chineseKeyboard = .zhuyin }.chineseReading(of: "妈妈") == "ma1ma5")
    }

    /// After a crash loop the model, the likeliest cause, waits; the
    /// dictionary alone still converts.
    @Test func recoveryGoesWithoutTheModel() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let hub = EngineHub(locations: locations, preferences: Preferences(), store: nil, version: "test")
        hub.recoverFromCrashLoop()
        await hub.waitUntilReady()
        #expect(try first("nihao", in: hub) == "你好")
        #expect(try first("zhonghuarenmingongheguo", in: hub) == "中华人民共和国")
        // Without it a context changes nothing.
        #expect(try first("shijian", after: "这是历史上的重大", in: hub) == first("shijian", in: hub))
    }

    // MARK: Zhuyin

    @Test func zhuyinConvertsAndChooses() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let hub = await hub { $0.chineseKeyboard = .zhuyin }
        let engine = try #require(hub.engine(for: .chinese) as? ZhuyinEngine)
        engine.insert("su3cl3a87")
        #expect(engine.state.markedText == "你好嗎" || engine.state.markedText == "你好吗")
        #expect(engine.state.reading == "ni3hao3ma5")
        #expect(engine.commitConverted()?.text == "你好吗")
        engine.insert("g4")
        #expect(engine.convert())
        let index = try #require(engine.state.candidates.firstIndex { $0.text == "事" })
        #expect(engine.select(index) == .continued && engine.state.markedText == "事")
        // The context picks among homophones.
        engine.clear()
        engine.setLeftContext("这是历史上的重大")
        engine.insert("g4ru04")
        #expect(engine.state.markedText == "事件")
    }
}

/// The double-pinyin layouts are what librime's schemes type, rule by rule.
@Suite(.enabled(if: hasEngineData))
struct DoublePinyinTests {
    @Test(arguments: PinyinScheme.allCases.filter { $0 != .fullPinyin })
    func layoutsMatchTheSchemes(scheme: PinyinScheme) throws {
        let syllables = Lexicon.load(Lexicon.syllablesFile, in: engineDataDirectory.appendingPathComponent("Lexicon"))
        let rules = try RimeSchema(scheme: scheme).algebraPatches.flatMap { try #require(SpellingAlgebra.rules(patch: $0, in: engineDataDirectory.appendingPathComponent("Rime"))) }
        let algebra = SpellingAlgebra(rules: rules), layout = try #require(DoublePinyin.layout(of: scheme))
        for syllable in syllables.sorted() where syllable.contains(where: "aeiouv".contains) {
            let expected = Set(algebra.spellings(of: syllable).map(\.text)).filter { $0.count == 2 }
            // v for ü also where a scheme has it on u alone (jv).
            let keys = Set(layout.keys(for: syllable)).filter { expected.contains($0) || !("jqxy".contains($0.prefix(1)) && $0.hasSuffix("v")) }
            #expect(keys == expected, "\(scheme) \(syllable)")
        }
    }
}
