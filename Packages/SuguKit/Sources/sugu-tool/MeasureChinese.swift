import Foundation
import SuguChinese
import SuguCore

/// Converts lines of `id TAB context TAB keys`, for measuring accuracy.
@MainActor
enum MeasureChinese {
    typealias Settings = (beam: Int, read: Int, wordWeight: Float)

    struct UnreadableLine: Error { var number: Int }

    static func run(data: URL, input: URL, typing: Bool, shard: Int, shards: Int, fuzzy: Set<FuzzyPinyin>, settings: Settings?) throws {
        let resources = try ChineseResources(directory: data)
        let converter = ChineseConverter(resources: resources, fuzzy: fuzzy)
        if let settings { converter.set(beam: settings.beam, read: settings.read, wordWeight: settings.wordWeight) }
        let clock = ContinuousClock()
        var keyTimes: [Double] = []
        let lines = try String(contentsOf: input, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false)
        for (index, line) in lines.enumerated() where index % shards == shard && !line.isEmpty {
            let columns = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard columns.count >= 3, !columns[2].isEmpty else { throw UnreadableLine(number: index + 1) }
            let contextTime = clock.measure { converter.setContext(columns[1]) }
            let before = converter.charactersRead
            var results: [ChineseConverter.Conversion] = []
            for length in typing ? Array(1...columns[2].count) : [columns[2].count] {
                let time = clock.measure { results = converter.convert(String(columns[2].prefix(length))) }
                keyTimes.append(time / .milliseconds(1))
            }
            let fields = results.map { "\($0.text)\t\($0.reading)\t\(-$0.cost)" }
            print(([columns[0], "\(contextTime / .milliseconds(1))", "0", "0", "\(converter.charactersRead - before)", "0"] + fields).joined(separator: "\t"))
        }
        guard !keyTimes.isEmpty else { return }
        keyTimes.sort()
        FileHandle.standardError.write(Data(String(format: "%d keys, p50 %.2f p95 %.2f p99 %.2f max %.2f ms\n", keyTimes.count, keyTimes[keyTimes.count / 2],
                                                   keyTimes[keyTimes.count * 95 / 100], keyTimes[keyTimes.count * 99 / 100], keyTimes.last ?? 0).utf8))
    }
}
