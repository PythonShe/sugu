import Foundation
@testable import SuguChinese
import SuguCore
import Testing

/// Every syllable's keys in each double-pinyin layout, against a table
/// recorded from the Rime schemas most users of these layouts learned on.
@Suite struct DoublePinyinTests {
    @Test(arguments: PinyinScheme.allCases.filter { $0 != .fullPinyin })
    func layoutsMatchTheSchemes(scheme: PinyinScheme) throws {
        let url = try #require(Bundle.module.url(forResource: "double-pinyin", withExtension: "tsv", subdirectory: "Fixtures"))
        let rows = try String(contentsOf: url, encoding: .utf8).split(whereSeparator: \.isNewline).map { $0.split(separator: "\t", omittingEmptySubsequences: false).map(String.init) }
        let column = try #require(rows.first?.firstIndex(of: "\(scheme)"))
        let layout = try #require(DoublePinyin.layout(of: scheme))
        #expect(rows.count == 416)
        for row in rows.dropFirst() {
            let syllable = row[0], expected = Set(row[column].split(separator: " ").map(String.init))
            // v for ü also where a scheme has it on u alone (jv).
            let keys = Set(layout.keys(for: syllable)).filter { expected.contains($0) || !("jqxy".contains($0.prefix(1)) && $0.hasSuffix("v")) }
            #expect(keys == expected, "\(scheme) \(syllable)")
        }
    }
}
