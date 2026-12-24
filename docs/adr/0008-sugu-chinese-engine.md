# Sugu's own Chinese engine

librime ranks a sentence by word frequencies alone. It never sees the text
before the caret, and it gives Sugu one sentence, so ADR 0005 could only
respell what librime had already chosen. This ADR records the user's
decisions of 2026-12-22: to write Sugu's own engine, and to drop librime once
the benchmark showed it beaten. It replaces decisions 3 to 5 of ADR 0002 and
decisions 6 and 8 of ADR 0005.

## Decisions

1. **One Chinese engine, Sugu's own.** It types pinyin in every scheme and
   Zhuyin. librime, its Settings, the rime-ice and grammar-model downloads
   and the respelling of its sentences are gone. RIME stays a format
   dictionaries are imported from.

2. **The language model takes part in the search.** Keys become a graph of
   syllables, words are looked up along it, and a beam of sentences grows
   from boundary to boundary. At each one the model reads the few sentences
   the dictionary's frequencies leave in question, and only the best go on.
   A list ranked afterwards cannot recover a sentence the search has already
   dropped; this finds it.

3. **The model reads the text before the caret.** The last 64 characters
   lead every sentence, so 公式 or 公事 follows from what was written. The
   text comes through the same gate as for every other use (`canReadField`),
   is held in memory only, and is never stored.

4. **A small character transformer.** The MetasequoiaIME project's
   `pinyin-ime-keystroke-reranker-25M` (Apache-2.0): 8 layers, 12,288
   characters. It is bundled, pinned by revision and checksum, and stored at
   8 bits per weight (25.7 MB).

5. **Our own runtime for it, on the CPU.** `CSuguTransformer` is about 900
   lines of C++ with kernels for Apple silicon and Intel. A key needs a few
   characters read at once, each following a different sentence that shares
   most of its text with the others, and the answer in a millisecond. The
   runtime keeps what it has read in a tree of characters, so nothing is
   read twice; general runtimes keep one cache per sequence.

6. **The dictionary is rime-wanxiang's**, with the names and new words of
   `scripts/data`, compiled to one memory-mapped file of 2.89 million words
   (29.1 MB). Characters shared by a word's entries
   are found through sorted syllable keys, so there is no trie to hold in
   memory.

7. **Everything in one unit.** Word frequencies, the model's probabilities,
   the user's own n-grams, and the cost of an abbreviation, an unfinished
   syllable, a fuzzy sound or a slip of the keys are all natural log
   probabilities and add up. A new kind of evidence is one more term.

8. **Learned words join the search, they do not jump the list.** The user's
   words are a second dictionary, searched with the first. Only words the
   user pinned or added themselves lead the candidates. The rest win when
   the sentence makes them likely; of those that end up past the first page,
   the best two follow the first candidate.

9. **Scripts by OpenCC's tables, without its library.** The dictionary and
   model are Simplified. OpenCC's dictionaries (Apache-2.0) are compiled
   into one memory-mapped file (1.2 MB), and `ScriptConverter` looks up the
   longest match in it. It writes what OpenCC writes, except where OpenCC
   reads Chinese as Japanese or picks old printing forms: 欠款 stays 欠款 and
   not 缺款, 研究 is never 硏究. Characters both languages write are read as
   Japanese only in text known to be in Japanese forms.

10. **Budgets hold.** Decoding is synchronous. A key takes about 2.5 ms p99
    on an Apple M5 Pro, and the process has a footprint of about 80 MB.
    Older Macs, Intel ones among them, are still to be timed.

11. **A composition does not grow without end.** Past 80 keys, some 25
    syllables, pinyin commits its start, as Zhuyin does past 20 syllables,
    so a key costs no more the longer a composition gets. Two things take
    longer than a keystroke may, because the keys that follow are converted
    again: letting go of the start, and choosing a word early in a long
    composition. Both take 10 to 40 ms. A key held down, which leaves every
    reading open, takes up to 150 ms once in about 20 repeats.

## Measured

The same keys through the whole input pipeline, with the text before them.
"Clauses" are 2,485 clauses taken in context from public dialogues and
official documents; `sugu-bench` is the tracked set.

| Right in first place | Sugu | librime, as shipped in 1.2 | librime with the grammar model |
|---|---|---|---|
| Clauses, pinyin | 85.9% | 54.9% | 60.6% |
| Clauses, Zhuyin | 91.2% | 82.0% | - |
| Clauses, Zhuyin, tones from Sugu's dictionary | 91.8% | 83.3% | 86.0% |
| `sugu-bench`, pinyin | 98% | 96% | - |
| `sugu-bench`, pairs told apart by context | 80% | 60% | - |

librime was ahead on one small set: 150 sentences in Zhuyin without context,
149 right against 147.

The clauses are published by the project that made the model, so some may
resemble what it was trained on; `sugu-bench`'s sentences are Sugu's own.

What is left is ranking: 他, 她 and 它; 的, 地 and 得; and words with the same
sound that the text does not settle.

## Consequences

- The app is smaller: 43 MB of data for Chinese replaces 68 MB, and the
  build needs no CMake, Ninja or patched C++ libraries.
- Settings have no choice of engine or dictionary for Chinese. What earlier
  versions kept for librime, 400 MB with the grammar model, is removed on
  the first launch.
- Accuracy now follows the model. A better one of the same shape is a change
  of pin; a larger one can be a download.

## Considered options

- **Reranking librime's list:** librime offers one sentence, and its search
  had dropped the right one too often for any ranking to reach the same
  accuracy.
- **Keeping librime as a choice:** a second engine to test, build and ship
  that is behind on every large measurement.
- **llama.cpp, ONNX Runtime or Core ML:** see decision 5.
