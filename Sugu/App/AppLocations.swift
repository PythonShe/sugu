import Foundation
import SuguEngines

/// Where Sugu keeps its files. Bundled data is read-only; everything Sugu
/// writes lives under Application Support.
struct AppLocations {
    let support: URL
    let bundledChinese: URL
    let bundledRime: URL
    let bundledLexicon: URL
    let bundledLanguageModels: URL

    static let current: AppLocations = {
        var base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        #if DEBUG
        // Development tools point Sugu at a scratch directory.
        if let override = ProcessInfo.processInfo.environment["SUGU_SUPPORT_BASE"] {
            base = URL(fileURLWithPath: override, isDirectory: true)
        }
        #endif
        let resources = Bundle.main.resourceURL ?? Bundle.main.bundleURL
        return AppLocations(
            support: base.appendingPathComponent("Sugu", isDirectory: true),
            bundledChinese: resources.appendingPathComponent("Chinese", isDirectory: true),
            bundledRime: resources.appendingPathComponent("Rime", isDirectory: true),
            bundledLexicon: resources.appendingPathComponent("Lexicon", isDirectory: true),
            bundledLanguageModels: resources.appendingPathComponent("LM", isDirectory: true)
        )
    }()

    var learnedStore: URL {
        support.appendingPathComponent("Learning", isDirectory: true).appendingPathComponent("learned.sqlite")
    }

    var engines: EngineHub.Locations {
        EngineHub.Locations(
            chinese: bundledChinese,
            rimeShared: bundledRime,
            rimeUser: support.appendingPathComponent("Rime", isDirectory: true),
            azooKey: support.appendingPathComponent("AzooKey", isDirectory: true),
            models: support.appendingPathComponent("Models", isDirectory: true),
            lexicon: bundledLexicon,
            languageModels: bundledLanguageModels
        )
    }
}
