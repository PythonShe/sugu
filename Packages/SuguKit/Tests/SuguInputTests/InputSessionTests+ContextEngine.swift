import Foundation
import SuguCore
import SuguLearning
import SuguLM
@testable import SuguInput
import Testing

/// An engine that reads the text before the caret and has the user's words
/// itself, as Sugu's Chinese engine does: the session leaves its order be,
/// and gives it what there is to read.
extension InputSessionTests {
    private func page(_ session: InputSession) -> [String] { session.display.candidates?.candidates.map(\.text) ?? [] }

    @Test func itsOwnRankingStands() {
        chinese.readsContext = true
        client.document = "他已经拟好了"
        let session = makeSession()
        for _ in 0..<3 { store.learn(Commit(text: "拟好", reading: "nihao"), mode: .chinese) }
        type("nihao", into: session)
        #expect(page(session).prefix(2) == ["你好", "拟好"])
        #expect(chinese.leftContext == "他已经拟好了")
    }

    /// A word the user added leads whatever the engine makes of it, and
    /// one it does not have is still offered.
    @Test func addedWordsAndOnesItLacksAreOffered() {
        chinese.readsContext = true
        let session = makeSession()
        store.learn(Commit(text: "尼豪", reading: "nihao"), mode: .chinese)
        type("nihao", into: session)
        #expect(page(session).prefix(3) == ["你好", "尼豪", "拟好"])
        _ = session.handle(Key.escape)
        #expect(store.addUserWord(reading: "nihao", text: "拟好", mode: .chinese))
        type("nihao", into: session)
        #expect(page(session).prefix(3) == ["拟好", "你好", "尼豪"])
    }

    /// The document's words still count: they may be far from the caret.
    @Test func theFieldsVocabularyStillRanks() {
        chinese.readsContext = true
        client.documentAfterCaret = "计划已经拟好"
        let session = makeSession { $0.documentVocabulary = true }
        type("nihao", into: session)
        #expect(page(session).first == "拟好")
    }

    // MARK: Context

    /// A field that keeps its text to itself, as some terminals do: what
    /// Sugu typed there is known all the same.
    @Test func typedTextStandsInForAFieldThatHidesIts() {
        client.exposesText = false
        let session = makeSession()
        type("nihao", into: session)
        _ = session.handle(Key.space)
        type("shijie", into: session)
        #expect(chinese.leftContext == "你好")
        _ = session.handle(Key.space)
        type("nihao", into: session)
        #expect(chinese.leftContext == "你好世界")
        _ = session.handle(Key.escape)
        session.caretMayHaveMoved()
        type("nihao", into: session)
        #expect(chinese.leftContext == "")
    }

    /// A field that has not caught up with what was just committed.
    @Test func aLateFieldIsCompleted() {
        client.document = "说："
        let session = makeSession()
        type("nihao", into: session)
        _ = session.handle(Key.space)
        client.document = "说：你"
        type("shijie", into: session)
        #expect(chinese.leftContext == "说：你好")
        _ = session.handle(Key.escape)
        // Nothing of it there yet.
        client.document = "说："
        type("shijie", into: session)
        #expect(chinese.leftContext == "你好")
    }

    @Test func contextIsReadOnlyWhereAllowed() {
        client.document = "他已经"
        let off = makeSession { $0.leftContextRanking = false }
        type("nihao", into: off)
        #expect(chinese.leftContext == "")
        _ = off.handle(Key.space)
        type("nihao", into: off)
        #expect(chinese.leftContext == "")
        _ = off.handle(Key.escape)
        let secure = FakeClient(bundleIdentifier: "com.1password.1password")
        secure.document = "秘密"
        let session = makeSession()
        session.attach(secure)
        type("nihao", into: session)
        _ = session.handle(Key.space)
        type("nihao", into: session)
        #expect(chinese.leftContext == "")
    }

    /// N-grams are still learned after a few characters only.
    @Test func onlyTheEndOfTheContextIsLearnedFrom() {
        let session = makeSession()
        for _ in 0..<4 {
            type("nihaoshijie", into: session)
            _ = session.handle(Key.space)
        }
        let grams = store.personalNGrams(for: .chinese)
        // Four characters before, and the one learned: no longer run spans
        // two commits.
        #expect(grams.count(of: "你好世界你") == 3 && grams.count(of: "界你好世界") == 3)
    }

    // MARK: More candidates

    @Test func candidatesHeldBackAreLoadedAsPagesTurn() {
        let words = (0..<40).map { "字\($0)" }
        chinese.table["nihao"] = words
        chinese.shownCandidates = 10
        let session = makeSession { $0.candidatesPerPage = 5 }
        type("nihao", into: session)
        var seen = page(session)
        while session.display.candidates?.hasNextPage == true {
            session.turnPage(by: 1)
            seen += page(session)
        }
        // The letters as typed are offered too.
        #expect(seen.filter { $0 != "nihao" } == words)
        session.turnPage(by: 1)
        #expect(page(session).last == "字39")
        _ = session.handle(Key.char("1"))
        #expect(client.document == "字39")
    }

    @Test func movingDownTheListLoadsMore() {
        chinese.table["nihao"] = (0..<40).map { "字\($0)" }
        chinese.shownCandidates = 10
        let session = makeSession { $0.candidatesPerPage = 5 }
        type("nihao", into: session)
        for _ in 0..<60 { _ = session.handle(Key.down) }
        _ = session.handle(Key.space)
        #expect(client.document == "字39")
    }
}
