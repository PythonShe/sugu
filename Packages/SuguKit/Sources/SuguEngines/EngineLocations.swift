import Foundation
import SuguChinese
import SuguCore

extension EngineHub {
    /// Where the engines' data lives: bundled, per user, and downloaded.
    public struct Locations: Sendable {
        /// Bundled data of the Chinese engine (`ChineseData`).
        public var chinese: URL
        /// AzooKey's working directory.
        public var azooKey: URL
        /// Downloaded models and dictionaries.
        public var models: URL
        /// Bundled word lists (`Lexicon`), for the pinyin syllables.
        public var lexicon: URL
        /// Bundled character language models (`LM`, ADR 0005).
        public var languageModels: URL?
        /// Bundled names and titles for Japanese (`JapaneseNames`).
        public var japaneseNames: URL?

        public init(chinese: URL, azooKey: URL, models: URL, lexicon: URL, languageModels: URL? = nil, japaneseNames: URL? = nil) {
            self.chinese = chinese
            self.azooKey = azooKey
            self.models = models
            self.lexicon = lexicon
            self.languageModels = languageModels
            self.japaneseNames = japaneseNames
        }

        var scripts: URL { chinese.appendingPathComponent(ChineseData.scriptsFile) }
        var japaneseLanguageModel: URL? { languageModels?.appendingPathComponent("ja.lm") }

        public var zenzaiModel: URL {
            models.appendingPathComponent("zenzai.gguf")
        }

        /// The downloaded dictionary of foreign words (JMdict and Wiktionary).
        public var loanwordDictionary: URL {
            models.appendingPathComponent("loanwords-extended.bin")
        }

        public var hasZenzaiModel: Bool { FileManager.default.fileExists(atPath: zenzaiModel.path) }
        public var hasLoanwordDictionary: Bool { FileManager.default.fileExists(atPath: loanwordDictionary.path) }
    }
}
