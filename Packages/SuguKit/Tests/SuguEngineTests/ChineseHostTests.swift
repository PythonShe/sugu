import Foundation
@testable import SuguChinese
import SuguCore
@testable import SuguEngines
import SuguInput
import SuguLearning
import Testing

/// The Chinese engine as the hub sets it up, on the bundled data.
@MainActor
@Suite(.enabled(if: hasEngineData))
struct ChineseHostTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("sugu-host-tests-\(UUID().uuidString)")

    private var locations: EngineHub.Locations { locations(chinese: engineDataDirectory.appendingPathComponent(ChineseData.folder)) }

    private func locations(chinese: URL) -> EngineHub.Locations {
        .init(chinese: chinese, azooKey: root.appendingPathComponent("AzooKey"), models: root.appendingPathComponent("Models"), lexicon: engineDataDirectory.appendingPathComponent("Lexicon"))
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

    @Test func itTellsWhenItIsReady() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let hub = await hub()
        #expect(hub.engine(for: .chinese) is PinyinEngine)
        #expect(try first("nihao", in: hub) == "你好")
        #expect(!hub.isFailing(.chinese))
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

    /// Files that do not load are tried again, and the mode is known to
    /// fail meanwhile.
    @Test func missingDataIsTriedAgain() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("Chinese")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let hub = EngineHub(locations: locations(chinese: folder), preferences: Preferences(), store: nil, version: "test")
        #expect(!hub.isFailing(.chinese))
        await hub.waitUntilReady()
        #expect(hub.engine(for: .chinese) == nil && hub.isFailing(.chinese))
        for name in [ChineseData.wordsFile, ChineseData.modelFile] {
            try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent(name), withDestinationURL: locations.chinese.appendingPathComponent(name))
        }
        // A key a moment later does not read them again.
        hub.prepare(.chinese)
        await hub.waitUntilReady()
        #expect(hub.isFailing(.chinese))
        hub.retryChinese()
        await hub.waitUntilReady()
        #expect(!hub.isFailing(.chinese))
        #expect(try first("nihao", in: hub) == "你好")
    }

    @Test func textIsReadBackAsKeys() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let hub = await hub()
        #expect(hub.chineseReading(of: "西安银行") == "xi'anyinhang")
        #expect(hub.chineseReading(of: "銀行") == "yinhang")
        #expect(hub.pinyin(of: "绿色") == "lvse")
        #expect(hub.chineseReading(of: "abc") == nil)
        // Also before Chinese has loaded, for a word added meanwhile.
        #expect(EngineHub(locations: locations, preferences: Preferences(), store: nil, version: "test").pinyin(of: "綠色") == "lvse")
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

    /// The model is not so much as opened until the recovery is over, and
    /// then taken up between compositions.
    @Test func theModelIsLoadedOnceRecovered() async throws {
        var configuration = ChineseHost.Configuration(keyboard: .pinyin, scheme: .fullPinyin, fuzzy: [], usesModel: false)
        let host = ChineseHost(locations: locations, configuration: configuration, script: .simplified, store: nil)
        await host.waitUntilReady()
        #expect(host.resources != nil && host.resources?.model == nil)
        let engine = try #require(host.engine)
        engine.insert("nihao")
        configuration.usesModel = true
        host.apply(configuration)
        let started = ContinuousClock.now
        while host.resources?.model == nil {
            try #require(ContinuousClock.now - started < .seconds(20))
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(host.engine === engine && engine.state.reading == "nihao")
        engine.clear()
        await host.waitUntilReady()
        #expect(host.engine !== engine && host.error == nil)
        host.engine?.setLeftContext("这是历史上的重大")
        host.engine?.insert("shijian")
        #expect(host.engine?.state.candidates.first?.text == "事件")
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
