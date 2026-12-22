#!/bin/bash
# Compiles the bundled data into Data/, from nothing: the Chinese engine's
# dictionary, model, script tables and emoji (Data/Chinese), word lists and
# foreign-word data (Data/Lexicon) and the Japanese character language model
# (Data/LM). Needs fetch-data.sh to have run.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"

for source in wanxiang opencc tatoeba cldr unidic chinese-model cldr-names; do
  [[ -d "$ROOT/.vendor/$source" ]] || { echo "Missing .vendor/$source: run scripts/fetch-data.sh first." >&2; exit 1; }
done

swift build --package-path "$ROOT/Packages/SuguKit" -c release --product sugu-tool
TOOL="$(swift build --package-path "$ROOT/Packages/SuguKit" -c release --show-bin-path)/sugu-tool"

# The app bundles these folders whole, so nothing an older build made stays.
rm -rf "${ROOT:?}/Data"

"$TOOL" build-data \
  --wanxiang "$ROOT/.vendor/wanxiang" \
  --opencc "$ROOT/.vendor/opencc" \
  --cldr "$ROOT/.vendor/cldr" \
  --model "$ROOT/.vendor/chinese-model" \
  --out "$ROOT/Data"

# Bench sentences are left out, so the bench measures unseen text.
CORPUS="$(mktemp)"
trap 'rm -f "$CORPUS"' EXIT
gunzip -c "$ROOT/.vendor/tatoeba/ja.txt.gz" >"$CORPUS"
"$TOOL" build-lm --corpus "$CORPUS" --out "$ROOT/Data/LM/ja.lm" \
  --exclude "$ROOT/Bench/ja.tsv" --exclude "$ROOT/Bench/ja-learned.tsv" \
  --exclude "$ROOT/Bench/ja-context.tsv"

"$ROOT/scripts/build-loanwords.sh"
