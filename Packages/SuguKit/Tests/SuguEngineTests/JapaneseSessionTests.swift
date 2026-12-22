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
        preferences.japaneseSpaceChooses = true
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

    /// The first row is what was typed, an n still open read as ん, and
    /// never a longer word.
    @Test(arguments: [("jikan", "時間"), ("hashi", "橋"), ("hana", "花"), ("watashihagakuseidesu", "私は学生です")])
    func spaceCommitsWhatWasTyped(_ keys: String, _ text: String) {
        type(keys)
        #expect(page.first == text)
        #expect(session.display.candidates?.highlightedIndex == 0)
        type(" ")
        #expect(field.document == text)
        #expect(session.isEmpty)
    }

    /// Without predictions the list still opens, with conversions alone.
    @Test func hidingPredictionsLeavesTheConversions() {
        type("jikan")
        #expect(page.contains("時間が"))
        press(VirtualKey.escape)
        change { $0.japanesePredictions = false }
        type("jikan")
        #expect(page.first == "時間" && !page.contains("時間が"))
    }

    /// Turned on in the middle of a word, the list on screen is the one
    /// Space chooses from.
    @Test func turningItOnRebuildsTheList() {
        change { $0.japaneseSpaceChooses = false }
        type("jikan")
        #expect(page.first == "時間が" && session.display.candidates?.highlightedIndex == nil)
        change { $0.japaneseSpaceChooses = true }
        #expect(page.first == "時間")
        type(" ")
        #expect(field.document == "時間")
    }

    /// A word for the start of the input leaves the rest composing, however
    /// Space is set; the rest converts and commits with it.
    @Test(arguments: [true, false]) func choosingAClauseKeepsTheRest(_ spaceChooses: Bool) throws {
        change { $0.japaneseSpaceChooses = spaceChooses; $0.candidatesPerPage = 10 }
        type("ashitanokaiginodenwa")
        try choose("明日の")
        #expect(field.document == "")
        #expect(field.marked == "明日のかいぎのでんわ")
        type(" ")
        if !spaceChooses { press(VirtualKey.returnKey) }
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
            for _ in 0..<row { press(VirtualKey.down) }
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
        type("ashitanokaigi")
        try choose("明日の")
        #expect(field.marked == "明日のかいぎ")
        press(VirtualKey.delete)
        #expect(field.marked == "あしたのかいぎ")
        try choose("明日の")
        type("no")
        press(VirtualKey.home)
        press(VirtualKey.delete)
        #expect(field.marked == "あしたのかいぎの")
        try choose("明日の")
        press(VirtualKey.end)
        type("a")
        press(VirtualKey.delete)
        #expect(field.marked == "明日のかいぎの")
        for _ in 0..<4 { press(VirtualKey.forwardDelete) }
        press(VirtualKey.home)
        for _ in 0..<4 { press(VirtualKey.forwardDelete) }
        #expect(field.marked == "あしたの")
    }

    /// A prediction is learned as it is read: はし is not taught as 走る.
    /// Undoing it goes back to what was typed.
    @Test(arguments: [true, false]) func aPredictionTeachesItsOwnReading(_ spaceChooses: Bool) throws {
        change { $0.japaneseSpaceChooses = spaceChooses }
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

    /// Another word than the first is the user's choice, and leads once it
    /// has been chosen twice.
    @Test func aWordChosenTwiceComesFirst() async throws {
        for _ in 0..<2 {
            type("hashi")
            try choose("箸")
            await hub.waitForLearnedWords()
        }
        #expect(store.allWords().map(\.chosenOver) == ["橋"])
        type("hashi ")
        #expect(field.document == "箸箸箸")
    }

    /// Shift-Space converts clause by clause with the list open, goes down
    /// it, and Space commits the sentence.
    @Test func shiftSpaceConverts() {
        type("kyouhaiitenkidesune")
        press(VirtualKey.space, .shift)
        #expect(field.marked == "今日はいい天気ですね")
        #expect(session.display.candidates?.highlightedIndex == 0)
        press(VirtualKey.space, .shift)
        #expect(session.display.candidates?.highlightedIndex == 1)
        let shown = field.marked
        type(" ")
        #expect(field.document == shown && session.isEmpty)
    }

    /// Typing katakana, Space commits the katakana in the field.
    @Test func katakanaComesFirstWhileTypingIt() {
        session.setKatakana(true)
        type("hashi")
        #expect(field.marked == "ハシ" && page.first == "ハシ" && page.contains("橋"))
        session.setKatakana(false)
        #expect(page.first == "橋")
        session.setKatakana(true)
        type(" ")
        #expect(field.document == "ハシ")
        session.setKatakana(false)
    }

    /// Space commits the text Space and Return do with the option off.
    @Test func theFirstRowIsTheConversion() throws {
        let bench = engineDataDirectory.deletingLastPathComponent().appendingPathComponent("Bench/ja.tsv")
        let rows = try String(contentsOf: bench, encoding: .utf8).split(separator: "\n").filter { !$0.hasPrefix("#") }
        change { $0.learningEnabled = false }
        for row in stride(from: 0, to: rows.count, by: 6).map({ rows[$0] }) {
            let keys = row.split(separator: "\t")[0].filter { $0 != " " }
            type(keys + " ")
            let chosen = field.document
            change { $0.japaneseSpaceChooses = false }
            field.document = ""
            type(keys + " ")
            press(VirtualKey.returnKey)
            #expect(chosen == field.document)
            change { $0.japaneseSpaceChooses = true }
            field.document = ""
        }
    }

    /// Chosen with the caret moved back into it, a clause still leaves the
    /// rest, with the caret after it.
    @Test(arguments: 0...4) func aClauseIsChosenWithTheCaretInside(_ steps: Int) throws {
        change { $0.candidatesPerPage = 10 }
        type("ashitanokaigi")
        press(VirtualKey.home)
        for _ in 0..<steps { press(VirtualKey.right) }
        try choose("明日の")
        #expect(field.marked == "明日のかいぎ" && session.display.caret == 6)
        type("ha")
        #expect(field.marked == "明日のかいぎは")
    }

    /// Taking a choice back leaves the caret where it was in the text.
    @Test func theCaretStaysWhenAChoiceIsTakenBack() throws {
        change { $0.candidatesPerPage = 10 }
        type("ashitanokaigi")
        try choose("明日の")
        type("no")
        press(VirtualKey.home)
        press(VirtualKey.delete)
        #expect(field.marked == "あしたのかいぎの" && session.display.caret == 4)
        press(VirtualKey.delete)
        #expect(field.marked == "あしたかいぎの")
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

    /// With live conversion the rest shows converted, as it commits.
    @Test func liveConversionShowsTheRestAsItCommits() throws {
        change { $0.liveConversion = true; $0.candidatesPerPage = 10 }
        type("ashitanokaiginodenwa")
        let row = try #require(page.firstIndex(of: "明日の"))
        for _ in 0..<row { press(VirtualKey.down) }
        #expect(field.marked == "明日の会議の電話")
        press(VirtualKey.returnKey)
        #expect(field.document == "明日の会議の電話")
    }

    /// A prediction after a chosen clause is learned as it is read, alone
    /// and with the clause.
    @Test func aPredictionAfterAClauseTeachesAllOfItsReading() throws {
        change { $0.candidatesPerPage = 10 }
        type("ashitanokaigi")
        try choose("明日の")
        let words = session.display.candidates?.candidates.map(\.text) ?? []
        let longer = try #require(words.first { $0.hasPrefix("会議") && $0.count > 2 }, "\(words)")
        try choose(longer)
        #expect(field.document == "明日の" + longer)
        #expect(!store.allWords().contains { $0.reading == "かいぎ" || $0.reading == "あしたのかいぎ" })
        press(VirtualKey.delete, .control)
        #expect(store.allWords().isEmpty)
    }

    /// A sentence teaches its clauses too, and one word put right in it is
    /// the only choice.
    @Test func aSentenceTeachesItsClauses() throws {
        type("kinoutomodachitoeigawomimashita ")
        let learned = store.allWords()
        #expect(learned.contains { $0.reading == "えいがを" && $0.text == "映画を" }, "\(learned.map(\.text))")
        #expect(!learned.contains { $0.isUsersChoice })
        store.deleteAll(mode: .japanese)
        type("atsuinodemadowoakemasu")
        let first = try #require(page.first), other = try #require(page.dropFirst().first)
        try choose(other)
        let choices = store.allWords().filter(\.isUsersChoice)
        #expect(choices.count == 1 && choices[0].text.count < other.count, "\(first) \(other) \(choices.map(\.text))")
    }

    /// Words forgotten or changed in the middle of a word, then the caret
    /// moved, ask the converter for what it has just converted (D-060).
    @Test func wordsChangingWhileTypingIsSafe() async throws {
        for _ in 0..<2 {
            type("hashi")
            try choose("箸")
        }
        await hub.waitForLearnedWords()
        type("hashi")
        #expect(page.first == "箸")
        press(VirtualKey.delete, .shift)
        await hub.waitForLearnedWords()
        for key in [VirtualKey.left, VirtualKey.left, VirtualKey.right, VirtualKey.home, VirtualKey.end] { press(key) }
        #expect(page.first == "橋")
        type(" ")
        #expect(field.document == "箸箸橋")
    }
}
