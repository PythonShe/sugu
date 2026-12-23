#!/bin/bash
# Compiles the bundled data into Data/, from nothing: the Chinese engine's
# dictionary, model, script tables and emoji (Data/Chinese), Japanese names
# and new words (Data/Japanese), word lists and foreign-word data
# (Data/Lexicon) and the Japanese character language model (Data/LM). Needs
# fetch-data.sh to have run.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"

for source in wanxiang opencc tatoeba cldr unidic chinese-model cldr-names; do
  [[ -d "$ROOT/.vendor/$source" ]] || { echo "Missing .vendor/$source: run scripts/fetch-data.sh first." >&2; exit 1; }
done

swift build --package-path "$ROOT/Packages/SuguKit" -c release --product sugu-tool
TOOL="$(swift build --package-path "$ROOT/Packages/SuguKit" -c release --show-bin-path)/sugu-tool"

# The app bundles these folders whole, so nothing an older build made stays.
rm -rf "${ROOT:?}/Data"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
for language in zh ja; do
  gunzip -c "$ROOT/scripts/data/names-$language.tsv.gz" >"$TMP/names-$language.tsv"
done

"$TOOL" build-data \
  --wanxiang "$ROOT/.vendor/wanxiang" \
  --opencc "$ROOT/.vendor/opencc" \
  --cldr "$ROOT/.vendor/cldr" \
  --model "$ROOT/.vendor/chinese-model" \
  --names "$TMP/names-zh.tsv" --names "$ROOT/scripts/data/new-words-zh.tsv" \
  --out "$ROOT/Data"

"$TOOL" build-japanese-names \
  --names "$TMP/names-ja.tsv" --names "$ROOT/scripts/data/new-words-ja.tsv" \
  --out "$ROOT/Data/Japanese"

# Bench sentences are left out, so the bench measures unseen text.
gunzip -c "$ROOT/.vendor/tatoeba/ja.txt.gz" >"$TMP/corpus.txt"
"$TOOL" build-lm --corpus "$TMP/corpus.txt" --out "$ROOT/Data/LM/ja.lm" \
  --exclude "$ROOT/Bench/ja.tsv" --exclude "$ROOT/Bench/ja-learned.tsv" \
  --exclude "$ROOT/Bench/ja-context.tsv"

"$ROOT/scripts/build-loanwords.sh"
