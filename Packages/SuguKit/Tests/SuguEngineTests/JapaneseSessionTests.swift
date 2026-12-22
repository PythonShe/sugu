import Foundation
import SuguCore
@testable import SuguEngines
import SuguInput
import SuguLearning
import Testing

/// Japanese chosen from the list while typing, through the session and the
/// real converter.
@MainActor
@Suite(.enabled(if: hasEngineData))
final class JapaneseSessionTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("sugu-session-tests-\(UUID().uuidString)")
    private let store: LearnedStore
    private let hub: EngineHub
    private let session: InputSession
    private let field = Field()

    init() async throws {
        var preferences = Preferences()
        preferences.enabledModes = [.japanese, .english]
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = try LearnedStore(url: root.appendingPathComponent("learned.sqlite"))
        hub = EngineHub(
            locations: .init(chinese: engineDataDirectory.appendingPathComponent("Chinese"), azooKey: root.appendingPathComponent("AzooKey"),
                             models: root.appendingPathComponent("Models"), lexicon: engineDataDirectory.appendingPathComponent("Lexicon"),
                             languageModels: engineDataDirectory.appendingPathComponent("LM")),
            preferences: preferences, store: store, version: "test", chineseWordsDelay: .zero
        )
        hub.prepare(.japanese)
        await hub.waitForJapaneseDictionary()
        session = InputSession(preferences: preferences, engines: hub, store: store)
        session.attach(field)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    private func type(_ keys: String) {
        for key in keys { _ = session.handle(KeyInput(keyCode: key == " " ? VirtualKey.space : 0, characters: String(key))) }
    }

    private func press(_ code: UInt16, _ modifiers: KeyModifiers = []) { _ = session.handle(KeyInput(keyCode: code, characters: "", modifiers: modifiers)) }

    private var page: [String] { session.display.candidates?.candidates.map(\.text) ?? [] }

    private func choose(_ text: String) throws {
        for _ in 0..<60 where !page.contains(text) { press(VirtualKey.pageDown) }
        session.selectCandidate(onPage: try #require(page.firstIndex(of: text), "\(page)"))
    }

    private func change(_ change: (inout Preferences) -> Void) {
        var preferences = session.preferences
        change(&preferences)
        hub.apply(preferences)
        session.preferences = preferences
    }

    /// A word for the start of the input leaves the rest composing, which
    /// converts and commits with it.
    @Test func choosingAClauseKeepsTheRest() throws {
        change { $0.candidatesPerPage = 10 }
        type("ashitanokaiginodenwa")
        try choose("明日の")
        #expect(field.document == "")
        #expect(field.marked == "明日のかいぎのでんわ")
        type(" ")
        press(VirtualKey.returnKey)
        #expect(field.document == "明日の会議の電話")
        #expect(store.lookup("あしたの", mode: .japanese).map(\.text) == ["明日の"])
        #expect(!store.lookup("あしたのかいぎのでんわ", mode: .japanese).contains { $0.text == "明日の" })
    }

    /// Gone to, a word for the start shows with the input it leaves.
    /// Return and a lost focus commit that, and a letter types on after it.
    @Test func aClauseShowsWithTheRest() throws {
        change { $0.candidatesPerPage = 10 }
        func goTo(_ text: String) throws {
            type("ashitanokaiginodenwa")
            let row = try #require(page.firstIndex(of: text))
            for _ in 0...row { press(VirtualKey.down) }
            #expect(field.marked == "明日のかいぎのでんわ")
        }
        try goTo("明日の")
        press(VirtualKey.returnKey)
        #expect(field.document == "明日のかいぎのでんわ" && session.isEmpty)
        field.document = ""
        try goTo("明日の")
        session.commitComposition()
        #expect(field.document == "明日のかいぎのでんわ" && session.isEmpty)
        field.document = ""
        try goTo("明日の")
        type("ha")
        #expect(field.document == "" && field.marked == "明日のかいぎのでんわは")
    }

    /// Delete right after a choice takes it back whole; later it takes back
    /// what was typed since first, and never loses any of it.
    @Test func deleteTakesTheChoiceBack() throws {
        change { $0.candidatesPerPage = 10 }
        type("ashitanokaiginodenwa")
        try choose("明日の")
        #expect(field.marked == "明日のかいぎのでんわ")
        press(VirtualKey.delete)
        #expect(field.marked == "あしたのかいぎのでんわ")
        try choose("明日の")
        type("no")
        press(VirtualKey.home)
        press(VirtualKey.delete)
        #expect(field.marked == "あしたのかいぎのでんわの")
    }

    /// z/ after a chosen clause is the symbol, and leaves the choice.
    @Test func aSymbolByZKeepsTheChoice() throws {
        change { $0.candidatesPerPage = 10 }
        type("ashitanoz")
        try choose("明日の")
        #expect(field.marked == "明日のz")
        type("/")
        #expect(field.marked == "明日の・")
    }

    /// A prediction is learned as it is read: はし is not taught as 走る.
    /// Undoing it goes back to what was typed.
    @Test func aPredictionTeachesItsOwnReading() throws {
        type("hashi")
        try choose("走る")
        #expect(field.document == "走る")
        #expect(store.lookup("はしる", mode: .japanese).map(\.text) == ["走る"])
        #expect(store.lookup("はし", mode: .japanese).isEmpty)
        #expect(store.allWords().allSatisfy { $0.chosenOver == nil })
        press(VirtualKey.delete, .control)
        #expect(field.document == "" && store.allWords().isEmpty)
        #expect(session.display.candidates?.candidates.contains { $0.text == "橋" } == true)
    }
}
