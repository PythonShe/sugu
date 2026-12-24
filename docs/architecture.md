# Architecture

How Sugu's code is laid out and how a keystroke travels through it. The
reasons behind each choice are in `docs/adr/`; the words are defined in
`CONTEXT.md`.

## Two halves

- **`Sugu/`** is the input method app: InputMethodKit wiring, the candidate
  window, the mode indicator, the input menu and the settings window. It is
  AppKit only and holds no input logic it could not hand to the package.
- **`Packages/SuguKit/`** holds everything that runs headless, so `swift test`
  and `sugu-bench` exercise real behavior without installing or activating an
  input method.

## Package modules

| Module | Role | Depends on |
|---|---|---|
| `SuguCore` | Modes, the key model, candidates, composition state, the `CompositionEngine` protocol and `EngineTraits`, punctuation, width and kana conversion, the kana keyboard layout, computed candidates, Latin inference, foreign words (`ForeignWords`: the compiled dictionaries and `KatakanaGuesser`), the pinyin syllabary, preferences, `Log` (unified-log channels) | — |
| `SuguLearning` | `LearnedStore`: learned and user words in SQLite with an in-memory index, deletions, expiry, pins; the user's character n-grams | Core, LM |
| `SuguInput` | `InputSession`, the input state machine, with `CandidateAssembler`, `CandidateList`, the `v` expression engine, the `LoadingEngine` that holds letters until an engine is ready, `InputClient` and `EngineSource` protocols, `ShiftTapDetector` | Core, Learning |
| `SuguLM` | `CharacterLanguageModel`: the bundled character n-gram model that reranks Japanese sentences (ADR 0005); `PersonalNGrams` and `BlendedLanguageModel`, the user's n-grams interpolated into it (D-083) | — |
| `SuguChinese` | Sugu's Chinese engine (ADR 0008): spellings and double-pinyin layouts, `SyllableGraph`, the memory-mapped `WordLexicon`, `SentenceDecoder` (the beam search), `CharacterModel` and `TextTree`, `PinyinEngine` and the converter behind Core's `ZhuyinEngine`, `UserWordReader`, `ScriptConverter`, emoji; and the builders of its data files | Core, LM, `CSuguTransformer` |
| `CSuguTransformer` | C++ runtime for the Chinese character model: 8-bit kernels for Apple silicon and Intel, and the tree of characters read | - |
| `SuguAzooKey` | `AzooKeyEngine`: predictions, clause and live conversion over AzooKeyKanaKanjiConverter; Zenzai loaded on a background converter and adopted between compositions | Core, LM |
| `SuguEngines` | `EngineHub` (the real `EngineSource`: engines prepared at mode change and focus, retries, preferences, script), `ChineseHost` (loads the Chinese engine and gives it the user's words) and `ModelLibrary` (optional downloads) | Input, Chinese, AzooKey, Learning, Downloads, LM |
| `SuguDictionaries` | Importers and exporters, Sugu's own dictionary format, folder sync (`SyncFolder`, `DictionarySync`) | Core, Learning |
| `SuguDownloads` | Pinned, checksum-verified downloads | — |
| `SuguUpdates` | Sparkle, with system profiling off | Sparkle |

`SuguInput` links no engine: it sees engines only through
`CompositionEngine` and `EngineSource`, and tests drive it with fakes.
`SuguAzooKey` and everything that links it (`SuguEngines`, the app,
`sugu-tool`, `sugu-bench`) build with C++ interoperability; the rest do
not.

Executables: `sugu-tool` builds the bundled data and converts readings from
the terminal; `sugu-bench` drives `InputSession` with the real engines and
checks accuracy and latency budgets.

## A keystroke

1. `SuguInputController` (IMK) receives the event and hands it to
   `InputCoordinator`, which drops duplicates, handles Shift taps and Caps
   Lock, and turns the `NSEvent` into a `KeyInput` (`KeyTranslator`).
2. `InputSession.handle(_:)` applies global keys (mode keys, shortcuts, vim
   Esc, F6–F10, and the Emacs and Kotoeri control keys inside a
   composition). With no composition, `start(_:)` picks the engine for the
   mode; while it is still loading, the `LoadingEngine` holds the letters
   and hands them over when `EngineSource.onEngineReady` fires.
   During a composition the active engine's traits choose the bindings:
   - **live candidates** (`handleLive`: pinyin, expressions): candidates
     follow every key, the first is chosen by default, Space commits it;
   - **staged conversion** (`handleStaged`: AzooKey): typing shows
     predictions, Space converts, arrows move and resize clauses. Where the
     user has Space choose, typing shows conversions, the first highlighted,
     Space commits it and Shift-Space converts. AzooKey's
     whole-input sentences are reordered by `CharacterLanguageModel`
     (`SuguLM`) after the left context, unless Zenzai is on;
   - **sentence** (`handleSentence`: Zhuyin): the sentence stays converted
     as syllables end with their tones; arrows move the caret through it,
     and the candidate window opens to choose a word at the caret.
3. After the engine changes, `refresh()` rebuilds the list:
   `CandidateAssembler` merges the engine's candidates with learned words,
   computed candidates, Latin text, katakana for foreign words and Chinese
   forms of Japanese names,
   reranks by the left context and document vocabulary, and puts Sugu's own
   candidates in the Chinese script in use.
4. `publish()` produces a `SessionDisplay` (marked text and one page of
   candidates); the shell sets the marked text through `TextInputClient` and
   draws the page in `CandidateView` with Core Text.
5. A commit inserts text, and, when the engine's traits allow and the app is
   not excluded, teaches `LearnedStore` its words and its character
   n-grams after the text Sugu typed just before (`typedBefore`, never
   read from the field), which `BlendedLanguageModel` mixes into the
   models at once. Each word carries what Sugu offered first when the user
   picked another (`chosenOver`), and characters picked one at a time are
   learned as one word too (`Commit.spelledOut`). `⌃⌫` can take the last
   commit back, and 英数 pressed twice retypes a Japanese one as its romaji.
   Neither edits committed text in terminals (`canEditCommitted`).

## Data and privacy

- Field text (left context, document vocabulary, reconversion) is read
  through one gate, `canReadField`: never in secure input or excluded apps,
  held in memory only. Secure input counts unless its holder plainly
  cannot own the field (the login window, another app in the background).
- Logging (`SuguCore.Log`) records lifecycle and failures, never readings
  or text; Settings › Advanced exports this run's entries on request.
- A damaged learned store is renamed `learned.sqlite.damaged-<date>` and a
  fresh one opened.
- Learned words and phrases stay in the store's directory, excluded from
  backups; phrases are not synced. The Chinese words are also a second
  dictionary for the engine, so they take part in sentences: `ChineseHost`
  makes it in memory, off the main thread, every two seconds while words
  change and at once when one is deleted. Sync writes one file per Mac to a folder the user
  picks, carrying deletions so a word deleted on one Mac stays deleted
  everywhere.
- Foreign words come from UniDic, CLDR and a tracked Wikidata extract
  (`scripts/data`, regenerated by `scripts/refresh-wikidata-loanwords.py`),
  compiled with `KatakanaGuesser`'s model into `Data/Lexicon` by
  `scripts/build-loanwords.sh`. The larger dictionary from JMdict and
  Wiktionary is share-alike, so it is a user download
  (`scripts/build-loanword-download.sh`). A chosen word is learned under its
  spelling rather than its kana.
- Names, titles and new words people look up are tracked in `scripts/data`,
  regenerated by `scripts/refresh-names.py` from Wikidata, Wikimedia's page
  views, SudachiDict's readings and archives of what Weibo and Zhihu listed as
  trending; `new-words-*.tsv` beside them are kept by hand. New ones reach
  users with a release. The Chinese ones join the engine's dictionary, read by
  `NameReader` as their parts are, and a common word of the same sound stays
  before them. The Japanese ones (`JapaneseNames`, `Data/Japanese`) are a
  second dictionary that the AzooKey fork reads beside its own.
- The character models have read few names and would write most in other
  characters or in kana, so both engines bound how far a model can go against
  the dictionary: `SentenceDecoder` for every word, `HomophoneRefiner` for names.
- The Chinese engine's dictionary, model, script tables and emoji
  (`Data/Chinese`), the word lists, and the Japanese character language
  model (ADR 0005) are compiled by `scripts/build-data.sh` into `Data/`;
  share-alike data and the Zenzai model are user downloads only.

## Checks

- `swift test --package-path Packages/SuguKit`: session behavior with fake
  engines and fields, engines against real data, store, sync, downloads.
- `SuguTests` (the scheme's test action): shell code that needs
  InputMethodKit, such as `TextInputClient`'s UTF-16 offsets, against a fake
  field; a logic-test bundle with no host app.
- `sugu-bench`: accuracy and keystroke latency over `Bench/`, memory,
  learned words in sentences, and long input (`--zenzai` for that model);
  `--fuzz` types at random through the whole pipeline.
- `Sugu --measure-draw`: candidate-window layout and drawing time, offscreen.
- `scripts/measure-accuracy.py`: accuracy on sets that are never bundled,
  typed after the text before each case through `sugu-tool convert --cases`:
  public Chinese and Japanese conversion sets, and clauses of Wikipedia
  articles newer than every model, so no model can have learned them.
  `scripts/fetch-accuracy-sets.py` builds them into `.vendor/accuracy`;
  `--save` and `--against` count the cases two builds disagree on.
- `scripts/ci.sh` runs all of these. Hosted CI leaves out what is timed
  (`SUGU_TIMINGS=off`), as its machines are no measure of a Mac.
