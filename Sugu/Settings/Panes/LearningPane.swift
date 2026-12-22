import AppKit
import SuguCore
import SuguInput
import SuguLearning

final class LearningPane: SettingsPane, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    private let wordsEditor = TableEditor(height: 200)
    private let appsEditor = TableEditor(height: 96)
    private let search = NSSearchField()
    /// Whether the list has every word stored, or only those the user had
    /// a hand in (`LearnedWord.isUsersChoice`).
    private var showsEverything = false
    private var words: [LearnedWord] = []
    private var noLearnApps: [String] = []
    private let dates = RelativeDateTimeFormatter()

    override func build() {
        let model = model
        form.checkbox(String(localized: "Learn from typing"), spansPane: true,
                      get: { model.preferences.learningEnabled }, set: { model.preferences.learningEnabled = $0 })
        let phrases = form.checkbox(String(localized: "Learn phrases"), spansPane: true,
                                    get: { model.preferences.learnsPhrases }, set: { model.preferences.learnsPhrases = $0 })
        form.onRefresh { phrases.isEnabled = model.preferences.learningEnabled }
        form.popUp(String(localized: "Forget unused words:"), options: [
            (String(localized: "After 30 Days"), 30),
            (String(localized: "After 90 Days"), 90),
            (String(localized: "After 180 Days"), 180),
            (String(localized: "After a Year"), 365),
            (String(localized: "Never"), 0),
        ], get: { model.preferences.learnedWordExpiryDays }, set: { [weak self] days in
            // A shorter time deletes words at once: ask first.
            guard let self, model.wordsExpiring(olderThan: days) > 0 else {
                model.preferences.learnedWordExpiryDays = days
                return
            }
            form.refresh()
            confirm(String(localized: "Delete learned words not used in the last \(days) days?"), action: String(localized: "Delete"), destructive: true) {
                model.preferences.learnedWordExpiryDays = days
            }
        })

        form.gap()
        search.placeholderString = String(localized: "Search")
        search.delegate = self
        search.setAccessibilityLabel(String(localized: "Search"))
        let filter = NSPopUpButton(frame: .zero, pullsDown: false)
        filter.addItems(withTitles: [String(localized: "New Words and Choices"), String(localized: "Everything")])
        filter.setContentHuggingPriority(.required, for: .horizontal)
        form.bind(filter) { [weak self] control in
            self?.showsEverything = (control as? NSPopUpButton)?.indexOfSelectedItem == 1
            self?.reloadWords()
        }

        let table = wordsEditor.table
        // Seven columns fit only with less space between them.
        table.intercellSpacing.width = 6
        wordsEditor.addColumn("text", title: String(localized: "Word"), width: 78, sortKey: "text")
        wordsEditor.addColumn("chosenOver", title: String(localized: "Chosen Over"), width: 80, sortKey: "chosenOver")
        wordsEditor.addColumn("reading", title: String(localized: "Reading"), width: 66, sortKey: "reading")
        wordsEditor.addColumn("mode", title: String(localized: "Mode"), width: 69, sortKey: "mode")
        wordsEditor.addColumn("count", title: String(localized: "Uses"), width: 32, sortKey: "count")
        wordsEditor.addColumn("lastUsed", title: String(localized: "Last Used"), width: 86, sortKey: "lastUsed")
        wordsEditor.addColumn("pinned", title: String(localized: "Pinned"), width: 39, sortKey: "pinned")
        table.sortDescriptors = [NSSortDescriptor(key: "lastUsed", ascending: false)]
        table.dataSource = self
        table.delegate = self
        wordsEditor.onAdd = { [weak self] in self?.addWord() }
        wordsEditor.onRemove = { [weak self] in self?.deleteSelectedWords() }
        form.table(String(localized: "Words:"), wordsEditor, accessory: NSStackView(views: [filter, search]))

        let forget = form.makeButton(String(localized: "Forget Last Hour…")) { [weak self] in
            self?.confirm(String(localized: "Forget what was learned in the last hour?"), action: String(localized: "Forget"), destructive: true) {
                model.forgetLastHour()
            }
        }
        let deleteAll = form.makeButton(String(localized: "Delete All…")) { [weak self] in
            self?.confirm(String(localized: "Delete all learned and added words, and learned phrases?"), action: String(localized: "Delete All"), destructive: true) {
                model.deleteAllWords()
            }
        }
        form.fullWidth(NSStackView(views: [forget, deleteAll]))

        form.gap()
        appsEditor.addColumn("app", title: String(localized: "App"), width: 500)
        appsEditor.table.headerView = nil
        appsEditor.table.dataSource = self
        appsEditor.table.delegate = self
        appsEditor.onAdd = { [weak self] in
            AppInfo.choose(in: self?.view.window) { bundleIDs in
                for bundleID in bundleIDs where !model.preferences.noLearnApps.contains(bundleID) {
                    model.preferences.noLearnApps.append(bundleID)
                }
            }
        }
        appsEditor.onRemove = { [weak self] in
            guard let self else { return }
            let selected = appsEditor.table.selectedRowIndexes.compactMap { self.noLearnApps.indices.contains($0) ? self.noLearnApps[$0] : nil }
            model.preferences.noLearnApps.removeAll { selected.contains($0) }
        }
        form.table(String(localized: "Never learn in:"), appsEditor)

        if !model.hasStore {
            wordsEditor.setEnabled(false)
            filter.isEnabled = false
            search.isEnabled = false
            forget.isEnabled = false
            deleteAll.isEnabled = false
        }
        reloadWords()
        reloadApps()
    }

    override func modelDidChange(_ change: SettingsModel.Change) {
        switch change {
        case .words: reloadWords()
        case .preferences where model.preferences.noLearnApps != noLearnApps: reloadApps()
        default: break
        }
    }

    // MARK: Words

    private func reloadWords() {
        let query = search.stringValue.trimmingCharacters(in: .whitespaces)
        let listed = showsEverything ? model.words : model.words.filter(\.isUsersChoice)
        var visible = query.isEmpty ? listed : listed.filter {
            $0.shown.localizedCaseInsensitiveContains(query) || $0.text.localizedCaseInsensitiveContains(query) || $0.reading.localizedCaseInsensitiveContains(query) || $0.shownReading.contains(query)
        }
        if let sort = wordsEditor.table.sortDescriptors.first, let key = sort.key {
            func less(_ lhs: LearnedWord, _ rhs: LearnedWord) -> Bool {
                switch key {
                case "text": lhs.shown.localizedStandardCompare(rhs.shown) == .orderedAscending
                case "chosenOver": (lhs.chosenOver ?? "").localizedStandardCompare(rhs.chosenOver ?? "") == .orderedAscending
                case "reading": lhs.reading < rhs.reading
                case "mode": lhs.mode.rawValue < rhs.mode.rawValue
                case "count": lhs.count < rhs.count
                case "pinned": !lhs.pinned && rhs.pinned
                default: lhs.lastUsed < rhs.lastUsed
                }
            }
            visible.sort { sort.ascending ? less($0, $1) : less($1, $0) }
        }
        let selected = Set(wordsEditor.table.selectedRowIndexes.compactMap { words.indices.contains($0) ? words[$0].id : nil })
        words = visible
        wordsEditor.table.reloadData()
        wordsEditor.table.selectRowIndexes(IndexSet(words.indices.filter { selected.contains(words[$0].id) }), byExtendingSelection: false)
        updateButtons()
    }

    func controlTextDidChange(_ notification: Notification) {
        reloadWords()
    }

    private func deleteSelectedWords() {
        let ids = wordsEditor.table.selectedRowIndexes.compactMap { words.indices.contains($0) ? words[$0].id : nil }
        model.delete(Set(ids))
    }

    private func addWord() {
        guard let window = view.window else { return }
        let sheet = AddWordSheet(model: model)
        window.beginSheet(sheet.window)
    }

    // MARK: No-learn apps

    private func reloadApps() {
        noLearnApps = model.preferences.noLearnApps
        appsEditor.table.reloadData()
        updateButtons()
    }

    private func updateButtons() {
        wordsEditor.setRemoveEnabled(!wordsEditor.table.selectedRowIndexes.isEmpty)
        appsEditor.setRemoveEnabled(!appsEditor.table.selectedRowIndexes.isEmpty)
    }

    // MARK: Tables

    func numberOfRows(in tableView: NSTableView) -> Int {
        tableView === wordsEditor.table ? words.count : noLearnApps.count
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        updateButtons()
    }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        reloadWords()
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard tableView === wordsEditor.table else {
            return AppInfo.cell(for: noLearnApps[row], in: tableView)
        }
        let word = words[row]
        switch tableColumn?.identifier.rawValue {
        case "text": return textCell(word.shown, in: tableView)
        case "chosenOver": return textCell(word.chosenOver ?? "", in: tableView, secondary: true)
        case "reading": return textCell(word.shownReading, in: tableView, secondary: true)
        case "mode": return textCell(word.mode.localizedName, in: tableView, secondary: true)
        case "count": return textCell(word.count.formatted(), in: tableView, secondary: true)
        case "lastUsed": return textCell(dates.localizedString(for: word.lastUsed, relativeTo: Date()), in: tableView, secondary: true)
        case "pinned":
            let box = NSButton(checkboxWithTitle: "", target: nil, action: nil)
            box.state = word.pinned ? .on : .off
            box.setAccessibilityLabel(String(localized: "Pinned"))
            form.bind(box) { [weak self] control in
                self?.model.setPinned((control as? NSButton)?.state == .on, for: word)
            }
            return box
        default: return nil
        }
    }
}

/// Sheet for adding a word by hand, perhaps filled from a selection.
@MainActor
final class AddWordSheet: NSObject {
    let window: NSWindow
    private let model: SettingsModel
    private let form = SettingsForm()
    private var mode = InputMode.chinese
    private var reading = ""
    private var text = ""
    private var addButton: NSButton!

    init(model: SettingsModel, draft: WordDraft? = nil) {
        self.model = model
        if let draft {
            mode = draft.mode == .japanese ? .japanese : .chinese
            reading = draft.reading
            text = draft.text
        }
        window = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        super.init()
        form.segmented(String(localized: "Language:"), options: [
            (String(localized: "Chinese"), InputMode.chinese),
            (String(localized: "Japanese"), InputMode.japanese),
        ], get: { [unowned self] in mode }, set: { [unowned self] in mode = $0 })
        let readingField = form.textField(String(localized: "Reading:"), get: { [unowned self] in reading }, set: { [unowned self] in reading = $0; validate() })
        let textField = form.textField(String(localized: "Word:"), get: { [unowned self] in text }, set: { [unowned self] in text = $0; validate() })
        readingField.delegate = self
        textField.delegate = self

        let cancel = form.makeButton(String(localized: "Cancel")) { [unowned self] in close() }
        cancel.keyEquivalent = "\u{1b}"
        addButton = form.makeButton(String(localized: "Add")) { [unowned self] in add() }
        addButton.keyEquivalent = "\r"
        validate()
        let buttons = NSStackView(views: [cancel, addButton])
        buttons.translatesAutoresizingMaskIntoConstraints = false

        let content = NSView()
        content.addSubview(form.grid)
        content.addSubview(buttons)
        NSLayoutConstraint.activate([
            form.grid.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
            form.grid.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            form.grid.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            buttons.topAnchor.constraint(equalTo: form.grid.bottomAnchor, constant: 20),
            buttons.leadingAnchor.constraint(greaterThanOrEqualTo: content.leadingAnchor, constant: 20),
            buttons.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            buttons.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),
        ])
        window.contentView = content
        // The field still to fill, the reading when unsure.
        window.initialFirstResponder = reading.isEmpty || text.isEmpty ? readingField : textField
        objc_setAssociatedObject(window, &AddWordSheet.key, self, .OBJC_ASSOCIATION_RETAIN)
    }

    private nonisolated(unsafe) static var key = 0

    private func trimmed(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func validate() {
        addButton.isEnabled = !trimmed(reading).isEmpty && !trimmed(text).isEmpty
    }

    /// Adds the word and closes, or says it could not be added and stays
    /// open for a correction.
    private func add() {
        guard model.addWord(reading: trimmed(reading), text: trimmed(text), mode: mode) else {
            let alert = NSAlert()
            alert.messageText = String(localized: "The word could not be added.")
            alert.alertStyle = .warning
            alert.beginSheetModal(for: window)
            return
        }
        close()
    }

    private func close() {
        window.sheetParent?.endSheet(window)
        // The window kept the sheet alive while it showed.
        objc_setAssociatedObject(window, &Self.key, nil, .OBJC_ASSOCIATION_RETAIN)
    }
}

extension AddWordSheet: NSTextFieldDelegate {
    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSTextField else { return }
        // Text fields send their action only on Return; track every edit.
        field.sendAction(field.action, to: field.target)
    }
}

extension LearnedWord {
    /// The reading as typed; a Zhuyin word's in Bopomofo, not its codes.
    var shownReading: String {
        guard mode == .chinese, let syllables = Zhuyin.syllables(ofCodes: reading) else { return reading }
        return syllables.map(\.text).joined(separator: " ")
    }
}
