import Foundation
@testable import SuguChinese
import SuguCore
import Testing

@Suite struct WordLexiconTests {
    private func words(_ syllables: String..., in lexicon: WordLexicon = Sample.words) -> [String] {
        var found: [String] = []
        lexicon.forEachWord(readAs: syllables.map { lexicon.syllabary.id(of: $0)! }) { text, _ in found.append(text) }
        return found
    }

    @Test func wordsAreFoundByTheirSyllables() {
        #expect(words("ni", "hao") == ["你好"])
        #expect(words("zhong", "guo", "ren") == ["中国人"])
        // The likeliest first; a character read in two tones is there twice.
        #expect(words("shi") == ["是", "事", "时", "市", "十"])
        #expect(words("hao") == ["好", "号", "好"])
        #expect(words("hao", "ni") == [])
        #expect(Sample.words.longestWord == 3)
    }

    @Test func umlautsAreWrittenV() {
        #expect(words("lv", "se") == ["绿色"])
        #expect(Sample.syllabary.id(of: "lü") == nil)
        #expect(WordLexiconBuilder.syllable("lüè")! == ("lve", 4))
        #expect(WordLexiconBuilder.syllable("ê̄")! == ("e", 1))
        #expect(WordLexiconBuilder.syllable("er2") == nil)
    }

    @Test func lessLikelyWordsCostMore() {
        var costs: [Float] = []
        Sample.words.forEachWord(readAs: [Sample.id("shi")]) { costs.append($1) }
        #expect(costs == costs.sorted() && costs[0] > 0)
        #expect(abs(costs[1] - costs[0] - log(9500 / 3000)) < 0.001)
    }

    @Test func tonesOfACharacterAreKnown() throws {
        let hao = Sample.id("hao")
        #expect(Sample.words.reads(TonedSyllable(syllable: hao, tone: 3)))
        #expect(Sample.words.reads(TonedSyllable(syllable: hao, tone: 4)))
        #expect(!Sample.words.reads(TonedSyllable(syllable: hao, tone: 1)))
        let pair = try #require((0..<Sample.words.pairCount).map { WordLexicon.Pair($0) }.first { Sample.words.scalar(of: $0) == "好" })
        #expect(Sample.words.hasTone(7 - Sample.words.tone(of: pair), likePair: pair))
        #expect(!Sample.words.hasTone(1, likePair: pair))
    }

    /// What a word's first character leaves open: all words that begin
    /// with 中 against 中国 alone.
    @Test func beginningsCostWhatTheirWordsDoTogether() {
        let table = Sample.words.tables[1], word = (0..<table.count).first { Sample.words.text(length: 2, word: $0) == "中国" }!
        let share = Sample.words.beginningCost(of: table.pair(word, 0)) - table.cost(word)
        #expect(abs(share - log(6000 / 13000)) < 0.01)
    }

    @Test func aLexiconReadsTheSameFromAFile() throws {
        let data = try WordLexiconBuilder(rimeDictionaries: [Sample.dictionary]).data()
        #expect(try data == WordLexiconBuilder(rimeDictionaries: [Sample.dictionary]).data())
        let url = try temporaryFile(data)
        defer { try? FileManager.default.removeItem(at: url) }
        let lexicon = try WordLexicon(contentsOf: url)
        #expect(lexicon.wordCount == Sample.words.wordCount && lexicon.syllabary == Sample.syllabary)
        #expect(words("xi", "an", in: lexicon) == ["西安"])
    }

    /// Words looked up come without a reading: each is read as the
    /// dictionary reads its parts, a person's first character as a surname.
    @Test func namesAreReadAsTheirParts() throws {
        let names = NameWord.words(in: """
        # a comment
        中国时候\t400\t-
        任爱国\t900\th
        任爱西\t900\t-
        儿国\t100\t-
        犇中\t100\t-
        中国\t1\t-
        broken\tline
        """)
        #expect(names.count == 6)
        #expect(names.filter(\.isPerson).map(\.text) == ["任爱国"])
        let dictionary = Sample.dictionary + "\n任\trèn\t900"
        let lexicon = try WordLexiconBuilder(rimeDictionaries: [dictionary], names: names).lexicon()
        func reading(_ text: String) -> String? { lexicon.reading(of: text)?.map { "\($0.name)\($0.tone)" }.joined(separator: " ") }
        #expect(words("zhong", "guo", "shi", "hou", in: lexicon) == ["中国时候"])
        #expect(reading("任爱国") == "ren2 ai4 guo2")
        #expect(reading("任爱西") == "ren4 ai4 xi1")
        // No reading for a character, no word.
        #expect(lexicon.wordCount == (try WordLexiconBuilder(rimeDictionaries: [dictionary]).lexicon().wordCount) + 4)
    }

    /// A word the dictionary has is not made rarer by few looking it up.
    @Test func namesOnlyAddWeight() throws {
        func cost(views: Int) throws -> Float {
            let lexicon = try WordLexiconBuilder(rimeDictionaries: [Sample.dictionary], names: [.init(text: "反感", views: views, isPerson: false)]).lexicon()
            var found: Float = .infinity
            lexicon.forEachWord(readAs: [lexicon.syllabary.id(of: "fan")!, lexicon.syllabary.id(of: "gan")!]) { if $0 == "反感" { found = $1 } }
            return found
        }
        let few = try cost(views: 1), many = try cost(views: 10_000)
        #expect(many < few - 2)
        #expect(NameWord(text: "反感", views: .max, isPerson: false).weight == 50_000)
    }

    /// 样子 stays before 杨紫, however many look them up.
    @Test func namesYieldToCommonWords() throws {
        let names = [NameWord(text: "方安", views: 100_000, isPerson: false), NameWord(text: "反安", views: 100_000, isPerson: false)]
        let lexicon = try WordLexiconBuilder(rimeDictionaries: [Sample.dictionary], names: names).lexicon()
        #expect(words("fang", "an", in: lexicon) == ["方案", "方安"])
        // 反感 is not common enough to matter, nor does it sound the same.
        #expect(words("fan", "an", in: lexicon) == ["反安"])
    }

    /// 马里 stays after 玛丽: the dictionary has counted both. A name it only
    /// lists, or one looked up as much as the words are used, moves up.
    @Test func countedNamesKeepTheirPlace() throws {
        /// Above that of a common word that sounds the same.
        func cost(_ weight: Int, views: Int) throws -> Float {
            let dictionary = Sample.dictionary + "\n反案\tfǎn àn\t1400\n反按\tfǎn àn\t\(weight)\n按\tàn\t800"
            let lexicon = try WordLexiconBuilder(rimeDictionaries: [dictionary], names: [.init(text: "反按", views: views, isPerson: false)]).lexicon()
            var costs: [String: Float] = [:]
            lexicon.forEachWord(readAs: [lexicon.syllabary.id(of: "fan")!, lexicon.syllabary.id(of: "an")!]) { costs[$0] = $1 }
            return costs["反按"]! - costs["反案"]!
        }
        #expect(try abs(cost(400, views: 20) - log(1400 / 400)) < 0.01)
        #expect(try abs(cost(250, views: 20) - log(1400 / 1118)) < 0.01)
        #expect(try abs(cost(400, views: 100) - log(1400 / 1399)) < 0.01)
    }

    /// However many names begin with 中, 中国 is as likely after it.
    @Test func namesLeaveTheOtherWordsTheirShare() throws {
        let names = ["中方", "中爱", "中安", "中英"].map { NameWord(text: $0, views: 1000, isPerson: false) }
        let lexicon = try WordLexiconBuilder(rimeDictionaries: [Sample.dictionary], names: names).lexicon()
        func share(_ lexicon: WordLexicon) -> Float {
            let table = lexicon.tables[1], word = (0..<table.count).first { lexicon.text(length: 2, word: $0) == "中国" }!
            return lexicon.beginningCost(of: table.pair(word, 0)) - table.cost(word)
        }
        #expect(lexicon.wordCount == Sample.words.wordCount + 4)
        #expect(abs(share(lexicon) - share(Sample.words)) < 0.01)
    }

    @Test func aLexiconHasWords() {
        #expect(throws: WordLexicon.FormatError.malformed) { try WordLexiconBuilder(syllabary: Sample.syllabary).lexicon() }
    }

    /// Whatever a damaged file says, it is refused or read within bounds.
    @MainActor @Test func damagedFilesAreRefused() throws {
        let data = try WordLexiconBuilder(rimeDictionaries: [Sample.dictionary]).data()
        for length in stride(from: 0, to: data.count - 8, by: 97) {
            #expect(throws: (any Error).self) { try WordLexicon(data: NSData(data: data.prefix(length))) }
        }
        var generator = Seeded(state: 9)
        for _ in 0..<400 {
            var broken = data
            for _ in 0..<3 { broken[Int.random(in: 0..<data.count, using: &generator)] = UInt8.random(in: 0...255, using: &generator) }
            guard let lexicon = try? WordLexicon(data: NSData(data: broken)) else { continue }
            for syllable in 0..<Syllabary.ID(lexicon.syllabary.count) {
                lexicon.forEachWord(readAs: [syllable]) { _, _ in }
                lexicon.forEachWord(readAs: [syllable, syllable]) { _, _ in }
            }
            _ = lexicon.reading(of: "中国人")
            // And typed on, which reads what the words' own tables say.
            let decoder = SentenceDecoder(lexicons: [lexicon], spellings: PinyinSpellings(syllabary: lexicon.syllabary), tree: nil)
            decoder.update(Array("zhongguorennvershengshi".utf8))
            for sentence in decoder.sentences() { _ = decoder.pieces(of: sentence, endingAt: decoder.graph.end).map { decoder.text(of: $0.word) } }
            _ = decoder.beginnings(limit: 100)
        }
    }

    @Test func textIsReadByItsLikeliestWords() throws {
        func reading(_ text: String) -> String? { Sample.words.reading(of: text)?.map { "\($0.name)\($0.tone)" }.joined(separator: " ") }
        #expect(reading("中国人") == "zhong1 guo2 ren2")
        #expect(reading("你好吗") == "ni3 hao3 ma5")
        #expect(reading("妈妈") == "ma1 ma5")
        #expect(reading("好") == "hao3")
        #expect(reading("中x") == nil)
        #expect(reading("") == nil)
    }

    @Test func keysTypeAReading() {
        #expect(WordLexicon.keys(typing: ["xi", "an"], scheme: .fullPinyin) == "xi'an")
        #expect(WordLexicon.keys(typing: ["fan", "gan"], scheme: .fullPinyin) == "fan'gan")
        #expect(WordLexicon.keys(typing: ["zhong", "guo"], scheme: .fullPinyin) == "zhongguo")
        #expect(WordLexicon.keys(typing: ["zhong", "guo"], scheme: .xiaohe) == "vsgo")
        #expect(WordLexicon.keys(typing: ["ng"], scheme: .xiaohe) == nil)
    }
}
