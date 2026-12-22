import Foundation
import os
import SuguChinese
import SuguCore
import SuguLearning
import SuguLM

/// Loads the Chinese engine and keeps it in step with the settings and the
/// user's words. What it reads is mapped into memory once; an
/// engine is made anew when the way Chinese is typed changes.
@MainActor
final class ChineseHost {
    /// How Chinese is typed, which an engine is made for.
    struct Configuration: Equatable {
        var keyboard: ChineseKeyboard
        var scheme: PinyinScheme
        var fuzzy: Set<FuzzyPinyin>
        /// Off after a crash loop: loading it is the likeliest to have
        /// caused that.
        var usesModel: Bool
    }

    private let locations: EngineHub.Locations
    private(set) var configuration: Configuration
    private(set) var engine: (any CompositionEngine)?
    private var converter: ChineseConverter?
    private(set) var resources: ChineseResources?
    /// Whether the model was asked for when `resources` were loaded.
    private var triedModel = false
    private var emoji: EmojiTable?
    private(set) var loading: Task<Void, Never>?
    /// The files are missing or damaged: Chinese does not convert.
    private(set) var error: (any Error)?
    /// When to try them again after that.
    private var retryAt = ContinuousClock.now
    private static let retryDelay = Duration.seconds(30)

    /// Converts text from Simplified to a script, and any text to
    /// Simplified.
    var convert: (String, ChineseScript) -> String = { text, _ in text }
    /// The user's words for a reading, for Zhuyin's candidate window.
    var learnedWords: ((String) -> [String])?
    /// Called when an engine has become ready, or could not.
    var onReady: (() -> Void)?

    private var script: ChineseScript
    var personal: PersonalNGrams? {
        didSet { converter?.personal = personal }
    }

    private let store: LearnedStore?
    private let wordBuilder = UserWordBuilder()
    /// Counts changes to the user's words, up to those the engine has.
    private var wordsVersion = 0
    private var wordsRead = 0
    /// The store's count of deleted words at the last change.
    private var removals = 0
    private var wordsUpdate: Task<Void, Never>?
    /// The wait for more changes, which an urgent one ends.
    private var wordsPause: Task<Void, Never>?
    private var isUrgent = false

    init(locations: EngineHub.Locations, configuration: Configuration, script: ChineseScript, store: LearnedStore?) {
        self.locations = locations
        self.configuration = configuration
        self.script = script
        self.store = store
    }

    // MARK: Engine

    /// Makes the engine in the background unless it is there or on its way,
    /// or failed a moment ago.
    func prepare() {
        guard engine == nil, loading == nil, error == nil || ContinuousClock.now >= retryAt else { return }
        load()
    }

    /// Loads what the settings ask for and makes the engine, as the settings
    /// are by then, once nothing is being composed.
    private func load() {
        loading = Task {
            let started = ContinuousClock.now
            do {
                repeat {
                    if !isLoaded { try await read(usingModel: configuration.usesModel) }
                    while let engine, !engine.state.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
                } while !isLoaded
                makeEngine()
                error = nil
                Log.engines.notice("Chinese ready in \(ContinuousClock.now - started, privacy: .public)")
            } catch {
                Log.engines.error("Chinese data did not load: \(String(describing: error), privacy: .public)")
                // An engine made before goes on with what it has.
                if engine == nil {
                    self.error = error
                    retryAt = ContinuousClock.now + Self.retryDelay
                }
            }
            loading = nil
            onReady?()
        }
    }

    /// Whether what the settings ask for is in memory.
    private var isLoaded: Bool { resources != nil && (triedModel || !configuration.usesModel) }

    private func read(usingModel: Bool) async throws {
        let folder = locations.chinese
        let (loaded, emoji) = try await Task.detached(priority: .userInitiated) {
            (try ChineseResources(directory: folder, usesModel: usingModel), try? EmojiTable(contentsOf: folder.appendingPathComponent(ChineseData.emojiFile)))
        }.value
        if usingModel, loaded.model == nil { Log.engines.error("The Chinese language model did not load") }
        resources = loaded
        triedModel = usingModel
        self.emoji = emoji
    }

    private func makeEngine() {
        guard let resources else { return }
        let converter = ChineseConverter(resources: resources, scheme: configuration.scheme, fuzzy: configuration.keyboard == .pinyin ? configuration.fuzzy : [])
        converter.personal = personal
        self.converter = converter
        switch configuration.keyboard {
        case .pinyin:
            let pinyin = PinyinEngine(converter: converter, scheme: configuration.scheme)
            pinyin.emoji = emoji
            pinyin.toSimplified = { [weak self] in self?.convert($0, .simplified) ?? $0 }
            engine = pinyin
        case .zhuyin:
            let zhuyin = ZhuyinEngine(converter: ChineseZhuyinConverter(converter: converter, resources: resources) { [weak self] in self?.convert($0, $1) ?? $0 })
            zhuyin.learnedWords = { [weak self] in self?.learnedWords?($0) ?? [] }
            engine = zhuyin
        }
        applyScript()
        updateUserWords(after: .zero)
    }

    /// Makes the engine anew when the settings ask for another, once no
    /// composition is in progress.
    func apply(_ configuration: Configuration) {
        guard configuration != self.configuration else { return }
        self.configuration = configuration
        // One on its way is made for these.
        guard let engine, loading == nil else { return }
        if isLoaded, engine.state.isEmpty { makeEngine() } else { load() }
    }

    func setScript(_ script: ChineseScript) {
        guard script != self.script else { return }
        self.script = script
        applyScript()
    }

    private func applyScript() {
        (engine as? ZhuyinEngine)?.setScript(script)
        let script = script
        (engine as? PinyinEngine)?.toScript = script == .simplified ? nil : { [weak self] in self?.convert($0, script) ?? $0 }
    }

    /// Tries files that failed to load again now.
    func retry() {
        retryAt = ContinuousClock.now
        prepare()
    }

    // MARK: The user's words

    /// Makes the store's words part of the dictionary after a change: at
    /// most once every `delay`, however fast changes come, but at once when
    /// a word was deleted.
    func updateUserWords(after delay: Duration) {
        guard let store else { return }
        wordsVersion += 1
        if delay == .zero || store.removals != removals {
            removals = store.removals
            isUrgent = true
            wordsPause?.cancel()
        }
        guard converter != nil, wordsUpdate == nil else { return }
        wordsUpdate = Task {
            while wordsRead != wordsVersion {
                if !isUrgent {
                    let pause = Task { _ = try? await Task.sleep(for: delay) }
                    wordsPause = pause
                    await pause.value
                }
                isUrgent = false
                await readUserWords(of: store)
            }
            wordsUpdate = nil
        }
    }

    private func readUserWords(of store: LearnedStore) async {
        let version = wordsVersion
        defer { wordsRead = version }
        guard let resources else { return }
        let lexicon = await wordBuilder.lexicon(of: store.unsortedWords, resources: resources, scheme: configuration.scheme)
        converter?.setUserWords(lexicon, isComposing: engine?.state.isEmpty == false)
    }

    /// Waits until the engine is ready and has the latest words (for tools
    /// and tests).
    func waitUntilReady() async {
        prepare()
        await loading?.value
        while let task = wordsUpdate {
            await task.value
            if wordsUpdate == task { break }
        }
    }

    // MARK: Readings

    /// The syllables of `text`, in Simplified, with their tones. A word can
    /// be added from another language before Chinese has loaded: the
    /// dictionary is then opened for this alone.
    func reading(of text: String) -> [(name: String, tone: Int)]? {
        let words = resources?.words ?? (try? WordLexicon(contentsOf: locations.chinese.appendingPathComponent(ChineseData.wordsFile)))
        return words?.reading(of: text)
    }
}

/// Turns the user's words into a lexicon off the main thread, one change
/// at a time.
private actor UserWordBuilder {
    private var reader: (scheme: PinyinScheme, reader: UserWordReader)?
    private static let mostWords = 20_000

    func lexicon(of learned: LearnedStore.UnsortedWords, resources: ChineseResources, scheme: PinyinScheme) -> WordLexicon? {
        var words = learned.filter { $0.mode == .chinese }
        guard !words.isEmpty else { return nil }
        // Only the most used, should there be more than are worth reading
        // again on every change.
        if words.count > Self.mostWords {
            let now = Date()
            words = words.map { ($0.score(at: now), $0) }.sorted { $0.0 > $1.0 }.prefix(Self.mostWords).map(\.1)
        }
        if reader?.scheme != scheme { reader = (scheme, UserWordReader(resources: resources, scheme: scheme)) }
        return reader?.reader.lexicon(of: words.map { UserWord(reading: $0.reading, text: $0.text, uses: $0.count, isAdded: $0.pinned || $0.kind == .user) })
    }
}
