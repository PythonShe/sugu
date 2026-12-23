import Foundation
import SuguAzooKey
import SuguChinese
import SuguCore
import SuguLM

/// Prints the candidates each reading produces, for quick checks from the
/// terminal.
@MainActor
enum Convert {
    static func chinese(data: URL, scheme: PinyinScheme, context: String, readings: [String]) throws {
        var started = Date()
        let engine = PinyinEngine(converter: ChineseConverter(resources: try ChineseResources(directory: data), scheme: scheme), scheme: scheme)
        print("loaded in \(milliseconds(since: started)) ms")
        for reading in readings {
            engine.setLeftContext(context)
            started = Date()
            engine.insert(reading)
            let conversion = milliseconds(since: started)
            // The start of a long reading is let go of, converted.
            let start = engine.takeOverflow()?.text ?? ""
            print("\(reading) [\(conversion) ms]: \(engine.state.candidates.prefix(9).map { start + $0.text }.joined(separator: " "))")
            engine.clear()
        }
    }

    /// With the language model and the names in `data`, as the app converts;
    /// without a folder, the converter's own dictionary alone.
    static func japanese(data: URL?, readings: [String]) throws {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("sugu-convert-ja")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        var started = Date()
        let engine = AzooKeyEngine(configuration: .init(workingDirectory: work, names: data?.appendingPathComponent(JapaneseNames.folder)))
        if let data { engine.languageModel = BlendedLanguageModel(base: try CharacterLanguageModel(contentsOf: data.appendingPathComponent("LM/ja.lm")), personal: nil) }
        print("loaded converter in \(milliseconds(since: started)) ms")
        for reading in readings {
            started = Date()
            engine.insert(reading)
            let typing = milliseconds(since: started)
            let predictions = engine.state.candidates.prefix(5).map(\.text).joined(separator: " ")
            started = Date()
            engine.convert()
            let conversion = milliseconds(since: started)
            let shown = engine.state.segments.map { $0.role == .focused ? "[\($0.text)]" : $0.text }.joined()
            let candidates = engine.state.candidates.prefix(6).map(\.text).joined(separator: " ")
            print("\(reading) → \(shown)  {\(candidates)}  typing \(typing) ms, convert \(conversion) ms; predictions: \(predictions)")
            engine.clear()
        }
    }

    private static func milliseconds(since date: Date) -> String {
        String(format: "%.1f", Date().timeIntervalSince(date) * 1000)
    }
}
