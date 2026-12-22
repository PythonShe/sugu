import Foundation
import SuguCore
@testable import SuguChinese
import Testing

/// How typing, choosing and correcting behave, on the sample dictionary.
@MainActor
@Suite struct PinyinEngineTests {
    private func engine(_ scheme: PinyinScheme = .fullPinyin, userWords: [UserWord] = []) -> PinyinEngine {
        let words = userWords.isEmpty ? nil : UserWordReader(resources: Sample.resources, scheme: scheme).lexicon(of: userWords)
        return PinyinEngine(converter: ChineseConverter(resources: Sample.resources, scheme: scheme, userWords: words), scheme: scheme)
    }

    private func texts(_ engine: PinyinEngine) -> [String] { engine.state.candidates.map(\.text) }

    private func select(_ text: String, in engine: PinyinEngine) throws -> SelectionResult {
        engine.select(try #require(engine.state.candidates.firstIndex { $0.text == text }))
    }

    @Test func candidatesFollowTheKeys() {
        let engine = engine()
        #expect(engine.state.isEmpty)
        engine.insert("n")
        #expect(texts(engine).first == "你")
        engine.insert("ihao")
        #expect(texts(engine).first == "你好")
        #expect(texts(engine).contains("你"))
        #expect(engine.state.reading == "nihao" && engine.state.markedText == "ni hao")
        #expect(engine.state.caret == 6 && engine.state.highlightedIndex == 0 && engine.state.phase == .composing)
    }

    @Test func theFirstCandidateCommits() {
        let engine = engine()
        engine.insert("nihao")
        var whole = Commit(text: "你好", reading: "nihao", clauses: [.init(reading: "nihao", text: "你好")])
        whole.offered = "你好"
        #expect(engine.select(0) == .committed(whole))
        #expect(engine.state.isEmpty)
        engine.insert("nihao")
        #expect(engine.commitConverted() == whole)
        engine.insert("nihao")
        #expect(engine.commitRaw() == Commit(text: "nihao", reading: "nihao"))
        #expect(engine.commitConverted() == nil && engine.commitRaw() == nil)
    }

    @Test func aWordForTheFirstKeysLeavesTheRest() throws {
        let engine = engine()
        engine.insert("nihaozhongguo")
        #expect(try select("你", in: engine) == .continued)
        #expect(engine.state.markedText == "你hao zhong guo")
        #expect(engine.state.segments.first == CompositionSegment("你", role: .converted))
        #expect(engine.state.reading == "nihaozhongguo")
        #expect(try select("号", in: engine) == .continued)
        var commit = Commit(text: "你号中国", reading: "nihaozhongguo", clauses: [
            .init(reading: "ni", text: "你"), .init(reading: "hao", text: "号", chosenOver: "好"), .init(reading: "zhongguo", text: "中国"),
        ], mayBeWord: false)
        commit.offered = "你好中国"
        #expect(engine.select(0) == .committed(commit))
    }

    /// What a choice was made over is what the list began with, which the
    /// session may have put there, cut to the keys the choice took.
    @Test func aChoiceKnowsWhatItWasMadeOver() throws {
        let engine = engine()
        func chosenOver(_ text: String, insteadOf suggestion: String?) throws -> String? {
            engine.clear()
            engine.insert("nihao")
            let index = try #require(engine.state.candidates.firstIndex { $0.text == text })
            switch engine.select(index, insteadOf: suggestion) {
            case .committed(let commit): return commit.clauses.first?.chosenOver
            case .continued: return engine.commitConverted()?.clauses.first?.chosenOver
            }
        }
        engine.insert("nihao")
        guard case .committed(let commit) = engine.select(0, insteadOf: "拟号") else { Issue.record("goes on"); return }
        #expect(commit.clauses.map(\.chosenOver) == ["拟号"])
        #expect(try chosenOver("你", insteadOf: nil) == nil)
        #expect(try chosenOver("你", insteadOf: "拟号") == "拟")
    }

    @Test func deletingAfterAChoiceTakesItBack() throws {
        let engine = engine()
        engine.insert("nihao")
        _ = try select("你", in: engine)
        engine.deleteBackward()
        #expect(engine.state.markedText == "ni hao")
        #expect(texts(engine).first == "你好")
        // Once typing went on, ⌫ takes keys until none are left after it.
        _ = try select("你", in: engine)
        engine.insert("m")
        engine.deleteBackward()
        #expect(engine.state.markedText == "你hao")
        for _ in 0..<3 { engine.deleteBackward() }
        #expect(engine.state.markedText == "ni")
        engine.deleteBackward()
        engine.deleteBackward()
        #expect(engine.state.isEmpty)
    }

    @Test func candidatesAreForTheKeysBeforeTheCaret() throws {
        let engine = engine()
        engine.insert("nihao")
        for _ in 0..<3 { engine.moveCaret(.left) }
        #expect(texts(engine).first == "你" && engine.state.markedText == "nihao" && engine.state.caret == 2)
        #expect(engine.select(0) == .continued)
        #expect(texts(engine).first == "好" && engine.state.markedText == "你hao")
        engine.moveCaret(.start)
        #expect(engine.state.caret == 1)
        engine.moveCaret(.start)
        #expect(engine.state.markedText == "nihao" && engine.state.caret == 0 && texts(engine).isEmpty)
        engine.deleteForward()
        engine.insert("n")
        engine.moveCaret(.end)
        #expect(texts(engine).first == "你好")
        engine.moveCaret(.start)
        #expect(engine.commitConverted()?.text == "你好")
    }

    @Test func movingBackIntoAChoiceReopensIt() throws {
        let engine = engine()
        engine.insert("nihao")
        _ = try select("你", in: engine)
        for _ in 0..<4 { engine.moveCaret(.left) }
        #expect(engine.state.markedText == "nihao" && engine.state.caret == 2)
        #expect(engine.state.segments.allSatisfy { $0.role == .input })
    }

    @Test func separatorsDivideSyllables() throws {
        let engine = engine()
        #expect(!engine.accepts("'"))
        engine.insert("xi")
        #expect(engine.accepts("'"))
        engine.insert("'an")
        #expect(texts(engine).first == "西安" && engine.state.markedText == "xi'an")
        engine.clear()
        engine.insert("ni'hao")
        #expect(try select("你", in: engine) == .continued)
        #expect(engine.state.markedText == "你hao")
        #expect(engine.commitConverted()?.clauses.map(\.reading) == ["ni", "hao"])
    }

    /// Keys that begin no syllable stay as typed at the end.
    @Test func unreadableKeysStayAsTyped() {
        let engine = engine()
        engine.insert("nihaov")
        #expect(texts(engine).first == "你好" && engine.state.markedText == "ni haov")
        #expect(engine.commitConverted()?.text == "你好v")
        engine.insert("v")
        #expect(texts(engine).isEmpty && engine.state.markedText == "v")
        #expect(engine.commitConverted()?.text == "v")
    }

    @Test func letterKeysAndTheFinalKeyAreTaken() {
        let full = engine(), microsoft = engine(.microsoft)
        #expect(full.accepts("a") && !full.accepts("A") && !full.accepts("1") && !full.accepts(";") && !full.accepts("é"))
        #expect(!microsoft.accepts(";"))
        microsoft.insert("y")
        #expect(microsoft.accepts(";"))
        microsoft.insert(";")
        #expect(texts(microsoft).first == "英" && !microsoft.accepts(";"))
    }

    @Test func doublePinyinShowsItsSyllables() {
        let engine = engine(.xiaohe)
        engine.insert("vsgorf")
        #expect(texts(engine).first == "中国人" && engine.state.markedText == "vs go rf")
    }

    @Test func candidatesAreConvertedToTheScript() {
        let engine = engine()
        engine.insert("zhongguoren")
        engine.toScript = { $0.replacingOccurrences(of: "国", with: "國") }
        #expect(texts(engine).first == "中國人")
        let commit = engine.commitConverted()
        #expect(commit?.text == "中國人")
        // Words that come out the same are offered once, and the rows
        // still choose what they show.
        engine.toScript = { "事市".contains($0) ? "事" : $0 }
        engine.insert("shi")
        #expect(texts(engine).filter { $0 == "事" }.count == 1)
        for (index, text) in texts(engine).enumerated() where index > 0 && !text.isEmpty {
            engine.clear()
            engine.insert("shi")
            guard case .committed(let commit) = engine.select(index) else { Issue.record("\(text)"); continue }
            #expect(commit.text == text)
        }
    }

    @Test func emojiFollowTheirWords() throws {
        let engine = engine()
        engine.emoji = EmojiTable(table: "中国\t🇨🇳\n好\t👌 👍\nbroken")
        engine.insert("zhongguo")
        #expect(texts(engine).prefix(2) == ["中国", "🇨🇳"])
        guard case .committed(let commit) = engine.select(1) else { Issue.record("goes on"); return }
        // An emoji is not chosen over the word that names it.
        #expect(commit.text == "🇨🇳" && commit.clauses.allSatisfy { $0.chosenOver == nil })
        engine.insert("haoren")
        #expect(try select("👍", in: engine) == .continued)
        #expect(engine.commitConverted()?.text == "👍人")
    }

    @Test func moreCandidatesAreLoadedAtTheEnd() {
        let builder = (0..<300).reduce(into: WordLexiconBuilder(syllabary: Sample.syllabary)) { builder, index in
            builder.add([.init(Unicode.Scalar(0x4E00 + index)!, syllable: Sample.id("shi"))], cost: 5 + Float(index) / 100)
        }
        let engine = PinyinEngine(converter: ChineseConverter(resources: ChineseResources(words: try! builder.lexicon(), model: nil)))
        engine.insert("shi")
        let first = texts(engine)
        #expect(first.count == 60)
        #expect(!engine.loadCandidates(upTo: 30))
        #expect(engine.loadCandidates(upTo: 60))
        #expect(texts(engine).count == 120 && Array(texts(engine).prefix(60)) == first)
        while engine.loadCandidates(upTo: texts(engine).count) {}
        #expect(texts(engine).count == 300)
        engine.insert("s")
        #expect(texts(engine).count <= 60)
    }

    @Test func aReadingIsRestored() {
        let engine = engine()
        engine.insert("ren")
        engine.restore(reading: "nihao")
        #expect(texts(engine).first == "你好" && engine.state.reading == "nihao")
    }

    // MARK: The user's words

    @Test func userWordsTakePartInSentences() {
        let word = UserWord(reading: "anying", text: "安英", uses: 1, isAdded: false)
        let engine = engine(userWords: [word])
        engine.insert("nishianyingma")
        #expect(texts(engine).first == "你是安英吗")
    }

    /// The same word however it was typed when it was learned.
    @Test(arguments: [("anying", PinyinScheme.fullPinyin), ("anyk", .xiaohe), ("anying", .xiaohe), ("an1ying1", .xiaohe), ("ojy;", .microsoft), ("an'ying", .fullPinyin), ("anying", .microsoft)])
    func userWordsAreReadFromTheirKeys(reading: String, scheme: PinyinScheme) throws {
        let reader = UserWordReader(resources: Sample.resources, scheme: scheme)
        let characters = try #require(reader.characters(of: UserWord(reading: reading, text: "安英", uses: 1, isAdded: false)))
        #expect(characters.map(\.syllable) == [Sample.id("an"), Sample.id("ying")])
        #expect(characters.map(\.tone) == [1, 1])
    }

    @Test func wordsTheKeysDoNotTypeAreLeftOut() {
        let reader = UserWordReader(resources: Sample.resources, scheme: .fullPinyin)
        for (reading, text) in [("dz", "somewhere"), ("nihao", "安英"), ("ni", "你好"), ("nihaoma", "你好"), ("", "你"), ("ni3", "你好")] {
            #expect(reader.characters(of: UserWord(reading: reading, text: text, uses: 1, isAdded: true)) == nil, "\(reading) \(text)")
        }
        #expect(reader.lexicon(of: []) == nil)
        // Initials do type a word.
        #expect(reader.characters(of: UserWord(reading: "zgr", text: "中国人", uses: 1, isAdded: false)) != nil)
        // A sentence is left to the exact match of its keys.
        #expect(reader.lexicon(of: [UserWord(reading: "nihaonihaonihaonihaonihao", text: "你好你好你好你好你好", uses: 3, isAdded: false)]) == nil)
    }
}
