import SuguCore
import Testing

@Suite struct CommitTests {
    private func commit(_ choices: [(String, String?)], text: String? = nil) -> Commit {
        Commit(text: text ?? choices.map(\.0).joined(), reading: "keys", clauses: choices.map { .init(reading: "k", text: $0.0, chosenOver: $0.1) }, mayBeWord: false)
    }

    @Test func charactersPickedOneByOneAreAWord() {
        let name = commit([("林", "临"), ("知", nil), ("夏", "下")]).spelledOut
        #expect(name == .init(reading: "keys", text: "林知夏", chosenOver: "临知下"))
    }

    @Test func otherCommitsAreNot() {
        // Sugu offered it all, or one character is no word made of several.
        #expect(commit([("你", nil), ("好", "好")]).spelledOut == nil)
        #expect(commit([("她", "他")]).spelledOut == nil)
        // Words among the choices, or text that was not chosen.
        #expect(commit([("她", "他"), ("在家", nil)]).spelledOut == nil)
        #expect(commit([("林", "临"), ("知", "之")], text: "林知xia").spelledOut == nil)
        #expect(commit([("あ", "亜"), ("い", "位")]).spelledOut == nil)
        #expect(commit(Array(repeating: ("林", "临"), count: 7)).spelledOut == nil)
    }
}
