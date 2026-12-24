import Foundation
internal import KanaKanjiConverterModuleWithDefaultDictionary
import SuguCore

/// Names, titles and new words people look up, compiled into the
/// supplementary dictionary Sugu's fork of AzooKey reads beside its own.
public enum JapaneseNames {
    /// Where the files are in the bundled data.
    public static let folder = "Japanese"

    public struct Name: Sendable, Hashable {
        public var text: String
        /// In hiragana.
        public var reading: String
        /// How often it was looked up, in the hours sampled.
        public var views: Int
        public var isPerson: Bool

        /// Lines of `word TAB reading TAB views TAB h` for a person or `-`,
        /// the reading empty for a word in kana that is read as it stands;
        /// others, and comments, are left out.
        public static func names(in table: String) -> [Name] {
            table.split(whereSeparator: \.isNewline).compactMap { line in
                let columns = line.split(separator: "\t", omittingEmptySubsequences: false)
                guard columns.count == 4, let views = Int(columns[2]) else { return nil }
                let text = String(columns[0]), reading = columns[1].isEmpty ? kana(of: text) : String(columns[1])
                return Name(text: text, reading: reading, views: views, isPerson: columns[3] == "h")
            }
        }

        /// In hiragana, without the marks nobody types: えまわとそん for
        /// エマ・ワトソン, こなん2 for コナン2.
        private static func kana(of text: String) -> String {
            WidthConversion.hiragana(text).filter { $0 == "ー" || ("ぁ"..."ゖ").contains($0) || ("0"..."9").contains($0) }
        }

        /// A natural log probability on the scale of AzooKey's dictionary,
        /// whose words are at about -10 to -17. Less for a short reading,
        /// which turns up in everyday text by chance: しばし is seldom 斯波氏.
        var value: Float {
            min(-10, -16.5 + 0.8 * log(Float(max(1, views)))) - 0.5 * Float(max(0, 5 - reading.count))
        }
    }

    /// Writes the dictionary for names whose kana AzooKey knows, and returns
    /// how many.
    @discardableResult
    public static func build(_ names: [Name], to directory: URL) throws -> Int {
        let characters = DicdataStore.defaultDictionaryURL.appendingPathComponent("louds/charID.chid", isDirectory: false)
        let known = Set(try String(contentsOf: characters, encoding: .utf8))
        var entries: [DicdataElement] = [], seen = Set<[String]>()
        for name in names.sorted(by: { ($0.reading, -$0.views, $0.text) < ($1.reading, -$1.views, $1.text) }) {
            let ruby = WidthConversion.katakana(name.reading)
            guard ruby.allSatisfy(known.contains), seen.insert([name.text, ruby]).inserted else { continue }
            entries.append(DicdataElement(word: name.text, ruby: ruby, cid: (name.isPerson ? CIDData.人名一般 : .固有名詞).cid, mid: MIDData.一般.mid, value: name.value))
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try DictionaryBuilder.exportDictionary(entries: entries, to: directory, baseName: DictionaryBuilder.supplementName, shardByFirstCharacter: false, charIDFileURL: characters)
        return entries.count
    }
}
