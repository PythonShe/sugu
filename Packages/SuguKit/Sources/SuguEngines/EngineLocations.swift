import Foundation
import SuguCore
import SuguRime

extension EngineHub {
    /// Where the engines' data lives: bundled, per user, and downloaded.
    public struct Locations: Sendable {
        /// Bundled librime data (read-only).
        public var rimeShared: URL
        /// Per-user librime data: generated schema, grammar model, staging.
        public var rimeUser: URL
        /// Bundled data of Sugu's Chinese engine (`ChineseData`).
        public var chinese: URL
        /// AzooKey's working directory.
        public var azooKey: URL
        /// Downloaded Zenzai models; the grammar model goes with librime's
        /// user data.
        public var models: URL
        /// Bundled word lists (`Lexicon`), for the pinyin syllables.
        public var lexicon: URL
        /// Bundled character language models (`LM`, ADR 0005).
        public var languageModels: URL?

        public init(chinese: URL, rimeShared: URL, rimeUser: URL, azooKey: URL, models: URL, lexicon: URL, languageModels: URL? = nil) {
            self.chinese = chinese
            self.rimeShared = rimeShared
            self.rimeUser = rimeUser
            self.azooKey = azooKey
            self.models = models
            self.lexicon = lexicon
            self.languageModels = languageModels
        }

        /// OpenCC's tables, which both Chinese engines convert scripts with.
        var openCC: URL { rimeShared.appendingPathComponent("opencc") }
        /// The words that offer an emoji.
        var emoji: URL { openCC.appendingPathComponent(EmojiNames.table) }

        public func languageModel(_ mode: InputMode) -> URL? {
            languageModels?.appendingPathComponent("\(mode == .japanese ? "ja" : "zh").lm")
        }

        /// The grammar model, when downloaded. octagram reads it from the
        /// librime user directory and keeps a model it loaded until Sugu
        /// quits, so each download has a name of its own.
        public var grammarModel: URL? {
            grammarModels.first
        }

        /// Every grammar model file, one unless an update was interrupted.
        var grammarModels: [URL] {
            let files = (try? FileManager.default.contentsOfDirectory(at: rimeUser, includingPropertiesForKeys: nil)) ?? []
            return files.filter { $0.pathExtension == "gram" && $0.lastPathComponent.hasPrefix(RimeSchema.grammarLanguage) }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
        }

        /// Where a grammar model named `name` goes.
        public func grammarModel(named name: String) -> URL {
            rimeUser.appendingPathComponent("\(name).gram")
        }

        public var zenzaiModel: URL {
            models.appendingPathComponent("zenzai.gguf")
        }

        /// The downloaded dictionary of foreign words (JMdict and Wiktionary).
        public var loanwordDictionary: URL {
            models.appendingPathComponent("loanwords-extended.bin")
        }

        /// The generated rime-ice manifest; its presence marks rime-ice as
        /// installed.
        public var rimeIceManifest: URL {
            rimeUser.appendingPathComponent("\(RimeSchema.rimeIceDictionaryName).dict.yaml")
        }

        public var rimeIceTables: URL {
            rimeUser.appendingPathComponent(RimeSchema.rimeIceFolder, isDirectory: true)
        }

        public var hasGrammarModel: Bool { grammarModel != nil }
        public var hasZenzaiModel: Bool { FileManager.default.fileExists(atPath: zenzaiModel.path) }
        public var hasLoanwordDictionary: Bool { FileManager.default.fileExists(atPath: loanwordDictionary.path) }
        public var hasRimeIce: Bool { FileManager.default.fileExists(atPath: rimeIceManifest.path) }
    }
}
