import Foundation
@testable import SuguChinese
import SuguCore
@testable import SuguEngines
import SuguInput
import SuguLearning
import Testing

/// Chinese typed into fields through the session, on the bundled data.
@MainActor
@Suite(.enabled(if: hasEngineData))
final class ChineseSessionTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("sugu-session-tests-\(UUID().uuidString)")

    deinit { try? FileManager.default.removeItem(at: root) }

    private struct Setup {
        var hub: EngineHub
        var store: LearnedStore
        var session: InputSession
        var field: Field

        @MainActor func type(_ keys: String) {
            for key in keys { _ = session.handle(KeyInput(keyCode: key == " " ? VirtualKey.space : 0, characters: String(key))) }
        }

        @MainActor func press(_ code: UInt16) { _ = session.handle(KeyInput(keyCode: code, characters: "")) }

        /// The candidates shown now.
        @MainActor var page: [String] { session.display.candidates?.candidates.map(\.text) ?? [] }

        @MainActor func choose(_ text: String) throws {
            for _ in 0..<60 where !page.contains(text) { press(VirtualKey.pageDown) }
            session.selectCandidate(onPage: try #require(page.firstIndex(of: text), "\(page)"))
        }
    }

    private func setUp(wordsDelay: Duration = .zero, _ change: (inout Preferences) -> Void = { _ in }) async throws -> Setup {
        var preferences = Preferences()
        preferences.enabledModes = [.chinese, .english]
        change(&preferences)
        let locations = EngineHub.Locations(chinese: engineDataDirectory.appendingPathComponent(ChineseData.folder), azooKey: root.appendingPathComponent("AzooKey"),
                                            models: root.appendingPathComponent("Models"), lexicon: engineDataDirectory.appendingPathComponent("Lexicon"))
        let store = try LearnedStore(url: root.appendingPathComponent("learned.sqlite"))
        let hub = EngineHub(locations: locations, preferences: preferences, store: store, version: "test", chineseWordsDelay: wordsDelay)
        await hub.waitUntilReady()
        let session = InputSession(preferences: preferences, engines: hub, store: store), field = Field()
        session.attach(field)
        return Setup(hub: hub, store: store, session: session, field: field)
    }

    /// What is learned is the word the dictionary has, so it is listed once
    /// in every script.
    @Test(arguments: ChineseScript.allCases) func aLearnedWordIsListedOnce(_ script: ChineseScript) async throws {
        let setup = try await setUp { $0.chineseScript = script }
        for (keys, text) in [("yanjiu", "研究"), ("gainian", "概念"), ("qiankuan", "欠款")] {
            setup.type(keys)
            let words = setup.page.filter { $0.count == text.count }
            if script != .japanese { #expect(words.contains(text)) }
            setup.press(VirtualKey.escape)
            setup.press(VirtualKey.escape)
            setup.store.learn(Commit(text: text, reading: keys), mode: .chinese, script: script)
            setup.hub.learnedWordsDidChange()
            await setup.hub.waitForLearnedWords()
            setup.type(keys)
            #expect(setup.page.filter { $0 == text }.count == 1)
            #expect(!setup.page.contains { $0.contains("硏") || $0.contains("槪") || $0.hasPrefix("缺") })
            setup.press(VirtualKey.escape)
            setup.press(VirtualKey.escape)
        }
        #expect(script == .japanese || Set(setup.store.allWords().map(\.text)) == ["研究", "概念", "欠款"])
    }

    /// A name picked a character at a time comes back whole, and the list
    /// of the user's choices has it and nothing else.
    @Test func aNameSpelledOutComesBackWhole() async throws {
        let setup = try await setUp()
        setup.type("jintiantianqihenhao ")
        setup.type("linzhixia")
        let first = try #require(setup.page.first)
        #expect(!setup.page.contains("林知夏"))
        for character in ["林", "知", "夏"] { try setup.choose(character) }
        #expect(setup.field.document == "今天天气很好林知夏")
        let choices = setup.store.allWords().filter(\.isUsersChoice)
        #expect(choices.map(\.text) == ["林知夏"] && choices.map(\.chosenOver) == [first])
        await setup.hub.waitForLearnedWords()
        setup.type("linzhixia")
        #expect(setup.page.contains("林知夏"))
    }

    /// Selected text is converted after the text it follows, not after what
    /// was typed last in another field.
    @Test func reconversionReadsItsOwnField() async throws {
        let setup = try await setUp { $0.learningEnabled = false }
        setup.field.document = "这是历史上的重大"
        setup.type("shijian")
        #expect(setup.page.first == "事件")
        setup.press(VirtualKey.escape)
        let other = Field()
        other.document = "请告诉我开会的"
        other.selection = "事件"
        setup.session.attach(other)
        #expect(setup.session.reconvertSelection())
        #expect(setup.page.first == "时间")
        // More than a composition holds is left alone.
        setup.press(VirtualKey.escape)
        let before = other.document
        for count in [15, 21] {
            other.selection = String(repeating: "时间", count: count)
            #expect(!setup.session.reconvertSelection())
            #expect(setup.session.isEmpty && other.marked.isEmpty && other.document == before)
        }
    }

    /// Words chosen already follow a change of script like the rest.
    @Test func aScriptChangeReachesChosenWords() async throws {
        let setup = try await setUp { $0.chineseScript = .traditional }
        setup.type("zhongguoguojia")
        try setup.choose("中國")
        #expect(setup.field.marked.hasPrefix("中國"))
        setup.session.preferences.chineseScript = .simplified
        #expect(setup.field.marked.hasPrefix("中国"))
        setup.type(" ")
        #expect(setup.field.document == "中国国家")
    }

    /// [ and ] take a character of the highlighted word, after the words
    /// chosen before it.
    @Test func bracketsKeepTheWordsChosenBefore() async throws {
        let setup = try await setUp()
        setup.type("beijingshanghai")
        try setup.choose("北京")
        setup.type("]")
        #expect(setup.field.document == "北京海")
        setup.type("shanghai[")
        #expect(setup.field.document == "北京海上")
        // Neither teaches the word it was taken from, or what they make up.
        #expect(setup.store.allWords(mode: .chinese).map(\.text) == ["北京"])
    }

    /// A rare character chosen a few times is near, but not before the one
    /// that is nearly always meant; one the user added leads.
    @Test func learnedCharactersDoNotTakeOver() async throws {
        let setup = try await setUp()
        for (reading, text) in [("shi", "拭"), ("yi", "翊"), ("li", "蠡")] {
            for _ in 0..<3 { setup.store.learn(Commit(text: text, reading: reading), mode: .chinese) }
            setup.hub.learnedWordsDidChange()
            await setup.hub.waitForLearnedWords()
            setup.type(reading)
            let first = setup.page
            #expect(first.first != text && first.contains(text), "\(first)")
            // The list keeps its order as more of it loads.
            for _ in 0..<12 { setup.press(VirtualKey.pageDown) }
            for _ in 0..<12 { setup.press(VirtualKey.pageUp) }
            #expect(setup.page == first)
            setup.press(VirtualKey.escape)
        }
        // Learned one after another, they do not fill the page.
        for text in ["弑", "嗜", "噬", "拭", "恃", "舐"] { setup.store.learn(Commit(text: text, reading: "shi"), mode: .chinese) }
        setup.hub.learnedWordsDidChange()
        await setup.hub.waitForLearnedWords()
        setup.type("shi")
        #expect(setup.page.filter("弑嗜噬拭恃舐".contains).count == 2 && setup.page.contains("时"), "\(setup.page)")
        setup.press(VirtualKey.escape)
        setup.store.addUserWord(reading: "yi", text: "翊", mode: .chinese)
        setup.type("yi")
        #expect(setup.page.first == "翊")
    }

    /// Words reach the engine though more keep being learned, and a deleted
    /// one leaves it at once.
    @Test func wordsKeepUpWithTyping() async throws {
        let setup = try await setUp(wordsDelay: .milliseconds(100))
        let engine = try #require(setup.hub.engine(for: .chinese))
        func first() -> String? {
            defer { engine.clear() }
            engine.setLeftContext("")
            engine.insert("wogensuguyueshuo")
            return engine.state.candidates.first?.text
        }
        func learn(_ text: String, _ reading: String) {
            setup.store.learn(Commit(text: text, reading: reading), mode: .chinese)
            setup.hub.learnedWordsDidChange()
        }
        learn("苏谷粤", "suguyue")
        let started = ContinuousClock.now
        while first() != "我跟苏谷粤说", ContinuousClock.now - started < .seconds(20) {
            learn("你好", "nihao")
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(first() == "我跟苏谷粤说")

        let patient = try await setUp(wordsDelay: .seconds(600))
        patient.store.learn(Commit(text: "你好", reading: "nihao"), mode: .chinese)
        patient.hub.learnedWordsDidChange()
        patient.store.delete(ids: patient.store.allWords(mode: .chinese).filter { $0.text == "苏谷粤" }.map(\.id))
        patient.hub.learnedWordsDidChange()
        await patient.hub.waitForLearnedWords()
        let other = try #require(patient.hub.engine(for: .chinese))
        other.insert("wogensuguyueshuo")
        #expect(other.state.candidates.first?.text != "我跟苏谷粤说")
    }

    /// Held down, a key types on: the start is committed as the rest grows.
    @Test func aHeldKeyKeepsTyping() async throws {
        let setup = try await setUp()
        setup.type(String(repeating: "a", count: 200))
        #expect(!setup.field.document.isEmpty)
        #expect(setup.field.marked.filter { $0 != " " }.count <= PinyinEngine.longest)
        setup.press(VirtualKey.returnKey)
        #expect(setup.field.marked.isEmpty)
    }
}

@MainActor
private final class Field: InputClient {
    var bundleIdentifier: String? = "com.example.editor"
    var document = ""
    var marked = ""
    var selection: String?

    func commit(_ text: String) {
        document += text
        marked = ""
    }

    func setMarkedText(_ segments: [CompositionSegment], caret: Int) { marked = segments.map(\.text).joined() }
    func textBeforeCaret(limit: Int) -> String? { String(document.suffix(limit)) }
    func textAfterCaret(limit: Int) -> String? { "" }
    func deleteBeforeCaret(count: Int) -> Bool { false }
    func selectedText() -> String? { selection }
}
