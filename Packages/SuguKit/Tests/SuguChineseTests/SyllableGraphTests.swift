import SuguCore
@testable import SuguChinese
import Testing

@Suite struct SyllableGraphTests {
    private func graph(_ keys: String, scheme: PinyinScheme = .fullPinyin, fuzzy: Set<FuzzyPinyin> = []) -> SyllableGraph {
        var graph = SyllableGraph(spellings: PinyinSpellings(syllabary: Sample.syllabary, scheme: scheme, fuzzy: fuzzy))
        graph.update(Array(keys.utf8))
        return graph
    }

    /// The syllables that the last keys from `start` can be, at up to
    /// `cost`.
    private func last(_ graph: SyllableGraph, from start: Int, upTo cost: Float = .infinity) -> Set<String> {
        Set(graph.lastEdges.filter { $0.from == start && $0.cost <= cost }.flatMap { $0.syllables.map { Sample.syllabary.names[Int($0)] } })
    }

    @Test func wholeSyllablesCostNothing() {
        let graph = graph("zhongguoren")
        #expect(graph.cost == 0)
        #expect(graph.boundaries(leadingTo: 11, isLast: true) == [0, 5, 8])
        #expect(last(graph, from: 8, upTo: 0) == ["ren"])
    }

    /// xian is one syllable or two; an apostrophe says which.
    @Test func ambiguousKeysKeepEveryReading() {
        #expect(graph("xian").boundaries(leadingTo: 4, isLast: true) == [0, 2])
        #expect(last(graph("xian"), from: 0, upTo: 0) == ["xian"])
        #expect(last(graph("xian"), from: 2, upTo: 0) == ["an"])
        #expect(last(graph("xi'an"), from: 0) == [])
        #expect(last(graph("xi'an"), from: 2, upTo: 0) == ["an"])
        // fan'gan and fang'an.
        #expect(graph("fangan").boundaries(leadingTo: 6, isLast: true) == [0, 3, 4])
    }

    @Test func separatorsAfterASyllableFinishIt() {
        #expect(last(graph("xi"), from: 0).contains("xian"))
        #expect(last(graph("xi'"), from: 0) == ["xi"])
        #expect(graph("xi''").end == 2)
        #expect(graph("'").end == 0)
        #expect(graph("'xi''an").cost == 0)
    }

    @Test func initialsAndUnfinishedSyllablesCost() {
        #expect(last(graph("zh"), from: 0) == ["zhong"])
        #expect(last(graph("z"), from: 0) == ["zhong", "zong"])
        #expect(last(graph("zhon"), from: 0) == ["zhong"])
        #expect(graph("zhg").cost == PinyinSpellings.Cost.abbreviation + PinyinSpellings.Cost.unfinishedInitial)
        // ya is itself before it is the beginning of yan.
        let readings = graph("ya").lastEdges.filter { $0.from == 0 }
        #expect(readings.first?.cost == 0)
        #expect(readings.dropFirst().allSatisfy { $0.cost >= PinyinSpellings.Cost.unfinished + PinyinSpellings.Cost.unfinishedThoughWhole })
        // An interjection is no way to end xian after xia.
        #expect(!graph("xian").boundaries(leadingTo: 4, isLast: true).contains(3))
    }

    @Test func umlautsMayBeTypedAsU() {
        #expect(last(graph("nv"), from: 0, upTo: 0) == ["nv"])
        #expect(last(graph("xve"), from: 0, upTo: 0) == ["xue"])
        #expect(last(graph("xue"), from: 0, upTo: 0) == ["xue"])
    }

    @Test func swappedLettersAreRead() {
        #expect(last(graph("nihoa"), from: 2) == ["hao"])
        #expect(graph("nihoa").cost == PinyinSpellings.Cost.slip)
        // Letters that are a syllable themselves are not taken for another.
        #expect(last(graph("an"), from: 0, upTo: PinyinSpellings.Cost.slip) == ["an"])
        #expect(last(graph("shen"), from: 0, upTo: PinyinSpellings.Cost.slip) == ["shen"])
    }

    @Test func fuzzyPairsAreReadAtACost() {
        #expect(last(graph("zong"), from: 0, upTo: 2) == ["zong"])
        #expect(last(graph("zong", fuzzy: [.zZh]), from: 0, upTo: 0) == ["zong"])
        #expect(last(graph("zong", fuzzy: [.zZh]), from: 0, upTo: 2) == ["zong", "zhong"])
        #expect(last(graph("sen", fuzzy: [.sSh, .enEng]), from: 0, upTo: 2) == ["shen", "sheng"])
    }

    @Test func nothingReadsWhatNoSyllableBegins() {
        #expect(!graph("niv").cost.isFinite)
        #expect(!graph("i").cost.isFinite)
    }

    @Test func doublePinyinReadsPairs() {
        #expect(last(graph("nihc", scheme: .xiaohe), from: 2, upTo: 0) == ["hao"])
        #expect(last(graph("vsgo", scheme: .xiaohe), from: 0) == [])
        #expect(graph("vsgo", scheme: .xiaohe).cost == 0)
        #expect(last(graph("y;", scheme: .microsoft), from: 0, upTo: 0) == ["ying"])
        // Only after an initial, on the second key of a pair.
        let microsoft = graph("", scheme: .microsoft)
        #expect(microsoft.isFinal(UInt8(ascii: ";"), after: Array("y".utf8)))
        #expect(!microsoft.isFinal(UInt8(ascii: ";"), after: Array("yi".utf8)))
        #expect(!microsoft.isFinal(UInt8(ascii: ";"), after: Array("n'".utf8)))
        #expect(!microsoft.isFinal(UInt8(ascii: ";"), after: []))
    }

    /// However the keys came to be, the graph is what they alone make it.
    @Test func editingKeepsWhatStillHolds() {
        var generator = Seeded(state: 5)
        for scheme in [PinyinScheme.fullPinyin, .xiaohe] {
            var edited = graph("", scheme: scheme), keys: [UInt8] = []
            for _ in 0..<400 {
                switch Int.random(in: 0..<10, using: &generator) {
                case 0..<6: keys += Array(["ni", "hao", "zh", "ong", "g", "uo", "'", "xian", "a"].randomElement(using: &generator)!.utf8)
                case 6, 7: keys.removeLast(min(keys.count, 3))
                case 8: if !keys.isEmpty { keys.remove(at: Int.random(in: keys.indices, using: &generator)) }
                default: keys = []
                }
                let before = edited.keys
                let shared = edited.update(keys)
                #expect(before.prefix(shared) == keys.prefix(shared))
                let fresh = graph(String(decoding: keys, as: UTF8.self), scheme: scheme)
                #expect(edited.lastEdges == fresh.lastEdges && edited.cost == fresh.cost && edited.end == fresh.end)
                #expect((0...keys.count).allSatisfy { edited.edges(into: $0) == fresh.edges(into: $0) })
            }
        }
    }

    @Test func syllablesOfAWordEndWhereTheyWereTyped() {
        let graph = graph("xianshi")
        #expect(graph.ends(of: [Sample.id("xi"), Sample.id("an"), Sample.id("shi")], from: 0, to: 7) == [2, 4, 7])
        #expect(graph.ends(of: [Sample.id("xian"), Sample.id("shi")], from: 0, to: 7) == [4, 7])
        #expect(graph.ends(of: [Sample.id("ni"), Sample.id("shi")], from: 0, to: 7) == nil)
    }
}
