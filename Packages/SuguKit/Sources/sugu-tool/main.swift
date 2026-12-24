import Foundation
import SuguAzooKey
import SuguCore

// sugu-tool: build-time and diagnostic commands. Never touches the
// installed input method or the user's input sources.
let arguments = Array(CommandLine.arguments.dropFirst())
let usage = """
usage: sugu-tool build-data --wanxiang <dir> --opencc <dir> --cldr <dir> --model <dir> [--names <tsv or tsv.xz>]... --out <dir>
       sugu-tool build-japanese-names --names <tsv or tsv.xz>... --out <dir>
       sugu-tool build-lm --corpus <file> --out <file> [--exclude <bench.tsv>]...
       sugu-tool measure-chinese --data <dir> --input <tsv> [--typing] [--fuzzy <pairs>] [--shard <n> --shards <n>] [--settings <beam,read,word weight>]
       sugu-tool build-loanwords --unidic <lex.csv> --cldr <dir> --wikidata <tsv> --out <dir> [--exclude-from-training <file>] [--min-trigram <n>]
       sugu-tool build-loanword-download --jmdict <xml> --wiktionary <jsonl> --unidic <lex.csv> --out <file>
       sugu-tool check-guesser --model <file> --pairs <tsv> [--show <n>]
       sugu-tool convert --data <dir> [--scheme <name>] [--context <text>] <keys>...
       sugu-tool convert --data <dir> [--scheme <name>] --cases <tsv of context TAB keys>
       sugu-tool convert --japanese [--data <dir>] <romaji>...
       sugu-tool convert --japanese [--data <dir>] --cases <tsv of context TAB romaji>
"""

func option(_ name: String) -> String? {
    guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
    return arguments[index + 1]
}

func files(_ name: String) -> [URL] {
    arguments.indices.filter { arguments[$0] == name && $0 + 1 < arguments.count }.map { URL(fileURLWithPath: arguments[$0 + 1]) }
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

do {
    switch arguments.first {
    case "build-data":
        guard let wanxiang = option("--wanxiang"), let openCC = option("--opencc"), let cldr = option("--cldr"), let model = option("--model"),
              let out = option("--out") else { fail(usage) }
        try BuildData.run(
            wanxiang: URL(fileURLWithPath: wanxiang),
            openCC: URL(fileURLWithPath: openCC),
            cldr: URL(fileURLWithPath: cldr),
            model: URL(fileURLWithPath: model),
            names: files("--names"),
            output: URL(fileURLWithPath: out)
        )
    case "build-japanese-names":
        guard let out = option("--out"), !files("--names").isEmpty else { fail(usage) }
        let names = try files("--names").flatMap { JapaneseNames.Name.names(in: try BuildData.list($0)) }
        let count = try JapaneseNames.build(names, to: URL(fileURLWithPath: out))
        print("\(count) Japanese names")
    case "build-lm":
        guard let corpus = option("--corpus"), let out = option("--out") else { fail(usage) }
        try BuildLanguageModel.run(corpus: URL(fileURLWithPath: corpus), output: URL(fileURLWithPath: out), excluding: files("--exclude"))
    case "measure-chinese":
        guard let data = option("--data"), let input = option("--input") else { fail(usage) }
        let settings = option("--settings").map { text -> MeasureChinese.Settings in
            let values = text.split(separator: ",", omittingEmptySubsequences: false)
            guard values.count == 3, let beam = Int(values[0]), beam > 0, let read = Int(values[1]), read > 0, let weight = Float(values[2]), weight.isFinite else { fail(usage) }
            return (beam, read, weight)
        }
        let shard = Int(option("--shard") ?? "0"), shards = Int(option("--shards") ?? "1")
        guard let shard, let shards, (0..<max(shards, 0)).contains(shard) else { fail(usage) }
        try MeasureChinese.run(data: URL(fileURLWithPath: data), input: URL(fileURLWithPath: input), typing: arguments.contains("--typing"),
                               shard: shard, shards: shards,
                               fuzzy: Set((option("--fuzzy") ?? "").split(separator: ",").compactMap { FuzzyPinyin(rawValue: String($0)) }), settings: settings)
    case "build-loanwords":
        guard let uniDic = option("--unidic"), let cldr = option("--cldr"), let wikidata = option("--wikidata"), let out = option("--out") else { fail(usage) }
        try await BuildLoanwords.run(
            uniDic: URL(fileURLWithPath: uniDic),
            cldr: URL(fileURLWithPath: cldr),
            wikidata: URL(fileURLWithPath: wikidata),
            output: URL(fileURLWithPath: out),
            excludingFromTraining: option("--exclude-from-training").map { URL(fileURLWithPath: $0) },
            minimumTrigram: option("--min-trigram").flatMap(Int.init) ?? 2
        )
    case "build-loanword-download":
        guard let jmdict = option("--jmdict"), let wiktionary = option("--wiktionary"), let uniDic = option("--unidic"), let out = option("--out") else { fail(usage) }
        try BuildLoanwords.buildDownload(jmdict: URL(fileURLWithPath: jmdict), wiktionary: URL(fileURLWithPath: wiktionary), uniDic: URL(fileURLWithPath: uniDic), output: URL(fileURLWithPath: out))
    case "check-guesser":
        guard let model = option("--model"), let pairs = option("--pairs") else { fail(usage) }
        try BuildLoanwords.checkGuesser(model: URL(fileURLWithPath: model), pairs: URL(fileURLWithPath: pairs), showing: option("--show").flatMap(Int.init) ?? 0, beam: option("--beam").flatMap(Int.init) ?? KatakanaGuesser.defaultBeam)
    case "convert":
        let options = ["--data", "--scheme", "--context", "--cases"]
        let readings = arguments.indices.dropFirst().filter { !arguments[$0].hasPrefix("--") && !options.contains(arguments[$0 - 1]) }.map { arguments[$0] }
        let cases = option("--cases").map { URL(fileURLWithPath: $0) }
        if arguments.contains("--japanese") {
            let data = option("--data").map { URL(fileURLWithPath: $0) }
            if let cases { try Convert.japanese(data: data, cases: cases) } else { try Convert.japanese(data: data, readings: readings) }
        } else {
            guard let data = option("--data").map({ URL(fileURLWithPath: $0) }) else { fail(usage) }
            let scheme = option("--scheme").flatMap(PinyinScheme.init(rawValue:)) ?? .fullPinyin
            if let cases { try Convert.chinese(data: data, scheme: scheme, cases: cases) } else { try Convert.chinese(data: data, scheme: scheme, context: option("--context") ?? "", readings: readings) }
        }
    default:
        fail(usage)
    }
} catch {
    fail("error: \(error)")
}
