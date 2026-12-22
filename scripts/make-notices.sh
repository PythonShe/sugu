#!/bin/bash
# Writes Sugu/Resources/ThirdPartyNotices.txt from the license files of
# everything the app bundles: SwiftPM checkouts, the librime build sources
# in .vendor/, and pinned license texts for code that ships without one.
# Run after changing a dependency; the output is committed.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$ROOT/scripts/versions.sh"

KIT="$ROOT/Packages/SuguKit"
CHECKOUTS="$KIT/.build/checkouts"
RIME="$ROOT/.vendor/librime/src"
CACHE="$ROOT/.vendor/notices"
OUT="$ROOT/Sugu/Resources/ThirdPartyNotices.txt"

swift package --package-path "$KIT" resolve >/dev/null
[[ -d "$RIME/librime" ]] || { echo "run scripts/build-librime.sh first" >&2; exit 1; }
[[ -f "$ROOT/.vendor/wanxiang/LICENSE" && -f "$ROOT/.vendor/cldr/LICENSE" && -f "$ROOT/.vendor/unidic/BSD" && -f "$ROOT/.vendor/cldr-names/LICENSE" && -f "$ROOT/.vendor/chinese-model/NOTICE" ]] || { echo "run scripts/fetch-data.sh first" >&2; exit 1; }

# fetch <name> <url> <sha256>: a pinned license text, cached in .vendor as
# $CACHE/<name>. Called as a plain statement (not in $(...)), so a failed
# download or checksum stops the script.
fetch() {
  mkdir -p "$CACHE"
  local file="$CACHE/$1"
  [[ -f "$file" ]] && return
  curl -fsSL -o "$file.partial" "$2"
  if ! echo "$3  $file.partial" | shasum -a 256 -c - >/dev/null; then
    rm -f "$file.partial"
    echo "checksum mismatch: $1" >&2
    exit 1
  fi
  mv "$file.partial" "$file"
}

fetch mozc-LICENSE "https://raw.githubusercontent.com/google/mozc/$MOZC_REF/LICENSE" "$MOZC_LICENSE_SHA256"
fetch cldr-LICENSE "https://raw.githubusercontent.com/unicode-org/cldr/$CLDR_REF/LICENSE" "$CLDR_LICENSE_SHA256"
fetch llama.cpp-LICENSE "https://raw.githubusercontent.com/azooKey/llama.cpp/$LLAMA_CPP_REF/LICENSE" "$LLAMA_CPP_LICENSE_SHA256"
fetch rapidjson-LICENSE "https://raw.githubusercontent.com/Tencent/rapidjson/$RAPIDJSON_REF/license.txt" "$RAPIDJSON_LICENSE_SHA256"
fetch sparkle-LICENSE "https://raw.githubusercontent.com/sparkle-project/Sparkle/$SPARKLE_VERSION/LICENSE" "$SPARKLE_LICENSE_SHA256"
fetch cc-by-2.0-fr.html \
  "https://raw.githubusercontent.com/creativecommons/cc-legal-tools-data/$CC_LEGAL_TOOLS_REF/docs/licenses/by/2.0/fr/legalcode.fr.html" \
  "$CC_BY_2_FR_SHA256"
WIKIDATA_NOTICE="$CACHE/wikidata-notice.txt"
{
  echo "Labels of Wikidata items, dedicated to the public domain under CC0 1.0:"
  echo "https://creativecommons.org/publicdomain/zero/1.0/"
} >"$WIKIDATA_NOTICE"
TATOEBA_NOTICE="$CACHE/tatoeba-notice.txt"
{
  echo "Sugu bundles character n-gram statistics computed from Japanese and"
  echo "Mandarin sentences by the contributors of Tatoeba (https://tatoeba.org),"
  echo "taken from the OPUS Tatoeba $TATOEBA_OPUS_VERSION snapshot"
  echo "(https://opus.nlpl.eu/Tatoeba). The sentences themselves are not included."
  echo "Licensed under Creative Commons Paternité 2.0 France:"
  echo
  # The legal code alone, without the web page around it.
  textutil -convert txt -stdout "$CACHE/cc-by-2.0-fr.html" |
    sed -n "/^Creative Commons n'est pas un cabinet d'avocats/,/^Creative Commons peut être contacté/p"
} >"$TATOEBA_NOTICE"

# The model's own notice, then its license.
CHINESE_MODEL_NOTICE="$CACHE/chinese-model-notice.txt"
{
  cat "$ROOT/.vendor/chinese-model/NOTICE"
  echo
  echo "Sugu bundles the model's weights converted to its own file format."
  echo
  cat "$ROOT/.vendor/chinese-model/LICENSE"
} >"$CHINESE_MODEL_NOTICE"

# The X11 key names librime compiles in carry their notice in the header.
X11_NOTICE="$CACHE/x11-keysym-notice.txt"
sed -n '2,/^\*\*\*\*/p' "$RIME/librime/include/X11/keysymdef.h" | sed '$d' >"$X11_NOTICE"

version() {
  python3 -I -c 'import json, sys
pins = json.load(open(sys.argv[1]))["pins"]
print(next(p["state"].get("version") or p["state"]["revision"][:12] for p in pins if p["identity"] == sys.argv[2]))' \
    "$KIT/Package.resolved" "$1"
}

AZOOKEY="$CHECKOUTS/AzooKeyKanaKanjiConverter"
AZOOKEY_DATA="$AZOOKEY/Sources/KanaKanjiConverterModuleWithDefaultDictionary"

TMP="$(mktemp)"
trap 'rm -f "$TMP"' EXIT
# entry <title> <url> <license> <file>
entry() {
  {
    printf '\n%s\n\n' "================================================================================"
    printf '%s\n%s\nLicense: %s\n\n' "$1" "$2" "$3"
    cat "$4"
  } >>"$TMP"
}

{
  echo "Sugu — Third-Party Notices"
  echo
  echo "Copyright © 2026 Zheng She"
  echo
  echo "Sugu is free software: you can redistribute it and/or modify it under"
  echo "the terms of the GNU General Public License as published by the Free"
  echo "Software Foundation, either version 3 of the License, or (at your"
  echo "option) any later version. It comes with ABSOLUTELY NO WARRANTY. The"
  echo "license is at https://www.gnu.org/licenses/gpl-3.0.html, and the source"
  echo "code at https://github.com/PythonShe/sugu."
  echo
  echo "Sugu includes the software and data listed below, each under its own"
  echo "license."
} >"$TMP"

entry "librime $LIBRIME_REF" "https://github.com/rime/librime" "BSD-3-Clause" "$RIME/librime/LICENSE"
entry "librime-octagram" "https://github.com/lotem/librime-octagram" "BSD-3-Clause" "$RIME/librime-octagram/LICENSE"
entry "LevelDB (with librime)" "https://github.com/google/leveldb" "BSD-3-Clause" "$RIME/librime/deps/leveldb/LICENSE"
entry "marisa-trie (with librime and SwiftyMarisa)" "https://github.com/s-yata/marisa-trie" \
  "BSD-2-Clause (chosen from BSD-2-Clause OR LGPL-2.1-or-later)" "$RIME/librime/deps/marisa-trie/COPYING.md"
entry "OpenCC (with librime, including its conversion tables)" "https://github.com/BYVoid/OpenCC" "Apache-2.0" "$RIME/librime/deps/opencc/LICENSE"
entry "darts-clone (with librime and OpenCC)" "https://github.com/s-yata/darts-clone" "BSD-2-Clause" "$RIME/librime/include/COPYING.darts-clone"
entry "RapidJSON 1.1.0 (with OpenCC)" "https://github.com/Tencent/rapidjson" "MIT" "$CACHE/rapidjson-LICENSE"
entry "X11 key symbols (with librime)" "https://gitlab.freedesktop.org/xorg/proto/xorgproto" "MIT-open-group" "$X11_NOTICE"
entry "yaml-cpp (with librime)" "https://github.com/jbeder/yaml-cpp" "MIT" "$RIME/librime/deps/yaml-cpp/LICENSE"
entry "Boost $BOOST_VERSION (headers, with librime)" "https://www.boost.org" "BSL-1.0" "$RIME/boost/LICENSE_1_0.txt"
entry "rime-wanxiang $WANXIANG_REF (dictionary data, compiled)" "https://github.com/amzxyz/rime_wanxiang" "CC-BY-4.0" "$ROOT/.vendor/wanxiang/LICENSE"
entry "$CHINESE_MODEL_REPO ${CHINESE_MODEL_REF:0:12} (the Chinese engine's language model)" "https://huggingface.co/$CHINESE_MODEL_REPO" "Apache-2.0" "$CHINESE_MODEL_NOTICE"
entry "AzooKeyKanaKanjiConverter $AZOOKEY_BASE, with Sugu's changes ($(version azookeykanakanjiconverter))" "https://github.com/PythonShe/AzooKeyKanaKanjiConverter" "MIT" "$AZOOKEY/LICENSE"
entry "azooKey dictionary data" "https://github.com/ensan-hcl/azooKey_dictionary_storage" "Apache-2.0" "$AZOOKEY_DATA/azooKey_dictionary_storage/LICENSE"
entry "azooKey emoji dictionary: Mozc emoji data" "https://github.com/google/mozc" "BSD-3-Clause" "$CACHE/mozc-LICENSE"
entry "azooKey emoji dictionary: Unicode emoji data and CLDR annotations" "https://www.unicode.org" "Unicode-3.0" "$CACHE/cldr-LICENSE"
entry "CLDR $CLDR_ANNOTATIONS_REF Chinese emoji annotations (as emoji after Chinese words)" "https://cldr.unicode.org" "Unicode-DFS-2016" "$ROOT/.vendor/cldr/LICENSE"
entry "UniDic $UNIDIC_VERSION (foreign spellings and katakana, compiled, and the guesser trained on them)" "https://clrd.ninjal.ac.jp/unidic/" "BSD-3-Clause (chosen from GPL-2.0, LGPL-2.1 or BSD-3-Clause)" "$ROOT/.vendor/unidic/BSD"
entry "CLDR $CLDR_NAMES_REF names of languages, territories and cities (foreign words)" "https://cldr.unicode.org" "Unicode-3.0" "$ROOT/.vendor/cldr-names/LICENSE"
entry "Wikidata labels (foreign words, and the guesser trained on them)" "https://www.wikidata.org" "CC0-1.0" "$WIKIDATA_NOTICE"
entry "Tatoeba sentences $TATOEBA_OPUS_VERSION (as the Japanese and Chinese language models)" "https://tatoeba.org" "CC-BY-2.0-FR" "$TATOEBA_NOTICE"
entry "llama.cpp $LLAMA_CPP_REF (azooKey build, for Zenzai)" "https://github.com/azooKey/llama.cpp" "MIT" "$CACHE/llama.cpp-LICENSE"
entry "Sparkle $SPARKLE_VERSION" "https://sparkle-project.org" "MIT (bsdiff and other parts: BSD-style, below)" "$CACHE/sparkle-LICENSE"
entry "SwiftyMarisa $(version swiftymarisa)" "https://github.com/ensan-hcl/SwiftyMarisa" \
  "BSD-2-Clause (chosen from BSD-2-Clause OR LGPL)" "$CHECKOUTS/SwiftyMarisa/LICENSE.md"
entry "swift-tokenizers $(version swift-tokenizers)" "https://github.com/ensan-hcl/swift-tokenizers" "Apache-2.0" "$CHECKOUTS/swift-tokenizers/LICENSE"
entry "Jinja $(version jinja)" "https://github.com/johnmai-dev/Jinja" "MIT" "$CHECKOUTS/Jinja/LICENSE"
entry "Swift Algorithms $(version swift-algorithms)" "https://github.com/apple/swift-algorithms" "Apache-2.0" "$CHECKOUTS/swift-algorithms/LICENSE.txt"
entry "Swift Collections $(version swift-collections)" "https://github.com/apple/swift-collections" "Apache-2.0" "$CHECKOUTS/swift-collections/LICENSE.txt"
entry "Swift Numerics $(version swift-numerics)" "https://github.com/apple/swift-numerics" "Apache-2.0" "$CHECKOUTS/swift-numerics/LICENSE.txt"

mv "$TMP" "$OUT"
chmod 644 "$OUT"
trap - EXIT
echo "wrote $OUT ($(wc -l <"$OUT" | tr -d ' ') lines)"
