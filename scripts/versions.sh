# Pinned versions of everything Sugu builds or bundles from outside the repo.
# Sourced by the scripts in this directory.

WANXIANG_REF=v18.4.2
WANXIANG_SHA256=f69c3970ddd637a6b59d557348771ee7ec30283e3cba5230b7968da3ff90b8d0
# The tables BuildData reads: Chinese words, plus en and mixed for the English
# word list.
WANXIANG_DICTS="zi jichu cuoyin duoyin diming mingren yiren en mixed"

# OpenCC's dictionaries (Apache-2.0), for Traditional and Japanese forms.
OPENCC_REF=ver.1.4.2
OPENCC_SHA256=8e5f5cf7fe195bd9b9be851adc9738c1ef7dc5c24441dd5878a56db4087a9a70

# The character model Sugu's Chinese engine reads sentences with (Apache-2.0),
# at a commit of its Hugging Face repository.
CHINESE_MODEL_REPO=msime/pinyin-ime-keystroke-reranker-25M
CHINESE_MODEL_REF=9ce963999bd40ebede9f73f7e39a200e8d50f25e
CHINESE_MODEL_SHA256=827d9ecae4fdfb8ac06d15fbcef827705a55f72ea5e39c96f805f2f1350ee58f
CHINESE_MODEL_CONFIG_SHA256=fdeb4f150fd6a9f937b130ccef4f3248436a9b783202e125fd0a2d1fe3661283
CHINESE_MODEL_VOCABULARY_SHA256=d7fb2e70de9f0c2c65b822a8fbf604655bfef6d0dcd8f1975d73f1cd5ea7f038
CHINESE_MODEL_LICENSE_SHA256=cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30
CHINESE_MODEL_NOTICE_SHA256=e120d424d4d7d8cc006c7adcd02a748e83a07cdae8f35f31fefd431e56168d1e

# The AzooKeyKanaKanjiConverter release Sugu's fork is based on; the fork's
# commit is pinned in Packages/SuguKit/Package.swift.
AZOOKEY_BASE=0.11.2

# Tatoeba's Japanese sentences (CC BY 2.0 FR) at an OPUS snapshot, for the
# character language model (ADR 0005).
TATOEBA_OPUS_VERSION=v2026-07-08
TATOEBA_JA_SHA256=d5b2eb0eb1084b20c8b86aff29aedb51dfac96eb53c8ba65fe6aa4dfaf00de60

# CLDR's Chinese emoji annotations (Unicode-DFS-2016), for emoji after
# Chinese words. CLDR 43 covers Emoji 15.0, which every supported macOS
# draws.
CLDR_ANNOTATIONS_REF=release-43
CLDR_ANNOTATIONS_ZH_SHA256=df647e5e09048f1d8f3605e5f6a04c6f616e5398c047039fc5e51b4da0151ac1
CLDR_ANNOTATIONS_ZH_HANT_SHA256=ca3b5553a153308ab455b6566fc5dc52e002b2fe9eb50114c8c3c100105ddc67
CLDR_ANNOTATIONS_LICENSE_SHA256=830ec6dd25a943b70a31d74caa56b08b34c35f5c9679fba664c1658712849271

# Foreign words. UniDic's lemmas name their source spelling (BSD, chosen from
# BSD, GPL or LGPL; only lex.csv and the license are taken from its 3 GB
# package, by range request). CLDR's names of languages, territories and
# cities (Unicode-3.0). scripts/data/wikidata-katakana.tsv.gz (CC0) is tracked.
UNIDIC_URL=https://clrd.ninjal.ac.jp/unidic_archive/2512/unidic-cwj-202512_full.zip
UNIDIC_VERSION=202512
UNIDIC_LEX_SHA256=bd00a695ba897a3250965257341e1929ae062dfa2e63b223a05bcc02f22e74a2
UNIDIC_BSD_SHA256=9980b1824f0d1dac41ea93dc96780c222e5cca3c4d1b5677ac8ab923a8533c3f
CLDR_NAMES_REF=release-49
CLDR_NAMES_LICENSE_SHA256=65eb33419e22a297550a811b5b535f5e532f9a7e0114b516c0ea18afd53c3804
CLDR_NAMES_SHA256_de=e5289a46e85cd2384660eeac0f1665a9aa90299f4e6c2864ec138402c0fff632
CLDR_NAMES_SHA256_en=f8cbf26964d0e349fc96d9e5a56292edcbaab25c8e64177ca4f111773dfb79cf
CLDR_NAMES_SHA256_es=85eb95dea0f020b13f7f615b09c86ebe568d71fd71f59c3720e23a65b9cddf50
CLDR_NAMES_SHA256_fr=7aa6b2f783d3223fb7e8fd1b4e0f3782d9731f2f91f829e93747e20ac7b3c268
CLDR_NAMES_SHA256_it=a9e8612bd4b80477de74bfac9ad2e86f1d73cf7d4c4bec1b365debb6469cbde8
CLDR_NAMES_SHA256_ja=d42a5c7327f6708cb9f13384ae2b7638ccaeafc17dc80a0a56dfe1491bc21c54
CLDR_NAMES_SHA256_nl=d423c9f9a880650153fc548bc8cbbc575c3478dd16b208d467ee30d0d0d52332
CLDR_NAMES_SHA256_pt=f5511280d86e4382116882525ae0c88c906dd6fe0cbc892122f768f2fafd46ec

# License texts for bundled code that ships without one in its sources
# (scripts/make-notices.sh).
# The trie in SwiftyMarisa's sources is of 2016, as this license is.
MARISA_REF=v0.2.5
MARISA_LICENSE_SHA256=c9c3dcb60aa3f1f893719f6522a84bd3ac162472278c633333c41b85b822f779
LLAMA_CPP_REF=b4846
LLAMA_CPP_LICENSE_SHA256=e562a2ddfaf8280537795ac5ecd34e3012b6582a147ef69ba6a6a5c08c84757d
MOZC_REF=0136c35782536cb43d710575c311cd4185982738
MOZC_LICENSE_SHA256=44cdd923b91ea9199293abecc2762c70c87dbf1e581c027a94c416368d1a648c
CLDR_REF=release-46
CLDR_LICENSE_SHA256=743308f92225393665b0722b73418b4d4061fd2163e8e9c38b3368904acf19d6

# Sparkle, the updater (Packages/SuguKit/Package.swift pins the same version).
SPARKLE_VERSION=2.11.1
SPARKLE_TOOLS_SHA256=d1ab0b72bb04127d1bc3c530a65521a69399149c772d18937e4b5a18a73ade98
SPARKLE_LICENSE_SHA256=389a4e4e9a32f059775b13a06e25a591445ba229d2838d26dd3e7c0c45127cfe
# Creative Commons Paternité 2.0 France legal code (Tatoeba), from the
# cc-legal-tools-data repository.
CC_LEGAL_TOOLS_REF=a0dac18d1a773b4cdb7d8dd5d9bf4efab7901030
CC_BY_2_FR_SHA256=597d4c64f6606c64da65ba6c079e5cc87e4cce2b5187eda908c939b538e7ab9b
# SudachiDict's license texts, for the readings of Japanese names in
# scripts/data. The version is the one scripts/refresh-names.py takes.
SUDACHI_REF=v20261015
SUDACHI_LEGAL_SHA256=725a8776b38e058b185e905594bc9a2437dbf3787df022fffeefedb9a84e4665
SUDACHI_LICENSE_SHA256=cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30
# The license of the archives of trending searches that
# scripts/refresh-names.py finds Chinese words in; both have the same.
TRENDING_REF=87d53484bcf9392a044e4ad69985bfe67b1124d2
TRENDING_LICENSE_SHA256=0f2fde1e0cf5ebf5afb9caed272f0c65b4a5c19783bf0a8097745a6d220ef90d
# Sets scripts/fetch-accuracy-sets.py measures with, never bundled: the
# MetasequoiaIME project's Chinese cases with the text before them, and
# AJIMEE-Bench's Japanese ones.
ACCURACY_MSIME_REF=b51c40196a962b1242addc0744b23ff945e75e93
ACCURACY_MSIME_SHA256=00687bff34192338ea27a9fadb4f621ddab17ab1665b50da56bcaf0e68eeadda
ACCURACY_AJIMEE_REF=401666cd56d1a570c2021798b64b6da4396bfd45
ACCURACY_AJIMEE_SHA256=e9eb668fd6aa14b1e26436f429b5550108af0a1dfd443b8cea0bcb3ab3028fca
