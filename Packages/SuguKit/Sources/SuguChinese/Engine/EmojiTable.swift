import Foundation

/// Emoji and symbols by the words that name them, from the table
/// `EmojiNames` writes.
public struct EmojiTable: Sendable {
    private let emoji: [String: [String]]

    public init(contentsOf url: URL) throws {
        self.init(table: try String(contentsOf: url, encoding: .utf8))
    }

    init(table: String) {
        var emoji: [String: [String]] = [:]
        for line in table.split(whereSeparator: \.isNewline) {
            let columns = line.split(separator: "\t")
            guard columns.count == 2 else { continue }
            emoji[String(columns[0])] = columns[1].split(separator: " ").map(String.init)
        }
        self.emoji = emoji
    }

    func emoji(for word: String) -> [String] { emoji[word] ?? [] }
}
