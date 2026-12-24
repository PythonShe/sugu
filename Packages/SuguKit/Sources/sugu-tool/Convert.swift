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

    /// Lines of `context TAB keys`, `#` for a comment: each typed after its
    /// context, printed as `line TAB shown TAB candidates...`, the line
    /// counted from one with comments, for measuring.
    static func chinese(data: URL, scheme: PinyinScheme, cases: URL) throws {
        let engine = PinyinEngine(converter: ChineseConverter(resources: try ChineseResources(directory: data), scheme: scheme), scheme: scheme)
        try measure(cases) { context, keys in
            engine.setLeftContext(context)
            engine.insert(keys)
            let start = engine.takeOverflow()?.text ?? ""
            let candidates = engine.state.candidates.prefix(9).map { start + $0.text }
            engine.clear()
            return (candidates.first ?? "", candidates)
        }
    }

    static func japanese(data: URL?, cases: URL) throws {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("sugu-convert-ja")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let engine = AzooKeyEngine(configuration: .init(workingDirectory: work, names: data?.appendingPathComponent(JapaneseNames.folder)))
        if let data { engine.languageModel = BlendedLanguageModel(base: try CharacterLanguageModel(contentsOf: data.appendingPathComponent("LM/ja.lm")), personal: nil) }
        try measure(cases) { context, keys in
            engine.setLeftContext(context)
            engine.insert(keys)
            engine.convert()
            let shown = engine.state.segments.map(\.text).joined()
            let candidates = engine.state.candidates.prefix(9).map(\.text)
            engine.clear()
            return (shown, candidates)
        }
    }

    private static func measure(_ cases: URL, convert: (String, String) -> (shown: String, candidates: [String])) throws {
        var times: [Double] = []
        for (index, line) in try String(contentsOf: cases, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            let columns = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            let (context, keys) = columns.count > 1 ? (columns[0], columns[1]) : ("", columns[0])
            let started = Date()
            let (shown, candidates) = convert(context, keys)
            times.append(Date().timeIntervalSince(started) * 1000)
            print(([String(index + 1), shown] + candidates).joined(separator: "\t"))
        }
        times.sort()
        guard !times.isEmpty else { return }
        let at = { (share: Double) in String(format: "%.1f", times[min(times.count - 1, Int(Double(times.count) * share))]) }
        FileHandle.standardError.write(Data("\(times.count) cases, typing and converting each: p50 \(at(0.5)) ms, p99 \(at(0.99)) ms\n".utf8))
    }

    private static func milliseconds(since date: Date) -> String {
        String(format: "%.1f", Date().timeIntervalSince(date) * 1000)
    }
}
