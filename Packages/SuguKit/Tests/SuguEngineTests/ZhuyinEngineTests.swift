import Foundation
import SuguChinese
@testable import SuguCore
import SuguInput
import Testing

/// Zhuyin's composition, on the bundled dictionary and model.
@MainActor
@Suite(.enabled(if: hasEngineData))
struct ZhuyinEngineTests {
    private static let resources = Result { try ChineseResources(directory: engineDataDirectory.appendingPathComponent(ChineseData.folder)) }

    private func zhuyin(userWords: [UserWord] = []) throws -> ZhuyinEngine {
        let resources = try Self.resources.get()
        let words = userWords.isEmpty ? nil : UserWordReader(resources: resources, scheme: .fullPinyin).lexicon(of: userWords)
        return ZhuyinEngine(converter: ChineseZhuyinConverter(converter: ChineseConverter(resources: resources, userWords: words), resources: resources) { text, _ in text })
    }

    /// ㄋㄧˇ ㄏㄠˇ on the standard layout.
    private static let nihao = "su3cl3"

    @Test func convertsAsSyllablesEnd() throws {
        let engine = try zhuyin()
        engine.insert("su")
        #expect(engine.state.segments == [CompositionSegment("ㄋㄧ", role: .input)])
        engine.insert("3")
        #expect(engine.state.markedText == "你")
        engine.insert("cl3")
        #expect(engine.state.markedText == "你好")
        #expect(engine.state.reading == "ni3hao3")
        // Space with no syllable to end is not a tone.
        #expect(!engine.accepts(" "))
        let commit = try #require(engine.commitConverted())
        #expect(commit.text == "你好")
        #expect(commit.reading == "ni3hao3")
        #expect(engine.state.isEmpty)
    }

    @Test func backspaceTakesSymbolsThenSyllables() throws {
        let engine = try zhuyin()
        engine.insert(Self.nihao + "a8")
        #expect(engine.state.markedText == "你好ㄇㄚ")
        engine.deleteBackward()
        #expect(engine.state.markedText == "你好ㄇ")
        engine.deleteBackward()
        engine.deleteBackward()
        #expect(engine.state.markedText == "你")
        engine.clear()
    }

    /// A word chosen at the caret stays while syllables are typed around it.
    @Test func choiceStays() throws {
        let engine = try zhuyin()
        engine.insert("g4")
        #expect(engine.convert())
        #expect(engine.state.phase == .converting)
        let texts = engine.state.candidates.map(\.text)
        let index = try #require(texts.firstIndex(of: "事"))
        #expect(texts.first == engine.state.markedText || engine.state.highlightedIndex == 0)
        #expect(engine.select(index) == .continued)
        #expect(engine.state.phase == .composing)
        #expect(engine.state.markedText == "事")
        engine.insert("fu/6")
        #expect(engine.state.markedText.hasPrefix("事"))
        let commit = try #require(engine.commitConverted())
        #expect(commit.clauses == [Commit.Clause(reading: "shi4", text: "事", chosenOver: texts.first)])
    }

    /// The window offers words ending at the caret, the longest first, and
    /// choosing one replaces those syllables.
    @Test func wordsEndAtTheCaret() throws {
        let engine = try zhuyin()
        engine.insert(Self.nihao)
        #expect(engine.convert())
        let candidates = engine.state.candidates.map(\.text)
        #expect(candidates.first == "你好")
        #expect(candidates.contains("好"))
        engine.moveCaret(.left)
        #expect(engine.convert())
        #expect(engine.state.candidates.first?.text == "你")
        engine.clear()
    }

    /// The user's words for the exact codes lead the dictionary's at the
    /// caret.
    @Test func offersTheUsersWordsForTheirCodes() throws {
        let engine = try zhuyin()
        engine.learnedWords = { ["ni3hao3": ["妳好"], "ni3": ["妳"]][$0] ?? [] }
        engine.insert(Self.nihao)
        #expect(engine.convert())
        let candidates = engine.state.candidates.map(\.text)
        #expect(candidates.first == "妳好")
        #expect(candidates.contains("你好"))
        #expect(candidates.filter { $0 == "妳好" }.count == 1)
        engine.moveCaret(.left)
        #expect(engine.convert())
        #expect(engine.state.candidates.first?.text == "妳")
        engine.clear()
    }

    /// With no syllable pending, a tone changes the one before the caret.
    @Test func toneRetonesTheLastSyllable() throws {
        let engine = try zhuyin()
        engine.insert("a8 ")
        #expect(engine.state.reading == "ma1")
        #expect(engine.accepts("3"))
        #expect(!engine.accepts(" "))
        engine.insert("3")
        #expect(engine.state.reading == "ma3")
        #expect(engine.state.markedText == "马")
        engine.clear()
    }

    /// A sentence past its length commits its start and composes on.
    @Test func letsGoOfALongSentencesStart() throws {
        let engine = try zhuyin()
        engine.insert(String(repeating: "a8 ", count: ZhuyinEngine.longestSentence))
        #expect(engine.takeOverflow() == nil)
        engine.insert(Self.nihao)
        let head = try #require(engine.takeOverflow())
        #expect(head.reading == "ma1ma1")
        #expect(!head.mayBeWord)
        #expect(head.text.count == 2)
        #expect(engine.takeOverflow() == nil)
        #expect(engine.state.reading.hasSuffix("ni3hao3"))
        #expect(engine.state.markedText.hasSuffix("你好"))
        engine.clear()
    }

    /// Punctuation stays in the sentence and splits it; words stop at it.
    @Test func keepsLiteralsInTheSentence() throws {
        let engine = try zhuyin()
        engine.insert(Self.nihao)
        #expect(engine.insertLiteral("，"))
        #expect(!engine.convert())
        engine.insert("a8 ")
        #expect(engine.state.markedText == "你好，妈")
        #expect(engine.convert())
        #expect(engine.state.candidates.allSatisfy { $0.text.count == 1 })
        engine.cancelConversion()
        let commit = try #require(engine.commitConverted())
        #expect(commit.text == "你好，妈")
        #expect(commit.reading == "ni3hao3，ma1")
        #expect(!commit.mayBeWord)
        // A commit taken back comes back with its literal.
        engine.restore(reading: commit.reading)
        #expect(engine.state.markedText == "你好，妈")
        engine.clear()
    }

    /// A literal ends the half-typed syllable with the first tone.
    @Test func literalEndsThePendingSyllable() throws {
        let engine = try zhuyin()
        engine.insert("a8")
        #expect(engine.insertLiteral("A"))
        #expect(engine.state.markedText == "妈A")
        engine.deleteBackward()
        #expect(engine.state.markedText == "妈")
        engine.clear()
    }

    /// The start let go of as the last syllable ends goes with the commit.
    @Test func commitKeepsTheStartLetGoOfLast() throws {
        let engine = try zhuyin()
        engine.insert(String(repeating: "a8 ", count: ZhuyinEngine.longestSentence) + "a8")
        let commit = try #require(engine.commitConverted())
        #expect(commit.text.count == ZhuyinEngine.longestSentence + 1)
        #expect(commit.reading == String(repeating: "ma1", count: ZhuyinEngine.longestSentence + 1))
        #expect(engine.takeOverflow() == nil)
    }

    @Test func restoresItsReading() throws {
        let engine = try zhuyin()
        engine.restore(reading: "ni3hao3")
        #expect(engine.state.markedText == "你好")
        engine.clear()
        engine.restore(reading: "nihao")
        #expect(engine.state.isEmpty)
    }

    /// Symbols that end no syllable are committed as written.
    @Test func keepsAnUnfinishedSyllable() throws {
        let engine = try zhuyin()
        engine.insert("su3c")
        let commit = try #require(engine.commitConverted())
        #expect(commit.text == "你ㄏ")
        #expect(commit.reading == commit.text)
    }

    /// Words learned in Zhuyin or pinyin take part in its sentences.
    @Test func learnedWordsJoinSentences() throws {
        // ㄙㄨ ㄍㄨˇ ㄩㄝˋ
        let keys = "nj ej3m,4"
        let engine = try zhuyin()
        engine.insert(keys)
        #expect(engine.state.markedText != "苏古悦")
        for reading in ["su1gu3yue4", "suguyue"] {
            let engine = try zhuyin(userWords: [UserWord(reading: reading, text: "苏古悦", uses: 1, isAdded: true)])
            engine.insert(keys)
            #expect(engine.state.markedText == "苏古悦", "\(reading)")
        }
    }

    /// A key costs the reading of the syllables between the punctuation
    /// around it, not of the whole sentence, also as its start is let go.
    @Test func onlyTheRunTypedInIsConverted() throws {
        let resources = try Self.resources.get(), converter = ChineseConverter(resources: resources)
        let engine = ZhuyinEngine(converter: ChineseZhuyinConverter(converter: converter, resources: resources) { text, _ in text })
        var most = 0
        for _ in 0..<8 {
            // 今天天氣很好
            for syllable in ["rup ", "wu0 ", "wu0 ", "fu4", "cp3", "cl3"] {
                let read = converter.charactersRead
                engine.insert(syllable)
                most = max(most, converter.charactersRead - read)
            }
            #expect(engine.insertLiteral("，"))
        }
        #expect((1..<60).contains(most), "\(most)")
        #expect(engine.state.markedText.hasSuffix("今天天气很好，"))
        // What was let go of and what is left are the sentence as typed.
        #expect((engine.takeOverflow()?.text ?? "") + engine.state.markedText == String(repeating: "今天天气很好，", count: 8))
        engine.clear()
    }

    // MARK: Through the input session

    private func session() throws -> (InputSession, ZhuyinClient) {
        let source = ZhuyinSource(engine: try zhuyin())
        var preferences = Preferences()
        preferences.chineseKeyboard = .zhuyin
        let session = InputSession(preferences: preferences, engines: source, store: nil)
        let client = ZhuyinClient()
        session.attach(client)
        session.setMode(.chinese)
        return (session, client)
    }

    private func type(_ keys: String, into session: InputSession) {
        for character in keys {
            let code = character == " " ? VirtualKey.space : 0
            _ = session.handle(KeyInput(keyCode: code, characters: String(character)))
        }
    }

    @Test func sessionSpaceIsTheFirstTone() throws {
        let (session, client) = try session()
        // ㄇㄚ then Space: 妈, the first tone.
        type("a8 ", into: session)
        #expect(client.marked == "妈")
        #expect(session.display.candidates == nil)
        // Space between syllables opens the window; a digit chooses.
        type(" ", into: session)
        let shown = try #require(session.display.candidates)
        let row = try #require(shown.candidates.firstIndex { $0.text == "妈" })
        type(String(row + 1), into: session)
        #expect(session.display.candidates == nil)
        #expect(client.marked == "妈")
        _ = session.handle(KeyInput(keyCode: VirtualKey.returnKey, characters: "\r"))
        #expect(client.document == "妈")
    }

    @Test func sessionDigitsAreSymbols() throws {
        let (session, client) = try session()
        // ㄅ is 1 and ㄚ is 8; 3 is the third tone.
        type("183", into: session)
        #expect(client.marked == "把")
        // Shift-comma is the comma, in the sentence.
        _ = session.handle(KeyInput(keyCode: 0, characters: "<", modifiers: [.shift]))
        #expect(client.marked == "把，")
    }

    @Test func sessionStartsOnlyOnZhuyinKeys() throws {
        let (session, client) = try session()
        #expect(!session.handle(KeyInput(keyCode: 0, characters: "3")))
        #expect(!session.handle(KeyInput(keyCode: VirtualKey.space, characters: " ")))
        #expect(session.handle(KeyInput(keyCode: 0, characters: "1")))
        #expect(client.marked == "ㄅ")
        _ = session.handle(KeyInput(keyCode: VirtualKey.escape, characters: "\u{1B}"))
        #expect(client.marked.isEmpty)
        #expect(client.document.isEmpty)
    }

    /// Esc takes the half-typed syllable, then the sentence.
    @Test func sessionEscapeTakesThePendingSyllableFirst() throws {
        let (session, client) = try session()
        type(Self.nihao + "a8", into: session)
        #expect(client.marked == "你好ㄇㄚ")
        _ = session.handle(KeyInput(keyCode: VirtualKey.escape, characters: "\u{1B}"))
        #expect(client.marked == "你好")
        _ = session.handle(KeyInput(keyCode: VirtualKey.escape, characters: "\u{1B}"))
        #expect(client.marked.isEmpty)
        #expect(client.document.isEmpty)
    }

    @Test func sessionKeepsPunctuationAndLettersInTheSentence() throws {
        let (session, client) = try session()
        type(Self.nihao, into: session)
        _ = session.handle(KeyInput(keyCode: 0, characters: "<", modifiers: [.shift]))
        _ = session.handle(KeyInput(keyCode: 0, characters: "A", modifiers: [.shift]))
        #expect(client.marked == "你好，A")
        #expect(client.document.isEmpty)
        _ = session.handle(KeyInput(keyCode: VirtualKey.returnKey, characters: "\r"))
        #expect(client.document == "你好，A")
    }

    /// Other layouts' keys type the same syllables.
    @Test func sessionTypesOnTheEtenLayout() throws {
        let (session, client) = try session()
        var preferences = session.preferences
        preferences.zhuyinLayout = .eten
        session.preferences = preferences
        type("ne3hz3", into: session)
        #expect(client.marked == "你好")
        _ = session.handle(KeyInput(keyCode: VirtualKey.returnKey, characters: "\r"))
        // 1 is a tone there, which starts nothing.
        #expect(!session.handle(KeyInput(keyCode: 0, characters: "1")))
        #expect(client.document == "你好")
    }

    @Test func sessionCommitsTheStartOfALongSentence() throws {
        let (session, client) = try session()
        type(String(repeating: "a8 ", count: ZhuyinEngine.longestSentence + 1), into: session)
        #expect(client.document.count == 1)
        #expect(client.marked.count == ZhuyinEngine.longestSentence)
        _ = session.handle(KeyInput(keyCode: VirtualKey.returnKey, characters: "\r"))
        #expect(client.document.count == ZhuyinEngine.longestSentence + 1)
    }
}

@MainActor
private final class ZhuyinSource: EngineSource {
    let engine: ZhuyinEngine
    var onEngineReady: ((InputMode) -> Void)?

    init(engine: ZhuyinEngine) { self.engine = engine }

    func engine(for mode: InputMode) -> (any CompositionEngine)? { mode == .chinese ? engine : nil }
    func prepare(_ mode: InputMode) {}
    func isFailing(_ mode: InputMode) -> Bool { false }
    func learnedWordsDidChange() {}
    func setChineseScript(_ script: ChineseScript) {}
    func chineseText(_ text: String, isJapanese: Bool) -> String? { text }
    func chineseReading(of text: String) -> String? { nil }
    func pinyin(of text: String) -> String? { nil }
}

@MainActor
private final class ZhuyinClient: InputClient {
    var bundleIdentifier: String? = "com.example.editor"
    var document = ""
    var marked = ""

    func commit(_ text: String) {
        document += text
        marked = ""
    }

    func setMarkedText(_ segments: [CompositionSegment], caret: Int) { marked = segments.map(\.text).joined() }
    func textBeforeCaret(limit: Int) -> String? { String(document.suffix(limit)) }
    func textAfterCaret(limit: Int) -> String? { "" }
    func deleteBeforeCaret(count: Int) -> Bool { false }
    func selectedText() -> String? { nil }
}
