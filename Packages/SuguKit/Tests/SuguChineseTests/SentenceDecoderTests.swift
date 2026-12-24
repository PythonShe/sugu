import Foundation
import SuguCore
import SuguLM
@testable import SuguChinese
import Testing

@MainActor
@Suite struct SentenceDecoderTests {
    /// The sample dictionary's characters on a model of random weights,
    /// whose taste shares nothing with the dictionary's.
    static func model(seed: UInt64 = 7) throws -> CharacterModel {
        let scalars = Set((0..<Sample.words.pairCount).map { Sample.words.scalar(of: WordLexicon.Pair($0)) }).sorted { $0.value < $1.value }
        // One it does not know.
        let known: [Unicode.Scalar?] = [nil, nil, nil] + scalars.filter { $0 != "麻" }.prefix(TransformerTests.vocabulary - 3).map { $0 }
        return try TransformerTests.open(TransformerTests.randomModel(seed: seed, characters: known))
    }

    private func decoder(_ tree: TextTree?, lexicons: [WordLexicon] = [Sample.words], scheme: PinyinScheme = .fullPinyin) -> SentenceDecoder {
        SentenceDecoder(lexicons: lexicons, spellings: PinyinSpellings(syllabary: Sample.syllabary, scheme: scheme), tree: tree)
    }

    private func texts(_ decoder: SentenceDecoder, _ keys: String) -> [String] {
        decoder.update(Array(keys.utf8))
        return decoder.sentences().map { text(of: $0, in: decoder) }
    }

    private func text(of sentence: SentenceDecoder.Sentence, in decoder: SentenceDecoder) -> String {
        decoder.pieces(of: sentence, endingAt: decoder.graph.end).map { decoder.text(of: $0.word) }.joined()
    }

    @Test func withoutAModelTheDictionaryDecides() {
        let decoder = decoder(nil)
        #expect(texts(decoder, "nihao").first == "你好")
        #expect(texts(decoder, "zhongguoren").first == "中国人")
        #expect(texts(decoder, "nishizhongguorenma").first == "你是中国人吗")
        #expect(texts(decoder, "").isEmpty)
        #expect(texts(decoder, "i").isEmpty)
    }

    /// Every conversion's score is what its characters add up to after
    /// the text before them, however the words divide them.
    @Test func sentencesScoreAsTheirText() throws {
        let model = try Self.model(), tree = TextTree(model: model), decoder = decoder(tree)
        // But for words the model finds too unlikely.
        decoder.settings.leastReading = .infinity
        let context = "中国人".unicodeScalars.map { model.token(of: $0) }
        tree.setContext(context)
        decoder.setRoot(tree.root, text: "中国人")
        let other = TextTree(model: model)
        for keys in ["nishixianshengma", "xianshiren", "nihao", "zhongguorenshizhongguoren"] {
            decoder.update(Array(keys.utf8))
            // Single words may have been only looked at.
            let sentences = decoder.sentences().filter { $0.start > 0 }
            #expect(!sentences.isEmpty)
            for sentence in sentences {
                let text = text(of: sentence, in: decoder)
                var sum: Float = 0
                other.setContext(context)
                var node = other.root
                for scalar in text.unicodeScalars {
                    let token = model.token(of: scalar)
                    var probability: Float = 0
                    withUnsafePointer(to: token) { token in
                        withUnsafeMutablePointer(to: &probability) {
                            other.logProbabilities(of: .init(start: token, count: 1), after: node, into: .init(start: $0, count: 1))
                        }
                    }
                    sum += probability - (token == CharacterModel.unknownToken ? decoder.settings.unknownPenalty : 0)
                    node = other.child(of: node, token)!
                    other.evaluate()
                }
                #expect(abs(sum - sentence.reading) < 0.001, "\(text)")
            }
        }
    }

    /// With beams wide enough to drop nothing, the default ones lose
    /// nothing either on short keys.
    @Test func narrowBeamsFindWhatWideOnesDo() throws {
        let tree = TextTree(model: try Self.model(seed: 11)), narrow = decoder(tree), wide = decoder(tree)
        wide.settings.beam = 400
        wide.settings.read = 400
        for keys in ["nihao", "xianren", "shishi", "wo", "zhongguo", "shengren", "anfangan"] {
            #expect(texts(narrow, keys).first == texts(wide, keys).first, "\(keys)")
        }
    }

    /// Typing key by key, deleting and typing on gives what the keys give
    /// at once.
    @Test func typingMatchesConvertingAtOnce() throws {
        let model = try Self.model(seed: 13)
        for scheme in [PinyinScheme.fullPinyin, .xiaohe] {
            let tree = TextTree(model: model), typed = decoder(tree, scheme: scheme)
            var generator = Seeded(state: 3), keys: [UInt8] = []
            let pieces = scheme == .fullPinyin ? ["ni", "hao", "zhong", "guo", "ren", "sh", "xian", "'", "s"] : ["ni", "hc", "vs", "go", "rf", "u", "xm"]
            for _ in 0..<150 {
                if Int.random(in: 0..<4, using: &generator) == 0 || keys.count > 24 {
                    keys.removeLast(min(keys.count, Int.random(in: 1...6, using: &generator)))
                } else {
                    keys += Array(pieces.randomElement(using: &generator)!.utf8)
                }
                typed.update(keys)
                let fresh = decoder(TextTree(model: model), scheme: scheme)
                fresh.update(keys)
                let a = typed.sentences(), b = fresh.sentences()
                #expect(a.map { text(of: $0, in: typed) } == b.map { text(of: $0, in: fresh) })
                #expect(zip(a, b).allSatisfy { abs($0.score - $1.score) < 0.0001 })
                #expect(typed.beginnings(limit: 50).map { typed.text(of: $0.word.word) } == fresh.beginnings(limit: 50).map { fresh.text(of: $0.word.word) })
            }
        }
    }

    /// Longer than the model's room for text, a sentence still converts.
    @Test func sentencesOutgrowTheModel() throws {
        let tree = TextTree(model: try Self.model()), decoder = decoder(tree)
        let keys = String(repeating: "zhongguoren", count: 12)
        for length in stride(from: 11, through: keys.count, by: 11) {
            #expect(texts(decoder, String(keys.prefix(length))).first?.count == length / 11 * 3)
        }
    }

    @Test func beginningsAreTheLongestFirst() {
        let decoder = decoder(nil)
        decoder.update(Array("zhongguorenshi".utf8))
        let beginnings = decoder.beginnings(limit: 100)
        #expect(beginnings.map(\.end) == beginnings.map(\.end).sorted(by: >))
        #expect(beginnings.first.map { decoder.text(of: $0.word.word) } == "中国人")
        #expect(beginnings.contains { decoder.text(of: $0.word.word) == "中国" && $0.end == 8 })
        #expect(beginnings.contains { decoder.text(of: $0.word.word) == "中" && $0.end == 5 })
        // Asking for more only adds to the end.
        let few = decoder.beginnings(limit: 2)
        #expect(few.map { decoder.text(of: $0.word.word) } == beginnings.prefix(few.count).map { decoder.text(of: $0.word.word) })
    }

    @Test func completionsGoOnFromTheKeys() {
        let decoder = decoder(nil)
        decoder.update(Array("zhongguo".utf8))
        #expect(decoder.completions(limit: 5).map { decoder.text(of: $0.word) } == ["中国人"])
        decoder.update(Array("ren".utf8))
        #expect(decoder.completions(limit: 5).isEmpty)
    }

    @Test func tonesPickAmongHomophones() {
        let decoder = decoder(nil)
        func first(_ syllables: (String, Int)...) -> String? {
            decoder.update(syllables.map { TonedSyllable(syllable: Sample.id($0.0), tone: $0.1) })
            return decoder.sentences().first.map { text(of: $0, in: decoder) }
        }
        #expect(first(("shi", 4)) == "是")
        #expect(first(("shi", 2)) == "时")
        #expect(first(("ni", 3), ("hao", 3)) == "你好")
        #expect(first(("ma", 1), ("ma", 5)) == "妈妈")
        // 生 is neutral in 先生, and may be typed in its own tone.
        #expect(first(("xian", 1), ("sheng", 5)) == "先生")
        #expect(first(("xian", 1), ("sheng", 1)) == "先生")
        #expect(first(("shi", 1)) == nil)
    }

    /// A word of the user's own joins sentences like the dictionary's.
    @Test func aSecondLexiconTakesPart() throws {
        var builder = WordLexiconBuilder(syllabary: Sample.syllabary)
        builder.add([.init("安", syllable: Sample.id("an")), .init("英", syllable: Sample.id("ying")), .init("好", syllable: Sample.id("hao"))], cost: 3)
        let decoder = decoder(nil, lexicons: [Sample.words, try builder.lexicon()])
        #expect(texts(decoder, "nishianyinghaoma").first == "你是安英好吗")
        #expect(texts(self.decoder(nil), "nishianyinghaoma").first != nil)
    }

    /// What the user typed before is likelier than the model has it.
    @Test func theUsersOwnTextCounts() throws {
        let model = try Self.model(seed: 17), tree = TextTree(model: model), decoder = decoder(tree)
        tree.setContext([model.token(of: "好")])
        decoder.setRoot(tree.root, text: "好")
        let before = texts(decoder, "shi")
        let wanted = try #require(before.last { "事市时十".contains($0) })
        let personal = PersonalNGrams()
        personal.add("好" + wanted, count: 40)
        decoder.personal = personal
        #expect(texts(decoder, "shi").first == wanted)
        #expect(before.first != wanted)
    }
}
