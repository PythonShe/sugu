import AppKit
import SuguCore

final class JapanesePane: SettingsPane {
    private var zenzaiDownload: DownloadControl?
    private var loanwordDownload: DownloadControl?

    override func build() {
        let model = model
        form.segmented(String(localized: "Input:"), options: [
            (String(localized: "Romaji"), false),
            (String(localized: "Kana"), true),
        ], get: { model.preferences.kanaInput }, set: { model.preferences.kanaInput = $0 })
        form.popUp(String(localized: "Punctuation:"), options: JapanesePunctuationStyle.allCases.map { ("\($0.comma) \($0.period)", $0) },
                   get: { model.preferences.japanesePunctuation }, set: { model.preferences.japanesePunctuation = $0 })
        form.checkbox(String(localized: "Type spaces in full width"),
                      get: { model.preferences.fullWidthSpace }, set: { model.preferences.fullWidthSpace = $0 })

        form.gap()
        form.checkbox(String(localized: "Use live conversion"), label: String(localized: "Conversion:"),
                      get: { model.preferences.liveConversion }, set: { model.preferences.liveConversion = $0 })
        form.checkbox(String(localized: "Show predictions while typing"),
                      get: { model.preferences.japanesePredictions }, set: { model.preferences.japanesePredictions = $0 })
        form.checkbox(String(localized: "Correct typos"),
                      get: { model.preferences.typoCorrection }, set: { model.preferences.typoCorrection = $0 })
        let phonetic = form.checkbox(String(localized: "Type particles as pronounced (wa, e, o)"),
                                     get: { model.preferences.phoneticRomaji }, set: { model.preferences.phoneticRomaji = $0 })
        let contextualN = form.checkbox(String(localized: "Type ん with a single n"),
                                        get: { model.preferences.contextualN }, set: { model.preferences.contextualN = $0 })
        form.checkbox(String(localized: "Choose candidates with Space"),
                      get: { model.preferences.japaneseSpaceChooses }, set: { model.preferences.japaneseSpaceChooses = $0 })
        let numberKeys = form.checkbox(String(localized: "Choose candidates with number keys"),
                                       get: { model.preferences.japaneseNumberKeysChoose }, set: { model.preferences.japaneseNumberKeysChoose = $0 })
        form.onRefresh {
            phonetic.isEnabled = !model.preferences.kanaInput
            contextualN.isEnabled = !model.preferences.kanaInput
            numberKeys.isEnabled = !model.preferences.kanaInput && (model.preferences.japanesePredictions || model.preferences.japaneseSpaceChooses)
        }

        form.gap()
        let foreign = form.checkbox(String(localized: "Show katakana for words typed in Latin letters"), label: String(localized: "Foreign words:"),
                                    get: { model.preferences.foreignWordKatakana }, set: { model.preferences.foreignWordKatakana = $0 })
        let dictionaryLabel = String(localized: "Larger dictionary:")
        let dictionary = DownloadControl(item: .loanwordDictionary, name: SettingsForm.name(dictionaryLabel), model: model)
        loanwordDownload = dictionary
        form.row(dictionaryLabel, dictionary)
        form.onRefresh {
            foreign.isEnabled = !model.preferences.kanaInput
        }

        form.gap()
        let zenzaiLabel = String(localized: "Neural conversion:")
        let zenzai = form.checkbox(String(localized: "Use Zenzai"), label: zenzaiLabel,
                                   get: { model.preferences.zenzaiEnabled && model.isInstalled(.zenzaiModel) },
                                   set: { model.preferences.zenzaiEnabled = $0 })
        form.onRefresh { zenzai.isEnabled = model.isInstalled(.zenzaiModel) }
        let download = DownloadControl(item: .zenzaiModel, name: SettingsForm.name(zenzaiLabel), model: model)
        zenzaiDownload = download
        form.row(nil, download)
    }

    override func modelDidChange(_ change: SettingsModel.Change) {
        if change == .downloads {
            zenzaiDownload?.update()
            loanwordDownload?.update()
        }
    }
}
