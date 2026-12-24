import Foundation
import Testing
@testable import SuguAzooKey
import SuguCore
import SuguLM

@MainActor
@Suite struct AzooKeyEngineTests {
    func makeEngine(phonetic: Bool = false, kanaInput: Bool = false, contextualN: Bool = false, names: URL? = nil) throws -> AzooKeyEngine {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("sugu-azookey-tests")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        var configuration = AzooKeyEngine.Configuration(workingDirectory: work)
        configuration.phoneticRomaji = phonetic
        configuration.kanaInput = kanaInput
        configuration.contextualN = contextualN
        configuration.names = names
        return AzooKeyEngine(configuration: configuration)
    }

    func converted(_ typed: String, phonetic: Bool = true, contextualN: Bool = false) throws -> String {
        let engine = try makeEngine(phonetic: phonetic, contextualN: contextualN)
        engine.insert(typed)
        _ = engine.convert()
        defer { engine.clear() }
        return engine.state.markedText
    }

    /// Particles typed as pronounced convert as spelled and are learned
    /// under the spelled reading; the kana shows as typed.
    @Test func phoneticParticlesConvert() throws {
        let engine = try makeEngine(phonetic: true)
        engine.insert("watashiwagakuseidesu")
        #expect(engine.state.markedText == "わたしわがくせいです")
        _ = engine.convert()
        #expect(engine.state.markedText == "私は学生です")
        let commit = try #require(engine.commitConverted())
        #expect(commit.reading == "わたしはがくせいです")
        #expect(try converted("toukyoueikimasu") == "東京へ行きます")
        #expect(try converted("ochawonomu") == "お茶を飲む")
        #expect(try converted("konnnichiwa") == "こんにちは")
        #expect(try converted("konbanwa") == "こんばんは")
    }

    @Test func phoneticParticlesAreOptional() throws {
        #expect(try converted("watashiwa", phonetic: false) != "私は")
        let engine = try makeEngine(phonetic: true, kanaInput: true)
        engine.insert("わたしわ")
        _ = engine.convert()
        #expect(engine.state.markedText != "私は")
    }

    /// Words read with わ, え and お stay.
    @Test func phoneticParticlesLeaveWordsAlone() throws {
        #expect(try converted("kawagaaru") == "川がある")
        #expect(try converted("hawai") == "ハワイ")
        #expect(try converted("watashihagakuseidesu") == "私は学生です")
    }

    /// A single n before a vowel or y reads as ん where the sentence wants
    /// it; the kana shows as typed, and the words are learned under the
    /// reading with ん.
    @Test func aSingleNReadsAsNWhereItFits() throws {
        let engine = try makeEngine(contextualN: true)
        engine.insert("geninhafumeidesu")
        #expect(engine.state.markedText == "げにんはふめいです")
        _ = engine.convert()
        #expect(engine.state.markedText == "原因は不明です")
        let commit = try #require(engine.commitConverted())
        #expect(commit.reading == "げんいんはふめいです")
        #expect(commit.clauses.map(\.reading).joined() == commit.reading)
        #expect(commit.clauses.map(\.text).joined() == commit.text)
        #expect(try converted("hokennikanyuusuru", contextualN: true) == "保険に加入する")
        #expect(try converted("onnanohitogakita", contextualN: true) == "女の人が来た")
        #expect(try converted("konnichiwa", contextualN: true) == "こんにちは")
        #expect(try converted("konnnichiwa", contextualN: true) == "こんにちは")
    }

    @Test func aSingleNLeavesTheNRowAlone() throws {
        #expect(try converted("konawomazeru", contextualN: true) == "粉を混ぜる")
        #expect(try converted("naniwosuru", contextualN: true) == "何をする")
        #expect(try converted("kanojonohon", contextualN: true) == "彼女の本")
    }

    @Test func aSingleNIsOptional() throws {
        #expect(try converted("geninhafumeidesu") != "原因は不明です")
        let engine = try makeEngine(kanaInput: true, contextualN: true)
        engine.insert("げにんは")
        _ = engine.convert()
        #expect(engine.state.markedText != "原因は")
    }

    /// The first clause never ends inside a word of the user's.
    @Test func theFirstClauseKeepsTheUsersWordsWhole() throws {
        let engine = try makeEngine()
        engine.setUserWords([.init(reading: "くろさきりお", text: "黒崎莉央", isEstablished: true)])
        engine.insert("kurosakiriosannkarame-rugakimashita")
        #expect(engine.convert())
        #expect(engine.state.segments.map(\.text).joined().hasPrefix("黒崎莉央"))
        #expect(focused(engine)?.hasPrefix("黒崎莉央") == true)
    }

    func focused(_ engine: AzooKeyEngine) -> String? {
        engine.state.segments.first { $0.role == .focused }?.text
    }

    /// A z not yet kana shows as typed, which the session's z-symbols read;
    /// the arrows are AzooKey's own.
    @Test func pendingZShowsAsTyped() throws {
        let engine = try makeEngine()
        engine.insert("kaz")
        #expect(engine.state.markedText == "かz")
        #expect(engine.state.caret == 2)
        engine.insert("h")
        #expect(engine.state.markedText == "か←")
    }

    /// Names carry their kind, which the candidate window shows.
    @Test func namesCarryTheirKind() throws {
        let engine = try makeEngine()
        engine.insert("kyouto")
        _ = engine.convert()
        let kyoto = try #require(engine.state.candidates.first { $0.text == "京都" })
        #expect(kyoto.name == .place)
        engine.clear()
        engine.insert("keiko")
        _ = engine.convert()
        #expect(engine.state.candidates.contains { $0.name == .person })
        #expect(engine.state.candidates.first { $0.text == "稽古" }?.name == nil)
        engine.clear()
    }

    @Test func firstDisplayIsBestSentence() throws {
        let engine = try makeEngine()
        engine.insert("kyouhaiitenkidesune")
        #expect(engine.state.segments.map(\.text).joined() == "きょうはいいてんきですね")
        _ = engine.convert()
        #expect(engine.state.segments.map(\.text).joined() == "今日はいい天気ですね")
        #expect(engine.state.segments.first?.role == .focused)
    }

    /// A clause is chosen over the one shown first; clauses left as they
    /// were are not chosen.
    @Test func aChosenClauseKnowsWhatItWasChosenOver() throws {
        let engine = try makeEngine()
        engine.insert("shiki")
        _ = engine.convert()
        let first = engine.state.markedText
        let other = try #require(engine.state.candidates.dropFirst().first { $0.text.count > 1 && $0.text != first })
        guard case .committed(let commit) = engine.select(try #require(other.engineIndex)) else { Issue.record("goes on"); return }
        #expect(commit.clauses.map(\.text) == [other.text] && commit.clauses.map(\.chosenOver) == [first])
        #expect(commit.offered == first)
        engine.insert("watashihagakuseidesu")
        _ = engine.convert()
        #expect(engine.commitConverted()?.clauses.contains { $0.chosenOver != nil } == false)
    }

    @Test func commitsCarryEachClauseWithItsReading() throws {
        let engine = try makeEngine()
        engine.insert("watashihagakuseidesu")
        _ = engine.convert()
        #expect(focused(engine) == "私は")
        let commit = try #require(engine.commitConverted())
        #expect(commit.text == "私は学生です")
        #expect(commit.reading == "わたしはがくせいです")
        #expect(commit.clauses.first == .init(reading: "わたしは", text: "私は"))
        #expect(commit.clauses.map(\.reading).joined() == commit.reading)
        #expect(commit.clauses.map(\.text).joined() == commit.text)
        #expect(engine.state.isEmpty)
    }

    @Test func focusMovesBetweenClauses() throws {
        let engine = try makeEngine()
        engine.insert("watashihagakuseidesu")
        _ = engine.convert()
        engine.moveFocus(forward: true)
        #expect(engine.state.segments.first?.role == .converted)
        #expect(engine.state.segments.first?.text == "私は")
        #expect(focused(engine) != nil && focused(engine) != "私は")
        engine.moveFocus(forward: false)
        #expect(focused(engine) == "私は")
    }

    @Test func resizingTheFocusKeepsTheReading() throws {
        let engine = try makeEngine()
        engine.insert("watashihagakuseidesu")
        _ = engine.convert()
        engine.resizeFocus(by: -1)
        let shorter = try #require(focused(engine))
        #expect(shorter != "私は")
        #expect(engine.state.segments.map(\.text).joined().hasPrefix(shorter))
        let commit = try #require(engine.commitConverted())
        #expect(commit.reading == "わたしはがくせいです")
        #expect(commit.clauses.map(\.reading).joined() == commit.reading)
    }

    @Test func typingDuringConversionKeepsTheFocusedClause() throws {
        let engine = try makeEngine()
        engine.insert("watashiha")
        _ = engine.convert()
        #expect(focused(engine) == "私は")
        engine.insert("ne")
        #expect(engine.state.phase == .composing)
        #expect(engine.state.segments.first?.text == "私は")
        #expect(engine.state.reading == "わたしはね")
        #expect(engine.state.typedText == "watashihane")
        let commit = try #require(engine.commitConverted())
        #expect(commit.text == "私はね")
        #expect(commit.reading == "わたしはね")
    }

    @Test func aSecondConversionKeepsTheFirstClauses() throws {
        let engine = try makeEngine()
        engine.insert("watashiha")
        _ = engine.convert()
        engine.insert("gakusei")
        _ = engine.convert()
        #expect(engine.state.segments.first == CompositionSegment("私は", role: .converted))
        #expect(focused(engine) == "学生")
        // Esc undoes only the second conversion.
        engine.cancelConversion()
        #expect(engine.state.segments.map(\.text) == ["私は", "がくせい"])
        engine.moveFocus(forward: false)
        _ = engine.convert()
        engine.moveFocus(forward: false)
        #expect(engine.state.segments.first?.text == "私は")
        let commit = try #require(engine.commitConverted())
        #expect(commit.text == "私は学生")
        #expect(commit.reading == "わたしはがくせい")
    }

    /// Choosing a clause moves on to the next clause of the best sentence,
    /// whatever the length of the one chosen.
    @Test func choosingAClauseFocusesTheNextClauseOfTheSentence() throws {
        let engine = try makeEngine()
        engine.insert("kyouhaiitenkidesune")
        #expect(engine.convert())
        let sentence = engine.state.segments.map(\.text).joined()
        #expect(sentence == "今日はいい天気ですね")
        #expect(engine.select(0) == .continued)
        #expect(engine.state.segments.map(\.text).joined() == sentence)
        #expect(focused(engine) != nil && focused(engine) != "いいて")
    }

    @Test func voicingMarksJoinTheKanaBeforeThem() throws {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("sugu-azookey-tests")
        var configuration = AzooKeyEngine.Configuration(workingDirectory: work)
        configuration.kanaInput = true
        configuration.liveConversion = true
        let engine = AzooKeyEngine(configuration: configuration)
        for kana in ["き", "ょ", "う", "か", "゛", "あ", "゛", "は", "゜"] { engine.insert(kana) }
        engine.moveCaret(.left)
        engine.moveCaret(.right)
        #expect(engine.state.reading == "きょうがあ゛ぱ")
    }

    @Test func liveConversionShowsAndCommitsTheBestSentence() throws {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("sugu-azookey-tests")
        var configuration = AzooKeyEngine.Configuration(workingDirectory: work)
        configuration.liveConversion = true
        let engine = AzooKeyEngine(configuration: configuration)
        engine.insert("watashihagakuseidesuk")
        #expect(engine.state.segments.map(\.text).joined() == "私は学生ですk")
        engine.deleteBackward()
        engine.moveCaret(.left)
        #expect(engine.state.segments.map(\.text).joined() == "わたしはがくせいです")
        engine.moveCaret(.end)
        let commit = try #require(engine.commitConverted())
        #expect(commit.text == "私は学生です")
        #expect(commit.reading == "わたしはがくせいです")
    }

    /// Needs a model: `SUGU_ZENZAI_MODEL=/path/to/zenz.gguf swift test`.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SUGU_ZENZAI_MODEL"] != nil))
    func turningZenzaiOffReleasesTheModelBetweenCompositions() async throws {
        let model = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["SUGU_ZENZAI_MODEL"]))
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("sugu-azookey-tests")
        var configuration = AzooKeyEngine.Configuration(workingDirectory: work)
        let engine = AzooKeyEngine(configuration: configuration)
        engine.adopt(try #require(await AzooKeyEngine.loadZenzai(model, workingDirectory: work)))
        configuration.zenzaiModel = model
        engine.update(configuration)
        #expect(engine.holdsZenzai)
        engine.insert("watashi")
        configuration.zenzaiModel = nil
        engine.update(configuration)
        #expect(engine.holdsZenzai)
        engine.clear()
        #expect(!engine.holdsZenzai)
        engine.insert("watashihagakuseidesu")
        #expect(engine.convert())
        #expect(engine.state.segments.map(\.text).joined() == "私は学生です")
    }

    /// Words the user taught reach Zenzai's lattice, and Zenzai keeps them
    /// whole once it takes their start. Needs a model, as above.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SUGU_ZENZAI_MODEL"] != nil))
    func zenzaiKeepsTaughtWords() async throws {
        let model = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["SUGU_ZENZAI_MODEL"]))
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("sugu-azookey-tests")
        var configuration = AzooKeyEngine.Configuration(workingDirectory: work)
        let engine = AzooKeyEngine(configuration: configuration)
        engine.adopt(try #require(await AzooKeyEngine.loadZenzai(model, workingDirectory: work)))
        configuration.zenzaiModel = model
        engine.update(configuration)
        let taught = [
            ("きりたにかなで", "桐谷奏", "kiritanikanadesannniaimashita"),
            ("あまのしずく", "天野雫", "amanoshizukuhawatashinotomodachidesu"),
            ("くろさきりお", "黒崎莉央", "kurosakiriosannkaradenwagakimashita"),
            ("さくらばみお", "桜庭澪", "sakurabamiohapianogajouzudesu"),
        ]
        engine.setUserWords(taught.map { .init(reading: $0.0, text: $0.1, isEstablished: false) })
        for (_, word, typed) in taught {
            engine.insert(typed)
            #expect(engine.convert())
            let text = engine.state.segments.map(\.text).joined()
            #expect(text.hasPrefix(word), "\(typed) → \(text)")
            // The rest is converted too, not left in kana.
            #expect(text.dropFirst(word.count).unicodeScalars.contains { $0.properties.isIdeographic }, "\(text)")
            engine.clear()
        }
    }

    @Test func theLanguageModelRanksSentencesThatReadNaturally() throws {
        var builder = CharacterLanguageModelBuilder()
        builder.minimumCount = 1
        for sentence in ["雨が降りそうです。", "明日は雨が降ります。", "雪が降りそうだ。", "古い家です。"] { builder.add(sentence) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sugu-engine-lm-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        try builder.build().data.write(to: url)

        let engine = try makeEngine()
        engine.insert("amegafurisoudesu")
        #expect(engine.convert())
        let plain = engine.state.segments.map(\.text).joined()
        engine.clear()
        engine.languageModel = BlendedLanguageModel(base: try CharacterLanguageModel(contentsOf: url))
        engine.insert("amegafurisoudesu")
        #expect(engine.convert())
        #expect(engine.state.segments.map(\.text).joined() == "雨が降りそうです")
        #expect(plain != "雨が降りそうです", "the converter alone already ranks it first; pick another sentence")
        // The first clause is the one the ranked sentence wrote.
        #expect(engine.state.segments.first { $0.role == .focused }?.text == "雨が")
    }

    @Test func theLanguageModelRespellsAWordTheConverterDidNotPropose() throws {
        let engine = try makeEngine()
        engine.insert("yukigatakusanfutteimasu")
        #expect(engine.convert())
        let plain = engine.state.segments.map(\.text).joined()
        #expect(!plain.hasPrefix("雪が"), "the converter alone already writes 雪が; pick another sentence")
        engine.clear()
        engine.languageModel = try testLanguageModel(["雪が沢山降っています。", "雪が降っています。", "昨日は雪が降った。"])
        engine.insert("yukigatakusanfutteimasu")
        #expect(engine.convert())
        #expect(engine.state.segments.map(\.text).joined() == "雪が沢山降っています")
        #expect(engine.state.segments.first { $0.role == .focused }?.text == "雪が")
        let commit = try #require(engine.commitConverted())
        #expect(commit.text == "雪が沢山降っています")
        #expect(commit.reading == "ゆきがたくさんふっています")
    }

    /// The converter can write a particle and the word after it as one
    /// element (を引き); the word is respelled all the same. With the
    /// bundled model, which leaves the bench's sentences out.
    @Test(.enabled(if: hasEngineData)) func respellingReachesAWordJoinedToItsParticle() throws {
        let engine = try makeEngine()
        engine.insert("kanojohapianowohikimasu")
        #expect(engine.convert())
        #expect(engine.state.segments.map(\.text).joined() != "彼女はピアノを弾きます", "the converter alone already writes 弾き; pick another sentence")
        engine.clear()
        engine.languageModel = try bundledLanguageModel("ja")
        engine.insert("kanojohapianowohikimasu")
        #expect(engine.convert())
        #expect(engine.state.segments.map(\.text).joined() == "彼女はピアノを弾きます")
    }

    /// A word joined to its particle may also be written in kana when the
    /// model prefers it: the same word, so only the model decides.
    @Test(.enabled(if: hasEngineData)) func aWordJoinedToItsParticleMayBeWrittenInKana() throws {
        let engine = try makeEngine()
        engine.languageModel = try bundledLanguageModel("ja")
        engine.insert("yukigatakusanfutteimasu")
        #expect(engine.convert())
        #expect(engine.state.segments.map(\.text).joined() == "雪がたくさん降っています")
    }

    /// A conversion that is one clause takes the language model's order
    /// too, conditioned on the text before it.
    @Test(.enabled(if: hasEngineData)) func aSingleClauseIsRankedAfterTheTextBeforeIt() throws {
        let engine = try makeEngine()
        engine.languageModel = try bundledLanguageModel("ja")
        for (context, expected) in [("寒いのでコートを", "着ます"), ("明日の朝またここに", "来ます")] {
            engine.setLeftContext(context)
            engine.insert("kimasu")
            #expect(engine.convert())
            #expect(engine.state.segments.map(\.text).joined() == expected)
            #expect(Set(engine.state.candidates.map(\.text)).count == engine.state.candidates.count)
            engine.clear()
        }
    }

    @Test func respellingLeavesTheUsersWords() throws {
        let engine = try makeEngine()
        engine.setUserWords([.init(reading: "ゆき", text: "行き", isEstablished: true)])
        engine.languageModel = try testLanguageModel(["雪が沢山降っています。", "雪が降っています。", "昨日は雪が降った。"])
        engine.insert("yukigatakusanfutteimasu")
        #expect(engine.convert())
        #expect(engine.state.segments.map(\.text).joined().hasPrefix("行きが"))
    }

    /// Compiles names as `scripts/build-data.sh` does.
    func builtNames(_ table: String, count: Int = 3) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("sugu-names-\(UUID().uuidString)")
        #expect(try JapaneseNames.build(JapaneseNames.Name.names(in: table), to: folder) == count)
        return folder
    }

    private static let names = """
    # a comment
    坂本龍一\tさかもとりゅういち\t3756\th
    綾鷺澪凪\tあやさぎみおな\t2000\th
    鵺塚事変\tぬえづかじへん\t500\t-
    broken\tline
    """

    @Test func namesInKanaNeedNoReading() {
        let names = JapaneseNames.Name.names(in: "ジャン＝リュック・ゴダール\t\t40\th\nけいおん!\t\t90\t-\nヱヴァ\t\t9\t-\nルイ16世\tるい16せい\t860\th\nプレミアリーグ2025\t\t70\t-")
        #expect(names.map(\.reading) == ["じゃんりゅっくごだーる", "けいおん", "ゑゔぁ", "るい16せい", "ぷれみありーぐ2025"])
    }

    /// Many short readings are also the end of one word and the beginning of
    /// the next.
    @Test func shortNamesCostMore() throws {
        let names = JapaneseNames.Name.names(in: "斯波氏\tしばし\t50\t-\n今田美桜\tいまだみお\t50\th\n池江璃花子\tいけえりかこ\t50\th\n目黒蓮\tめぐろれん\t9999999\th")
        try #require(names.count == 4)
        #expect(names[0].value == names[1].value - 1)
        #expect(names[1].value == names[2].value)
        #expect(names[3].value == -10)
    }

    @Test func namesLookedUpConvertWhole() async throws {
        let folder = try builtNames(Self.names)
        defer { try? FileManager.default.removeItem(at: folder) }
        let engine = try makeEngine(), named = try makeEngine(names: folder)
        for (typed, name) in [("ayasagimiona", "綾鷺澪凪"), ("nuedukajihenn", "鵺塚事変")] {
            engine.insert(typed)
            _ = engine.convert()
            #expect(engine.state.markedText != name, "the dictionary has it already; pick another name")
            engine.clear()
        }
        // From the files, and from the dictionary loaded into memory.
        for _ in 0..<2 {
            for (typed, name) in [("ayasagimiona", "綾鷺澪凪"), ("nuedukajihenn", "鵺塚事変"), ("sakamotoryuuiti", "坂本龍一")] {
                named.insert(typed)
                #expect(named.state.candidates.contains { $0.text == name })
                _ = named.convert()
                // One clause, though 坂本 is a word too.
                #expect(named.state.segments.map(\.text) == [name])
                named.clear()
            }
            named.insert("ayasagimionanoongaku")
            _ = named.convert()
            #expect(named.state.markedText == "綾鷺澪凪の音楽")
            named.clear()
            named.adopt(await AzooKeyEngine.loadMemoryDictionary(names: folder))
        }
    }

    /// こー is a word as well, and the clause list would put it first.
    @Test(.enabled(if: hasEngineData)) func aWordIsNotSplitIntoClauses() throws {
        let engine = try makeEngine()
        engine.languageModel = try bundledLanguageModel("ja")
        engine.insert("koーhiー")
        #expect(engine.convert())
        #expect(engine.state.segments.map(\.text) == ["コーヒー"])
    }

    /// The language model has read few names; by their characters it would
    /// write them in kana.
    @Test(.enabled(if: hasEngineData)) func theLanguageModelLeavesNamesInKanji() throws {
        let folder = try builtNames("""
        今田美桜\tいまだみお\t4000\th
        池江璃花子\tいけえりかこ\t3000\th
        目黒蓮\tめぐろれん\t5000\th
        エマ・ワトソン\t\t1300\th
        """, count: 4)
        defer { try? FileManager.default.removeItem(at: folder) }
        let engine = try makeEngine(names: folder)
        engine.languageModel = try bundledLanguageModel("ja")
        for (typed, name) in [("imadamio", "今田美桜"), ("ikeerikako", "池江璃花子"), ("megurorenn", "目黒蓮"), ("emawatoson", "エマ・ワトソン")] {
            engine.insert(typed)
            _ = engine.convert()
            #expect(engine.state.markedText == name)
            engine.clear()
        }
        // Everyday words in Latin letters are listed as names too. ゴジラ is
        // one of the converter's own names, not ご自ら.
        for (typed, word) in [("baーbekyuー", "バーベキュー"), ("nachuraru", "ナチュラル"), ("gojira", "ゴジラ")] {
            engine.insert(typed)
            _ = engine.convert()
            #expect(engine.state.markedText == word)
            engine.clear()
        }
    }

    /// A short name does not take the place of the kana that end a verb or a
    /// word of their own: 早く出発し楊.
    @Test(.enabled(if: hasEngineData)) func namesStayOutOfEverydaySentences() throws {
        let folder = try builtNames("""
        楊\tよう\t3000\th
        使徒\tしと\t2000\t-
        斯波氏\tしばし\t40\t-
        """)
        defer { try? FileManager.default.removeItem(at: folder) }
        let engine = try makeEngine(names: folder)
        engine.languageModel = try bundledLanguageModel("ja")
        for (typed, sentence) in [("hayakushuppatsushiyou", "早く出発しよう"), ("sonomonndaiwosaranichousashiyou", "その問題をさらに調査しよう"), ("shibashimatta", "しばし待った")] {
            engine.insert(typed)
            _ = engine.convert()
            #expect(engine.state.markedText == sentence)
            engine.clear()
        }
    }

    @Test func theDictionaryInMemoryKeepsTheUsersWords() async throws {
        let engine = try makeEngine()
        engine.setUserWords([.init(reading: "すぐ", text: "数具", isEstablished: true)])
        engine.insert("sugu")
        engine.clear()
        engine.adopt(await AzooKeyEngine.loadMemoryDictionary(names: nil))
        engine.insert("sugu")
        #expect(engine.convert())
        #expect(engine.state.candidates.contains { $0.text == "数具" })
        #expect(engine.state.candidates.contains { $0.text == "直ぐ" || $0.text == "すぐ" })
    }

    @Test func cancellingAConversionThenTypingKeepsConverting() throws {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("sugu-azookey-tests")
        var configuration = AzooKeyEngine.Configuration(workingDirectory: work)
        configuration.liveConversion = true
        let engine = AzooKeyEngine(configuration: configuration)
        for character in "sakanawoturiniikimasu" { engine.insert(String(character)) }
        #expect(engine.convert())
        engine.cancelConversion()
        #expect(engine.state.segments.map(\.text).joined() == "魚を釣りに行きます")
        engine.insert("k")
        #expect(engine.state.segments.map(\.text).joined().hasPrefix("魚を釣りに行きます"))
    }

    @Test func restoredReadingsConvertAgain() throws {
        let engine = try makeEngine()
        engine.restore(reading: "わたしはがくせいです")
        #expect(engine.state.phase == .converting)
        #expect(engine.state.segments.map(\.text).joined() == "私は学生です")
    }
}
