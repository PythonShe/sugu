import Foundation
import Testing
import SuguCore
import SuguLearning
@testable import SuguInput

/// Japanese composition: conversion, kana input, function and control
/// keys, retyping and symbols.
extension InputSessionTests {
    @Test func japaneseConvertsWithSpaceAndCommitsWithEnter() {
        let session = makeSession()
        session.setMode(.japanese)
        type("nihongo", into: session)
        #expect(client.markedText == "nihongo")
        _ = session.handle(Key.space)
        #expect(client.markedText == "日本語")
        #expect(session.display.candidates == nil)
        _ = session.handle(Key.space)
        #expect(client.markedText == "二本語")
        #expect(session.display.candidates?.highlightedIndex == 1)
        _ = session.handle(Key.enter)
        #expect(client.document == "二本語")
    }

    @Test func functionKeysTransform() {
        let session = makeSession()
        session.setMode(.japanese)
        type("nihongo", into: session)
        _ = session.handle(Key.f7)
        #expect(client.markedText == "nihongo")
        _ = session.handle(KeyInput(keyCode: VirtualKey.f9, characters: "\u{F70C}"))
        #expect(client.markedText == "ｎｉｈｏｎｇｏ")
        _ = session.handle(Key.enter)
        #expect(client.document == "ｎｉｈｏｎｇｏ")
    }

    /// ⌃⇧K types katakana and ⌃⇧J hiragana: the kana shows and commits
    /// in katakana, and Space still converts.
    @Test func katakanaWithoutAJISKeyboard() {
        let session = makeSession()
        japanese.acceptsSymbols = true
        let control = { (letter: String) in
            KeyInput(keyCode: 0, characters: "", charactersIgnoringModifiers: letter, modifiers: [.control, .shift])
        }
        #expect(session.handle(control("K")))
        #expect(session.mode == .japanese)
        #expect(session.typesKatakana)
        type("げーむ", into: session)
        #expect(client.markedText == "ゲーム")
        _ = session.handle(Key.enter)
        #expect(client.document == "ゲーム")
        type("nihongo", into: session)
        _ = session.handle(Key.space)
        #expect(client.markedText == "日本語")
        _ = session.handle(Key.enter)
        #expect(client.document == "ゲーム日本語")
        type("にほん", into: session)
        #expect(session.handle(control("J")))
        #expect(!session.typesKatakana)
        #expect(client.markedText == "にほん")
    }

    /// ⌃I and ⌃O shrink and grow the clause while converting; ⌃⇧R
    /// reconverts the selection.
    @Test func controlKeysOfApplesJapaneseInput() {
        let session = makeSession()
        session.setMode(.japanese)
        type("nihongo", into: session)
        let control = { (letter: String, modifiers: KeyModifiers) in
            KeyInput(keyCode: 0, characters: "", charactersIgnoringModifiers: letter, modifiers: modifiers)
        }
        #expect(session.handle(control("o", [.control])))
        #expect(japanese.resizes.isEmpty)
        _ = session.handle(Key.space)
        #expect(session.handle(control("i", [.control])))
        #expect(session.handle(control("o", [.control])))
        #expect(japanese.resizes == [-1, 1])
        _ = session.handle(Key.enter)
        client.selection = "日本語"
        #expect(session.handle(control("r", [.control, .shift])))
        #expect(!session.isEmpty)
        session.abandonComposition()
        client.selection = nil
        #expect(!session.handle(control("r", [.control, .shift])))
    }

    /// A period typed while converting commits with the conversion; a
    /// letter starts the next composition.
    @Test func periodWhileConvertingCommitsWithIt() {
        let session = makeSession()
        session.setMode(.japanese)
        japanese.acceptsSymbols = true
        type("nihongo", into: session)
        _ = session.handle(Key.space)
        type(".", into: session)
        #expect(client.document == "日本語。")
        #expect(session.isEmpty)
        type("nihongo", into: session)
        _ = session.handle(Key.space)
        type("n", into: session)
        #expect(client.document == "日本語。日本語")
        #expect(client.markedText == "n")
    }

    /// A symbol's name offers it after the engine's two best words.
    @Test func japaneseSymbolsByName() {
        let names = FakeEngine(table: ["やじるし": ["矢印", "鏃", "やじるし"]], converts: true)
        source.engines[.japanese] = names
        names.acceptsSymbols = true
        let session = makeSession()
        session.setMode(.japanese)
        type("やじるし", into: session)
        #expect(session.display.candidates?.candidates.prefix(5).map(\.text) == ["矢印", "鏃", "→", "←", "↑"])
    }

    /// F10 again cycles capitals, a capital first and lower case; F9 too.
    @Test func repeatedFunctionKeysCycleCase() {
        let session = makeSession()
        session.setMode(.japanese)
        type("nihongo", into: session)
        let f10 = KeyInput(keyCode: VirtualKey.f10, characters: "\u{F70D}")
        var shown: [String] = []
        for _ in 0..<4 {
            _ = session.handle(f10)
            shown.append(client.markedText)
        }
        #expect(shown == ["nihongo", "NIHONGO", "Nihongo", "nihongo"])
        _ = session.handle(KeyInput(keyCode: VirtualKey.f9, characters: "\u{F70C}"))
        _ = session.handle(KeyInput(keyCode: VirtualKey.f9, characters: "\u{F70C}"))
        #expect(client.markedText == "ＮＩＨＯＮＧＯ")
    }

    /// Tab converts when there are no predictions to step into.
    @Test func tabConvertsWithoutPredictions() {
        let session = makeSession()
        session.setMode(.japanese)
        type("kyou", into: session)
        #expect(session.display.candidates == nil)
        _ = session.handle(Key.tab)
        #expect(japanese.state.phase == .converting)
    }

    /// 英数 twice retypes the Japanese just committed as its romaji, taking
    /// back what it taught; かな twice turns it back.
    @Test func eisuTwiceRetypesTheCommitAsRomaji() {
        let session = makeSession()
        session.setMode(.japanese)
        type("nihongo", into: session)
        _ = session.handle(Key.space)
        _ = session.handle(Key.enter)
        #expect(client.document == "日本語")
        _ = session.handle(KeyInput(keyCode: VirtualKey.eisu, characters: ""))
        #expect(session.mode == .english)
        #expect(session.retypeLastCommit(asRomaji: true))
        #expect(client.document == "nihongo")
        #expect(store.lookup("nihongo", mode: .japanese).isEmpty)
        #expect(!session.retypeLastCommit(asRomaji: true))
        _ = session.handle(KeyInput(keyCode: VirtualKey.kana, characters: ""))
        #expect(session.retypeLastCommit(asRomaji: false))
        #expect(client.document == "日本語")
        #expect(session.mode == .japanese)
    }

    @Test func retypeOnlyRightAfterTheCommit() {
        let session = makeSession()
        session.setMode(.japanese)
        type("nihongo", into: session)
        _ = session.handle(Key.space)
        _ = session.handle(Key.enter)
        _ = session.handle(Key.char("!"))
        _ = session.handle(KeyInput(keyCode: VirtualKey.eisu, characters: ""))
        #expect(!session.retypeLastCommit(asRomaji: true))
    }

    /// Terminals, fields that changed and fields Sugu may not read keep
    /// their text.
    @Test func retypeLeavesTerminalsAndChangedFieldsAlone() {
        let terminal = FakeClient(bundleIdentifier: "com.googlecode.iterm2")
        let session = makeSession()
        session.attach(terminal)
        session.setMode(.japanese)
        for c in "nihongo" { _ = session.handle(Key.char(c)) }
        _ = session.handle(Key.space)
        _ = session.handle(Key.enter)
        _ = session.handle(KeyInput(keyCode: VirtualKey.eisu, characters: ""))
        #expect(!session.retypeLastCommit(asRomaji: true))
        #expect(terminal.document == "日本語")

        session.attach(client)
        session.setMode(.japanese)
        type("nihongo", into: session)
        _ = session.handle(Key.space)
        _ = session.handle(Key.enter)
        client.document += "!"
        _ = session.handle(KeyInput(keyCode: VirtualKey.eisu, characters: ""))
        #expect(!session.retypeLastCommit(asRomaji: true))
        #expect(client.document == "日本語!")

        session.setMode(.japanese)
        type("nihongo", into: session)
        _ = session.handle(Key.space)
        _ = session.handle(Key.enter)
        client.exposesText = false
        _ = session.handle(KeyInput(keyCode: VirtualKey.eisu, characters: ""))
        #expect(!session.retypeLastCommit(asRomaji: true))
        #expect(client.document == "日本語!日本語")
    }

    /// A composition 英数 commits is retyped too.
    @Test func eisuTwiceRetypesWhatItCommitted() {
        let session = makeSession()
        session.setMode(.japanese)
        type("nihongo", into: session)
        _ = session.handle(Key.space)
        _ = session.handle(KeyInput(keyCode: VirtualKey.eisu, characters: ""))
        #expect(client.document == "日本語")
        #expect(session.retypeLastCommit(asRomaji: true))
        #expect(client.document == "nihongo")
    }

    /// かな in Japanese with text selected reconverts it.
    @Test func kanaKeyReconvertsTheSelection() {
        let session = makeSession()
        session.setMode(.japanese)
        client.selection = "にほんご"
        _ = session.handle(KeyInput(keyCode: VirtualKey.kana, characters: ""))
        #expect(japanese.state.reading == "にほんご")
    }

    @Test func kanaInputTypesTheKanaOfEachKey() {
        let session = makeSession { $0.kanaInput = true }
        session.setMode(.japanese)
        japanese.acceptsSymbols = true
        // JIS places ゛ on @ and ゜ on [.
        for (code, character) in [(0x11, "t"), (0x21, "@"), (0x03, "f"), (0x1E, "[")] as [(UInt16, String)] {
            #expect(session.handle(KeyInput(keyCode: code, characters: character, isJISKeyboard: true)))
        }
        #expect(client.markedText == "か゛は゜")
    }

    @Test func kanaInputFollowsTheANSIArrangement() {
        let session = makeSession { $0.kanaInput = true }
        session.setMode(.japanese)
        japanese.acceptsSymbols = true
        for (code, character, modifiers) in [(0x27, "'", []), (0x21, "[", []), (0x1E, "}", [.shift])] as [(UInt16, String, KeyModifiers)] {
            #expect(session.handle(KeyInput(keyCode: code, characters: character, modifiers: modifiers)))
        }
        #expect(client.markedText == "け゛ー")
    }

    /// The ね and る keys' marks follow the punctuation style.
    @Test func kanaInputMarksFollowThePunctuationStyle() {
        let session = makeSession { $0.kanaInput = true; $0.japanesePunctuation = .commaPeriod }
        session.setMode(.japanese)
        japanese.acceptsSymbols = true
        for (code, character) in [(0x2B, "<"), (0x2F, ">")] as [(UInt16, String)] {
            #expect(session.handle(KeyInput(keyCode: code, characters: character, modifiers: [.shift])))
        }
        #expect(client.markedText == "，．")
    }

    /// Shift-Space types the other width of space.
    @Test func shiftSpaceTypesTheOtherWidth() {
        let session = makeSession()
        session.setMode(.japanese)
        #expect(!session.handle(Key.space))
        #expect(session.handle(KeyInput(keyCode: VirtualKey.space, characters: " ", modifiers: [.shift])))
        #expect(client.document == "　")
        var preferences = session.preferences
        preferences.fullWidthSpace = true
        session.preferences = preferences
        #expect(session.handle(Key.space))
        #expect(!session.handle(KeyInput(keyCode: VirtualKey.space, characters: " ", modifiers: [.shift])))
        #expect(client.document == "　　")
    }

    /// z and a symbol key type Google Japanese Input's symbols in romaji.
    @Test func zSymbolsInRomaji() {
        let session = makeSession()
        session.setMode(.japanese)
        type("kaz.", into: session)
        #expect(client.markedText == "ka…")
        type("z]", into: session)
        #expect(client.markedText == "ka…』")
    }

    @Test func japaneseOffersTypedEnglishWords() {
        let session = makeSession()
        session.setMode(.japanese)
        type("github", into: session)
        #expect(session.display.candidates?.candidates.map(\.text).contains("github") == true)
        _ = session.handle(Key.escape)
        type("nihongo", into: session)
        #expect(session.display.candidates?.candidates.contains { $0.source == .latin } != true)
    }

    @Test func japaneseNamesOfferTheirChineseForm() {
        japanese.properNouns = ["東京"]
        source.conversions["東京"] = "东京"
        let session = makeSession()
        session.setMode(.japanese)
        type("toukyou", into: session)
        _ = session.handle(Key.space)
        _ = session.handle(Key.space)
        let texts = session.display.candidates?.candidates.map(\.text) ?? []
        #expect(texts.prefix(3) == ["東京", "东京", "東共"])
        // The second Space highlighted the next candidate.
        #expect(client.markedText == "东京")
        _ = session.handle(Key.enter)
        #expect(client.document == "东京")
        #expect(store.count == 0)
    }

    @Test func japaneseArrowsStepIntoPredictions() {
        let session = makeSession()
        session.setMode(.japanese)
        type("nihongo", into: session)
        #expect(session.display.candidates?.highlightedIndex == nil)
        _ = session.handle(Key.down)
        #expect(session.display.candidates?.highlightedIndex == 0)
        #expect(client.markedText == "日本語")
        _ = session.handle(Key.up)
        #expect(session.display.candidates?.highlightedIndex == 0)
        _ = session.handle(Key.enter)
        #expect(client.document == "日本語")
    }

    @Test func japaneseEscapeStepsBackOutOfConversion() {
        let session = makeSession()
        session.setMode(.japanese)
        type("nihongo", into: session)
        _ = session.handle(Key.space)
        #expect(client.markedText == "日本語")
        _ = session.handle(Key.escape)
        #expect(client.markedText == "nihongo")
        _ = session.handle(Key.escape)
        #expect(client.marked.isEmpty)
        #expect(client.document.isEmpty)
    }

    @Test func japaneseBackspaceLeavesConversionBeforeDeleting() {
        let session = makeSession()
        session.setMode(.japanese)
        type("nihongo", into: session)
        _ = session.handle(Key.space)
        _ = session.handle(Key.backspace)
        #expect(client.markedText == "nihongo")
        _ = session.handle(Key.backspace)
        #expect(client.markedText == "nihong")
    }

    // MARK: Space chooses

    private func spaceChoosing(_ configure: (inout Preferences) -> Void = { _ in }) -> InputSession {
        let session = makeSession { $0.japaneseSpaceChooses = true; configure(&$0) }
        session.setMode(.japanese)
        return session
    }

    /// The first row stands highlighted while the field keeps what was
    /// typed: Space takes the row, Return what the field shows.
    @Test func spaceTakesTheHighlightedRow() {
        let session = spaceChoosing()
        type("nihongo", into: session)
        #expect(client.markedText == "nihongo")
        #expect(session.display.candidates?.highlightedIndex == 0)
        _ = session.handle(Key.enter)
        #expect(client.document == "nihongo")
        type("nihongo", into: session)
        _ = session.handle(Key.space)
        #expect(client.document == "nihongo日本語")
        #expect(session.isEmpty)
        #expect(!session.handle(Key.space))
    }

    /// Going down the list shows the row in the field; back at the first,
    /// nothing has been chosen, and typing goes on.
    @Test func goingThroughTheListWhileTyping() {
        let session = spaceChoosing()
        type("nihongo", into: session)
        _ = session.handle(Key.up)
        #expect(client.markedText == "nihongo")
        _ = session.handle(Key.tab)
        #expect(client.markedText == "二本語")
        #expect(session.display.candidates?.highlightedIndex == 1)
        _ = session.handle(Key.shiftTab)
        #expect(client.markedText == "nihongo")
        #expect(session.display.candidates?.highlightedIndex == 0)
        type("x", into: session)
        #expect(client.markedText == "nihongox" && client.document.isEmpty)
        _ = session.handle(Key.backspace)
        _ = session.handle(Key.down)
        _ = session.handle(Key.space)
        #expect(client.document == "二本語")
        #expect(store.words(showing: "二本語", mode: .japanese).first?.chosenOver == "日本語")
    }

    /// A page turned to has its first row highlighted, so Space never takes
    /// a row out of sight.
    @Test func pagesTurnedToAreChosenFrom() {
        japanese.table["ka"] = (1...8).map { "可\($0)" }
        let session = spaceChoosing { $0.candidatesPerPage = 5 }
        type("ka", into: session)
        _ = session.handle(Key.pageDown)
        #expect(session.display.candidates?.highlightedIndex == 0)
        #expect(client.markedText == "可6")
        _ = session.handle(Key.pageUp)
        #expect(client.markedText == "ka")
        _ = session.handle(Key.pageDown)
        _ = session.handle(Key.space)
        #expect(client.document == "可6")
    }

    /// Space commits what a function key made of the input, and a
    /// conversion.
    @Test func spaceCommitsWhatWasMadeOfTheInput() {
        let session = spaceChoosing()
        type("nihongo", into: session)
        _ = session.handle(KeyInput(keyCode: VirtualKey.f9, characters: "\u{F70C}"))
        _ = session.handle(Key.space)
        #expect(client.document == "ｎｉｈｏｎｇｏ")
        type("nihongo", into: session)
        let shiftSpace = KeyInput(keyCode: VirtualKey.space, characters: " ", modifiers: [.shift])
        _ = session.handle(shiftSpace)
        #expect(japanese.state.phase == .converting && session.display.candidates?.highlightedIndex == 0)
        _ = session.handle(shiftSpace)
        #expect(client.markedText == "二本語")
        _ = session.handle(Key.space)
        #expect(client.document == "ｎｉｈｏｎｇｏ二本語")
    }

    /// The setting is Japanese's: Chinese and a reconversion are as before.
    @Test func spaceChoosesOnlyWhereItIsSet() {
        let session = spaceChoosing()
        client.selection = "nihongo"
        #expect(session.reconvertSelection())
        client.selection = nil
        _ = session.handle(Key.space)
        #expect(client.document == "日本語")
        session.setMode(.chinese)
        type("nihao", into: session)
        _ = session.handle(Key.space)
        #expect(client.document == "日本語你好")
    }

    /// A function key and Esc after turning a page go back to the first
    /// page, whose first row Space takes.
    @Test func escFromAFunctionKeyShowsWhatSpaceTakes() {
        japanese.table["ka"] = (1...8).map { "可\($0)" }
        let session = spaceChoosing { $0.candidatesPerPage = 5 }
        type("ka", into: session)
        _ = session.handle(Key.pageDown)
        _ = session.handle(Key.f7)
        _ = session.handle(Key.escape)
        #expect(session.display.candidates?.candidates.first?.text == "可1")
        #expect(session.display.candidates?.highlightedIndex == 0)
        _ = session.handle(Key.space)
        #expect(client.document == "可1")
    }

    /// Up right after a conversion opens the window, though the first row
    /// is highlighted already.
    @Test func upAfterConvertingOpensTheWindow() {
        let session = makeSession()
        session.setMode(.japanese)
        type("nihongo", into: session)
        _ = session.handle(Key.space)
        #expect(session.display.candidates == nil)
        _ = session.handle(Key.up)
        #expect(session.display.candidates?.highlightedIndex == 0)
    }
}
