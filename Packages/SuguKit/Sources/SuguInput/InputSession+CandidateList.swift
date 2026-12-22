import SuguCore

extension InputSession {
    // MARK: Candidate list

    var verticalLayout: Bool { preferences.candidateLayout == .vertical }
    /// Whether the active engine's first candidate is chosen by default.
    private var hasLiveCandidates: Bool { active.map { composition(of: $0) == .live } ?? false }

    func moveHighlight(by delta: Int) {
        guard let next = list.index(movingHighlightBy: delta) else { return }
        setHighlight(next)
    }

    /// Turns the candidate list by `delta` pages, as the paging keys do.
    public func turnPage(by delta: Int) {
        guard let target = list.page(turnedBy: delta) else { return }
        if list.highlight != nil || hasLiveCandidates {
            setHighlight(target * list.pageSize)
        } else {
            list.page = target
            loadCandidates()
            publish()
        }
    }

    /// An engine that holds candidates back adds them while a page is left.
    private func loadCandidates() {
        guard let engine = active, (list.page + 2) * list.pageSize > list.candidates.count,
              engine.loadCandidates(upTo: engine.state.candidates.count) else { return }
        list.candidates = assembled(engine.state)
    }

    private func setHighlight(_ index: Int) {
        list.setHighlight(index)
        loadCandidates()
        if let engine = active, engine.state.phase == .converting, let engineIndex = list.candidates[index].engineIndex {
            engine.highlight(engineIndex)
            // The focused clause text follows the highlight.
            list.candidates = assembled(engine.state)
        }
        publish()
    }

    /// Re-reads the engine after a change and rebuilds the list.
    func refresh() {
        guard let engine = active else { publish(); return }
        if let head = engine.takeOverflow() { commitHead(head) }
        if engine.state.isEmpty {
            active = nil
            list.clear()
            publish()
            return
        }
        let state = engine.state
        composedTyped = state.typedText
        list.candidates = assembled(state)
        suggested = suggestion(in: state)
        scheduleSuggestions()
        if state.phase == .converting {
            let index = state.highlightedIndex.flatMap { engineIndex in list.candidates.firstIndex { $0.engineIndex == engineIndex } }
            list.setHighlight(index ?? 0)
        } else if composition(of: engine) == .live {
            list.setHighlight(list.isEmpty ? nil : 0)
        } else {
            list.setHighlight(nil)
        }
        publish()
    }

    /// What the composition becomes when the user picks no candidate; nil
    /// when that is no word of Sugu's: kana, or the letters typed.
    private func suggestion(in state: CompositionState) -> String? {
        if state.phase == .converting { return state.markedText }
        guard hasLiveCandidates, let first = list.candidates.first else { return nil }
        return first.source == .latin || first.source == .computed ? nil : first.text
    }

    private func assembled(_ state: CompositionState) -> [Candidate] {
        let readsContext = active?.traits.readsContext ?? false
        let candidates = assembler.assemble(.init(
            mode: mode,
            includesSuguCandidates: active?.traits.takesSuguCandidates ?? false,
            state: state,
            context: preferences.leftContextRanking && !readsContext ? context : "",
            ranksLearnedWords: readsContext,
            vocabulary: preferences.leftContextRanking && preferences.documentVocabulary ? vocabulary : "",
            pageSize: list.pageSize,
            chineseScript: chineseScript,
            chineseText: { [engines, mode] in engines.chineseText($0, isJapanese: mode == .japanese) },
            offersChineseForms: preferences.enabledModes.contains(.chinese),
            foreignWords: preferences.foreignWordKatakana ? engines.foreignWords : nil
        ))
        return mergingSuggestions(into: candidates, reading: state.reading).filter { !forgotten.contains($0.text) }
    }

    func publish() {
        var segments: [CompositionSegment] = []
        var caret = 0
        var presentation: CandidatePresentation?
        if let engine = active, !engine.state.isEmpty {
            let state = engine.state
            if let transformed {
                segments = [CompositionSegment(transformed, role: .focused)]
                caret = transformed.count
            } else {
                segments = state.segments
                caret = state.caret
                if showsKatakana(state) {
                    // The kana, not a live conversion, which leaves the
                    // caret at the end.
                    segments = [CompositionSegment(WidthConversion.katakana(state.reading), role: .input)]
                    caret = state.markedText == state.reading ? state.caret : state.reading.count
                }
                if showsSpelling(state) {
                    segments = [CompositionSegment(state.typedText, role: .input)]
                    caret = state.typedText.count
                }
                // Show a candidate the user went to while typing inline, with
                // the input it leaves, and Sugu's own candidates, which
                // replace the whole reading.
                if composition(of: engine) == .staged, let highlighted = list.highlighted,
                   state.phase == .composing || highlighted.engineIndex == nil {
                    let chosen = highlighted.engineIndex == nil ? [] : segments.filter { $0.role == .converted }
                    let rest = highlighted.engineIndex.map(engine.rest(after:)) ?? ""
                    segments = chosen + [CompositionSegment(highlighted.text, role: .focused)]
                    caret = segments.map(\.text.count).reduce(0, +)
                    if !rest.isEmpty { segments.append(CompositionSegment(rest, role: .input)) }
                }
            }
            let showWindow: Bool
            if transformed != nil {
                showWindow = false
            } else if state.phase == .converting {
                // Zhuyin opens the window only to choose.
                showWindow = showsConversionWindow || composition(of: engine) == .sentence
            } else {
                showWindow = composition(of: engine) != .staged || preferences.japanesePredictions
            }
            let page = list.currentPage
            if showWindow, !page.rows.isEmpty {
                presentation = CandidatePresentation(
                    candidates: preferences.readingHints ? page.rows : page.rows.map { var c = $0; c.annotation = nil; return c },
                    highlightedIndex: page.highlight,
                    page: list.page,
                    hasPreviousPage: page.hasPrevious,
                    hasNextPage: page.hasNext,
                    isPrediction: state.phase == .composing && composition(of: engine) == .staged
                )
            }
        }
        display = SessionDisplay(mode: mode, segments: segments, caret: caret, candidates: presentation)
        client?.setMarkedText(segments, caret: caret)
        onChange?(self)
    }
}
