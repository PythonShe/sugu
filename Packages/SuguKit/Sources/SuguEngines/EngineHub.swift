import Foundation
import os
import SuguAzooKey
import SuguChinese
import SuguCore
import SuguInput
import SuguLearning
import SuguLM

/// Owns the language engines for the process and keeps them in step with
/// preferences. Each engine is created when its mode is entered or a field
/// gains focus, ahead of the first key.
@MainActor
public final class EngineHub: EngineSource {
    public let locations: Locations
    public let version: String
    private let store: LearnedStore?
    private var preferences: Preferences
    private let chinese: ChineseHost
    private var japanese: AzooKeyEngine?
    /// The Zenzai model the Japanese converter has loaded, once it has.
    /// Until then Japanese converts without it.
    private var zenzaiLoaded: URL?
    private var zenzaiLoading: Task<Void, Never>?
    /// Counts model installs and removals, so a load that began before one
    /// is not adopted.
    private var zenzaiGeneration = 0
    /// Reads AzooKey's dictionary into memory once the Japanese engine is made.
    private var japaneseDictionaryLoading: Task<Void, Never>?
    private var userWordsRefresh: Task<Void, Never>?
    /// How long learned-word changes settle before Chinese reads them, so a
    /// burst of commits is read once.
    private let chineseWordsDelay: Duration
    /// Called when Chinese has begun or ceased to fail (`isFailing`).
    public var onChineseStatusChange: (() -> Void)?
    private var chineseFailed = false
    public var onEngineReady: ((InputMode) -> Void)?
    /// After a crash loop (`recoverFromCrashLoop`): Chinese without its
    /// language model and Japanese without Zenzai, until the run has lasted
    /// `recoveryLength`.
    public private(set) var isRecovering = false
    static let recoveryLength = Duration.seconds(120)
    private var chineseScript: ChineseScript
    private var scripts: ScriptConverter?

    public init(locations: Locations, preferences: Preferences, store: LearnedStore?, version: String, chineseWordsDelay: Duration = .seconds(2)) {
        self.locations = locations
        self.preferences = preferences
        self.store = store
        self.version = version
        self.chineseWordsDelay = chineseWordsDelay
        self.chineseScript = preferences.chineseScript
        self.chinese = ChineseHost(locations: locations, configuration: Self.chineseConfiguration(preferences, isRecovering: false), script: preferences.chineseScript)
        // Chinese words and n-grams are stored in Simplified, the script
        // of the engine's dictionary and model (D-094).
        store?.chineseForms = self
        chinese.convert = { [weak self] in self?.text($0, in: $1) ?? $0 }
        chinese.learnedWords = { [weak self] codes in self?.learnedWords(readAs: codes) ?? [] }
        chinese.personal = personalNGrams(for: .chinese)
        chinese.onReady = { [weak self] in
            guard let self else { return }
            if isFailing(.chinese) != chineseFailed {
                chineseFailed.toggle()
                onChineseStatusChange?()
            }
            if chinese.engine != nil { onEngineReady?(.chinese) }
        }
        updateChineseWords(after: .zero)
    }

    // MARK: EngineSource

    public func engine(for mode: InputMode) -> (any CompositionEngine)? {
        switch mode {
        case .chinese:
            chinese.prepare()
            return chinese.engine
        case .japanese:
            if let japanese { return japanese }
            let started = ContinuousClock.now
            let engine = AzooKeyEngine(configuration: japaneseConfiguration)
            engine.languageModel = loadLanguageModel().map { BlendedLanguageModel(base: $0, personal: personalNGrams(for: .japanese)) }
            Log.engines.notice("Japanese ready in \(ContinuousClock.now - started, privacy: .public)")
            japanese = engine
            if let store { engine.setUserWords(Self.userWords(in: store)) }
            loadJapaneseDictionary(for: engine)
            loadZenzai()
            return engine
        case .english:
            return nil
        }
    }

    /// The user's words for Zhuyin codes, in the script in use.
    private func learnedWords(readAs codes: String) -> [String] {
        guard let store else { return [] }
        return store.lookup(codes, mode: .chinese).map { store.text(of: $0, in: chineseScript) }
    }

    /// Refreshes AzooKey's user words once per run-loop turn, however many
    /// changes arrive (a commit both notifies the store and calls this).
    public func learnedWordsDidChange() {
        updateChineseWords()
        guard japanese != nil, userWordsRefresh == nil else { return }
        userWordsRefresh = Task { [weak self] in
            guard let self else { return }
            userWordsRefresh = nil
            guard let japanese, let store else { return }
            japanese.setUserWords(Self.userWords(in: store))
        }
    }

    private static func userWords(in store: LearnedStore) -> [AzooKeyEngine.UserWord] {
        // Words kept under a foreign spelling have no kana for AzooKey to match.
        store.allWords(mode: .japanese).filter { LoanwordSpelling.key($0.reading) == nil }.map { .init(reading: $0.reading, text: $0.text, isEstablished: $0.isEstablished) }
    }

    public func setChineseScript(_ script: ChineseScript) {
        guard script != chineseScript else { return }
        chineseScript = script
        chinese.setScript(script)
    }

    public private(set) lazy var foreignWords: ForeignWords? = ForeignWords(lexicon: locations.lexicon, download: locations.loanwordDictionary)

    public func chineseText(_ text: String) -> String? { self.text(text, in: chineseScript) }

    public func pinyin(of text: String) -> String? {
        chinese.reading(of: simplified(text) ?? text)?.map(\.name).joined()
    }

    /// Keys that type Chinese `text` in the scheme in use, or Zhuyin's
    /// codes, for reconverting it; nil when a character has no reading.
    public func chineseReading(of text: String) -> String? {
        guard let reading = chinese.reading(of: simplified(text) ?? text) else { return nil }
        if preferences.chineseKeyboard == .zhuyin { return reading.map { "\($0.name)\($0.tone)" }.joined() }
        return WordLexicon.keys(typing: reading.map(\.name), scheme: preferences.pinyinScheme)
    }

    // MARK: Lifecycle

    /// Gets a mode's engine ready before its first key: Chinese loads in
    /// the background; Japanese is created now, at a mode change or focus
    /// rather than on a keystroke.
    public func prepare(_ mode: InputMode) {
        switch mode {
        case .chinese: chinese.prepare()
        case .japanese: _ = engine(for: .japanese)
        case .english: break
        }
    }

    public func isFailing(_ mode: InputMode) -> Bool { mode == .chinese && chinese.error != nil }

    /// Tries to load Chinese again now, after it failed.
    public func retryChinese() { chinese.retry() }

    /// Waits until the Chinese engine is ready (for tools and tests).
    public func waitUntilReady() async { await chinese.waitUntilReady() }

    // MARK: The user's Chinese words

    /// Hands the engine the store's words once changes have settled.
    private func updateChineseWords(after delay: Duration? = nil) {
        guard let store else { return }
        chinese.setUserWords(Self.chineseUserWords(in: store), after: delay ?? chineseWordsDelay)
    }

    private static func chineseUserWords(in store: LearnedStore) -> [UserWord] {
        // Only the most used, should there be more than are worth reading
        // again on every change.
        let words = store.allWords(mode: .chinese), now = Date()
        let best = words.count > mostChineseWords ? Array(words.map { ($0.score(at: now), $0) }.sorted { $0.0 > $1.0 }.prefix(mostChineseWords).map(\.1)) : words
        return best.map { UserWord(reading: $0.reading, text: $0.text, uses: $0.count, isAdded: $0.pinned || $0.kind == .user) }
    }

    private static let mostChineseWords = 20_000

    /// Waits until both engines have the store's latest words (for tools
    /// and tests).
    public func waitForLearnedWords() async {
        await chinese.waitUntilReady()
        while let task = userWordsRefresh { await task.value }
    }

    public func apply(_ preferences: Preferences) {
        let previous = self.preferences
        self.preferences = preferences
        chinese.apply(Self.chineseConfiguration(preferences, isRecovering: isRecovering))
        if let japanese, previous.kanaInput != preferences.kanaInput || previous.japanesePredictions != preferences.japanesePredictions
            || previous.liveConversion != preferences.liveConversion
            || previous.typoCorrection != preferences.typoCorrection || previous.phoneticRomaji != preferences.phoneticRomaji
            || previous.contextualN != preferences.contextualN
            || previous.zenzaiEnabled != preferences.zenzaiEnabled {
            if !preferences.zenzaiEnabled {
                // The engine frees the model; turning it back on loads afresh.
                zenzaiLoaded = nil
                zenzaiGeneration += 1
            }
            japanese.update(japaneseConfiguration)
            loadZenzai()
        }
        if previous.learnsPhrases != preferences.learnsPhrases {
            japanese?.languageModel?.personal = personalNGrams(for: .japanese)
            chinese.personal = personalNGrams(for: .chinese)
        }
    }

    private static func chineseConfiguration(_ preferences: Preferences, isRecovering: Bool) -> ChineseHost.Configuration {
        .init(keyboard: preferences.chineseKeyboard, scheme: preferences.pinyinScheme, fuzzy: preferences.fuzzyPinyin, usesModel: !isRecovering)
    }

    /// The user's n-grams for a mode's model, while they are used.
    private func personalNGrams(for mode: InputMode) -> PersonalNGrams? {
        preferences.learnsPhrases ? store?.personalNGrams(for: mode) : nil
    }

    // MARK: Configuration

    public var isZenzaiModelInstalled: Bool { locations.hasZenzaiModel }

    private var japaneseConfiguration: AzooKeyEngine.Configuration {
        var configuration = AzooKeyEngine.Configuration(workingDirectory: locations.azooKey)
        configuration.kanaInput = preferences.kanaInput
        configuration.predictions = preferences.japanesePredictions
        configuration.liveConversion = preferences.liveConversion
        configuration.typoCorrection = preferences.typoCorrection
        configuration.phoneticRomaji = preferences.phoneticRomaji
        configuration.contextualN = preferences.contextualN
        configuration.zenzaiModel = preferences.zenzaiEnabled && isZenzaiModelInstalled && zenzaiLoaded == locations.zenzaiModel ? locations.zenzaiModel : nil
        try? FileManager.default.createDirectory(at: locations.azooKey, withIntermediateDirectories: true)
        return configuration
    }

    private func loadLanguageModel() -> CharacterLanguageModel? {
        guard let url = locations.japaneseLanguageModel, FileManager.default.fileExists(atPath: url.path) else { return nil }
        do {
            return try CharacterLanguageModel(contentsOf: url)
        } catch {
            Log.engines.error("The Japanese language model did not load: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    /// Reloads what uses a model after it was installed or removed.
    public func modelDidChange(_ item: ModelLibrary.Item) {
        switch item {
        case .loanwordDictionary:
            foreignWords = ForeignWords(lexicon: locations.lexicon, download: locations.loanwordDictionary)
        case .zenzaiModel:
            // A new or removed model file is loaded afresh.
            zenzaiLoaded = nil
            zenzaiGeneration += 1
            japanese?.update(japaneseConfiguration)
            loadZenzai()
        }
    }

    /// Starts this run as after a crash loop, before any engine loads: the
    /// models, the likeliest to crash while loading, wait until the run has
    /// lasted `recoveryLength`.
    public func recoverFromCrashLoop() {
        Log.engines.fault("Started several times within a minute; recovering")
        isRecovering = true
        chinese.apply(Self.chineseConfiguration(preferences, isRecovering: true))
        Task { [weak self] in
            try? await Task.sleep(for: Self.recoveryLength)
            guard let self else { return }
            Log.engines.notice("Recovered")
            isRecovering = false
            chinese.apply(Self.chineseConfiguration(preferences, isRecovering: false))
            loadZenzai()
        }
    }

    /// Loads Zenzai off the main thread and hands the converter to the
    /// Japanese engine between compositions (decision D-032).
    private func loadZenzai() {
        guard preferences.zenzaiEnabled, isZenzaiModelInstalled, japanese != nil, !isRecovering,
              zenzaiLoaded != locations.zenzaiModel, zenzaiLoading == nil else { return }
        let model = locations.zenzaiModel
        let workingDirectory = locations.azooKey
        let generation = zenzaiGeneration
        zenzaiLoading = Task { [weak self] in
            let started = ContinuousClock.now
            let loaded = await AzooKeyEngine.loadZenzai(model, workingDirectory: workingDirectory)
            while let japanese = self?.japanese, !japanese.state.isEmpty {
                try? await Task.sleep(for: .milliseconds(200))
            }
            guard let self else { return }
            zenzaiLoading = nil
            guard generation == zenzaiGeneration else { loadZenzai(); return }
            guard let loaded else {
                Log.engines.error("Zenzai model did not load")
                return
            }
            guard let japanese, preferences.zenzaiEnabled else { return }
            japanese.adopt(loaded)
            zenzaiLoaded = loaded.model
            japanese.update(japaneseConfiguration)
            Log.engines.notice("Zenzai ready in \(ContinuousClock.now - started, privacy: .public)")
        }
    }

    /// Hands the Japanese engine its dictionary in memory between
    /// compositions; until then it reads the dictionary's files.
    private func loadJapaneseDictionary(for engine: AzooKeyEngine) {
        japaneseDictionaryLoading = Task { [weak self, weak engine] in
            let started = ContinuousClock.now
            let loaded = await AzooKeyEngine.loadMemoryDictionary()
            while let engine, !engine.state.isEmpty {
                try? await Task.sleep(for: .milliseconds(200))
            }
            self?.japaneseDictionaryLoading = nil
            guard let engine else { return }
            engine.adopt(loaded)
            Log.engines.notice("Japanese dictionary in memory in \(ContinuousClock.now - started, privacy: .public)")
        }
    }

    /// Waits until the Japanese dictionary is in memory (for tools).
    public func waitForJapaneseDictionary() async {
        while let task = japaneseDictionaryLoading { await task.value }
    }

    /// Waits until Zenzai is loaded, when it is on (for tools and tests).
    public func waitForZenzai() async {
        while let task = zenzaiLoading { await task.value }
    }
}

extension EngineHub: ChineseForms {
    public func simplified(_ text: String) -> String? { self.text(text, in: .simplified) }

    public func text(_ text: String, in script: ChineseScript) -> String? {
        // Not kept when it fails, to be tried again.
        if scripts == nil { scripts = try? ScriptConverter(contentsOf: locations.scripts) }
        return scripts?.convert(text, to: script)
    }
}
