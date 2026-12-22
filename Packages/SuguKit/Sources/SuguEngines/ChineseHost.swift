import Foundation
import os
import SuguChinese
import SuguCore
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
        /// Off after a crash loop, as the likeliest to have caused it.
        var usesModel: Bool
    }

    private let locations: EngineHub.Locations
    private(set) var configuration: Configuration
    private(set) var engine: (any CompositionEngine)?
    private var converter: ChineseConverter?
    private var resources: ChineseResources?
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

    private var wordBuilder = UserWordBuilder()
    private var userWords: [UserWord] = []
    private var wordsUpdate: Task<Void, Never>?

    init(locations: EngineHub.Locations, configuration: Configuration, script: ChineseScript) {
        self.locations = locations
        self.configuration = configuration
        self.script = script
    }

    // MARK: Engine

    /// Makes the engine in the background unless it is there or on its way,
    /// or failed a moment ago.
    func prepare() {
        guard engine == nil, loading == nil, error == nil || ContinuousClock.now >= retryAt else { return }
        loading = Task {
            let started = ContinuousClock.now
            do {
                let resources: ChineseResources
                if let loaded = self.resources {
                    resources = loaded
                } else {
                    let locations = locations
                    let (loaded, emoji) = try await Task.detached(priority: .userInitiated) {
                        (try ChineseResources(directory: locations.chinese), try? EmojiTable(contentsOf: locations.chinese.appendingPathComponent(ChineseData.emojiFile)))
                    }.value
                    if loaded.model == nil { Log.engines.error("The Chinese language model did not load") }
                    resources = loaded
                    self.resources = loaded
                    self.emoji = emoji
                }
                makeEngine(with: resources)
                error = nil
                Log.engines.notice("Chinese ready in \(ContinuousClock.now - started, privacy: .public)")
            } catch {
                Log.engines.error("Chinese data did not load: \(String(describing: error), privacy: .public)")
                self.error = error
                retryAt = ContinuousClock.now + Self.retryDelay
            }
            loading = nil
            onReady?()
        }
    }

    private func makeEngine(with resources: ChineseResources) {
        let used = configuration.usesModel ? resources : ChineseResources(words: resources.words, model: nil)
        let converter = ChineseConverter(resources: used, scheme: configuration.scheme, fuzzy: configuration.keyboard == .pinyin ? configuration.fuzzy : [])
        converter.personal = personal
        self.converter = converter
        switch configuration.keyboard {
        case .pinyin:
            let pinyin = PinyinEngine(converter: converter, scheme: configuration.scheme)
            pinyin.emoji = emoji
            pinyin.toSimplified = { [weak self] in self?.convert($0, .simplified) ?? $0 }
            engine = pinyin
        case .zhuyin:
            let zhuyin = ZhuyinEngine(converter: ChineseZhuyinConverter(converter: converter, resources: used) { [weak self] in self?.convert($0, $1) ?? $0 })
            zhuyin.learnedWords = { [weak self] in self?.learnedWords?($0) ?? [] }
            engine = zhuyin
        }
        applyScript()
        setUserWords(userWords, after: .zero)
    }

    /// Makes the engine anew when the settings ask for another, once no
    /// composition is in progress.
    func apply(_ configuration: Configuration) {
        guard configuration != self.configuration else { return }
        self.configuration = configuration
        guard engine != nil || loading != nil else { return }
        whenIdle { host in
            guard let resources = host.resources else { return }
            host.makeEngine(with: resources)
        }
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

    /// Runs `body` as soon as nothing is being composed.
    private func whenIdle(_ body: @escaping (ChineseHost) -> Void) {
        if engine?.state.isEmpty ?? true { return body(self) }
        Task { [weak self] in
            while let engine = self?.engine, !engine.state.isEmpty { try? await Task.sleep(for: .milliseconds(250)) }
            if let self { body(self) }
        }
    }

    // MARK: The user's words

    /// Makes `words` part of the dictionary, once changes to them have
    /// settled.
    func setUserWords(_ words: [UserWord], after delay: Duration) {
        userWords = words
        guard let resources else { return }
        wordsUpdate?.cancel()
        let scheme = configuration.scheme
        wordsUpdate = Task { [weak self, wordBuilder] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            let lexicon = await wordBuilder.lexicon(of: words, resources: resources, scheme: scheme)
            // Between compositions: its candidates are the old words'.
            while let engine = self?.engine, !engine.state.isEmpty, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
            guard !Task.isCancelled, let self else { return }
            converter?.setUserWords(lexicon)
            wordsUpdate = nil
        }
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

    /// The syllables of `text`, in Simplified, with their tones.
    func reading(of text: String) -> [(name: String, tone: Int)]? { resources?.words.reading(of: text) }
}

/// Turns the user's words into a lexicon off the main thread, one change
/// at a time.
private actor UserWordBuilder {
    private var reader: (scheme: PinyinScheme, reader: UserWordReader)?

    func lexicon(of words: [UserWord], resources: ChineseResources, scheme: PinyinScheme) -> WordLexicon? {
        guard !words.isEmpty, !Task.isCancelled else { return nil }
        if reader?.scheme != scheme { reader = (scheme, UserWordReader(resources: resources, scheme: scheme)) }
        return reader?.reader.lexicon(of: words)
    }
}
