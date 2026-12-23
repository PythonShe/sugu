import Foundation
internal import KanaKanjiConverterModuleWithDefaultDictionary
import SuguCore

/// What Sugu reads from the converter's candidates: clauses, names, and
/// readings.
extension KanaKanjiConverterModule.Candidate {
    /// The first clause of this sentence: one the converter proposed, or,
    /// when refinement rewrote that clause, the converter's clause of the
    /// same length as this sentence writes it. Lengths are of readings.
    ///
    /// Nil for a sentence that is one clause. A clause never ends inside a
    /// word: the converter lists 坂本 beside the name 坂本龍一, and spelling the
    /// two halves on their own would undo the name. A particle the converter
    /// joined to the word after it (はいい) is no such word.
    func firstClause(among clauses: [KanaKanjiConverterModule.Candidate]) -> KanaKanjiConverterModule.Candidate? {
        var insideWords = IndexSet()
        if data.map(\.word).joined() == text {
            var length = 0
            for word in data {
                if word.ruby.count > 1, !HomophoneRefiner.isFunctionWord(word.lcid) { insideWords.insert(integersIn: (length + 1)..<(length + word.ruby.count)) }
                length += word.ruby.count
            }
        }
        let spans = clauses.filter { $0.rubyCount > 0 && $0.rubyCount < rubyCount && !insideWords.contains($0.rubyCount) }
        if let proposed = spans.filter({ text.hasPrefix($0.text) }).max(by: { $0.value < $1.value }) {
            return proposed
        }
        guard data.map(\.word).joined() == text else { return nil }
        return spans.compactMap { clause -> KanaKanjiConverterModule.Candidate? in
            var words: [DicdataElement] = []
            var length = 0
            for word in data where length < clause.rubyCount {
                words.append(word)
                length += word.ruby.count
            }
            guard length == clause.rubyCount, let last = words.last else { return nil }
            return KanaKanjiConverterModule.Candidate(
                text: words.map(\.word).joined(), value: clause.value, composingCount: clause.composingCount,
                lastMid: last.mid, data: words
            )
        }.max { $0.value < $1.value }
    }

    /// This sentence clause by clause, each with what `offer` wrote for the
    /// same kana where that is another text. Clauses that end where no word
    /// of `offer` does stay together, and all of it is one when its words
    /// do not add up to it.
    func clauses(reading: String, insteadOf offer: KanaKanjiConverterModule.Candidate?) -> [Commit.Clause] {
        guard data.map(\.word).joined() == text, rubyCount == reading.count else {
            return [.init(reading: reading, text: text, chosenOver: offer?.text)]
        }
        // Where each word of the offer ends: characters of it by kana.
        var ends = [0: 0], kana = 0, characters = 0
        for word in offer?.data ?? [] {
            kana += word.ruby.count
            characters += word.word.count
            ends[kana] = characters
        }
        if let offer, kana != rubyCount || characters != offer.text.count {
            return [.init(reading: reading, text: text, chosenOver: offer.text)]
        }
        var clauses: [Commit.Clause] = [], rest = data[...], start = 0, end = 0, words = ""
        while !rest.isEmpty {
            let clause = Self.makePrefixClauseCandidate(data: rest)
            rest = rest.dropFirst(max(1, clause.data.count))
            words += clause.text
            end += clause.rubyCount
            var offered: String?
            if let offer {
                guard let from = ends[start], let to = ends[end] else { continue }
                offered = String(offer.text.dropFirst(from).prefix(to - from))
            }
            clauses.append(.init(reading: String(reading.dropFirst(start).prefix(end - start)), text: words, chosenOver: offered))
            (start, words) = (end, "")
        }
        return clauses
    }

    /// Word classes of names: places, people, organizations.
    private static let properNounClasses: Set<Int> = Set(
        [CIDData.固有名詞, .人名一般, .人名姓, .人名名, .固有名詞組織, .地名一般].map(\.cid)
    )
    private static let personClasses: Set<Int> = Set([CIDData.人名一般, .人名姓, .人名名].map(\.cid))
    private static let placeClasses: Set<Int> = [CIDData.地名一般.cid]

    /// The kind of name this is when all of it is one.
    var nameKind: SuguCore.Candidate.Name? {
        let classes = Set(data.map(\.lcid))
        guard !classes.isEmpty, classes.isSubset(of: Self.properNounClasses) else { return nil }
        if classes.isSubset(of: Self.personClasses) { return .person }
        if classes.isSubset(of: Self.placeClasses) { return .place }
        return .other
    }

    /// All of its reading in hiragana, past what was typed in a prediction.
    var fullReading: String { WidthConversion.hiragana(data.map(\.ruby).joined()) }

    /// The reading in hiragana, when it differs from the text.
    var readingHint: String? {
        let reading = fullReading
        return reading == text || reading.isEmpty ? nil : reading
    }
}
