import SuguCore

extension InputSession {
    // MARK: Document context

    /// The one gate for reading the field: never in secure input or in apps
    /// excluded from learning and context.
    var canReadField: Bool {
        !isSecureInput && preferences.readsContext(in: client?.bundleIdentifier)
    }

    /// Whether Sugu may replace text it committed. Terminals report their
    /// screen as the field but cannot take back what reached the shell.
    var canEditCommitted: Bool {
        canReadField && !Preferences.terminalApps.contains(client?.bundleIdentifier ?? "")
    }

    static let contextLimit = 200
    static let vocabularyLimit = 1_000

    /// The text before the caret. What Sugu typed there itself is known to
    /// be there, so it stands in for a field that does not tell its text
    /// and completes one that reports it late.
    func readContext() -> String {
        guard preferences.leftContextRanking, canReadField else { return "" }
        let read = client?.textBeforeCaret(limit: Self.contextLimit) ?? ""
        if read.hasSuffix(typedBefore) { return read }
        for count in stride(from: typedBefore.count - 1, to: 0, by: -1) where read.hasSuffix(typedBefore.prefix(count)) {
            return read + typedBefore.dropFirst(count)
        }
        return typedBefore
    }

    /// Text on both sides of the caret, read once per focus as the first
    /// composition begins: not on focus, and not on every keystroke.
    func readVocabulary() -> String {
        guard preferences.leftContextRanking, preferences.documentVocabulary, canReadField, let client else { return "" }
        let before = client.textBeforeCaret(limit: Self.vocabularyLimit) ?? ""
        let after = client.textAfterCaret(limit: Self.vocabularyLimit) ?? ""
        return before + "\n" + after
    }

    func lastCharacterBeforeCaret() -> Character? {
        canReadField ? client?.textBeforeCaret(limit: 1)?.last : nil
    }
}
