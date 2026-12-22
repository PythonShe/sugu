#!/bin/bash
# Compiles the bundled data into Data/: the Chinese engine's dictionary and
# model (Data/Chinese), prebuilt librime tables and config (Data/Rime), word
# lists and foreign-word data (Data/Lexicon) and character language models
# (Data/LM). Needs build-librime.sh and fetch-data.sh to have
# run.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$ROOT/scripts/versions.sh"

[[ -d "$ROOT/.vendor/opencc" ]] || { echo "Missing .vendor/opencc: run scripts/build-librime.sh first." >&2; exit 1; }
[[ -d "$ROOT/.vendor/wanxiang" ]] || { echo "Missing .vendor/wanxiang: run scripts/fetch-data.sh first." >&2; exit 1; }
[[ -d "$ROOT/.vendor/tatoeba" ]] || { echo "Missing .vendor/tatoeba: run scripts/fetch-data.sh first." >&2; exit 1; }
[[ -d "$ROOT/.vendor/cldr" ]] || { echo "Missing .vendor/cldr: run scripts/fetch-data.sh first." >&2; exit 1; }
[[ -d "$ROOT/.vendor/unidic" ]] || { echo "Missing .vendor/unidic: run scripts/fetch-data.sh first." >&2; exit 1; }
[[ -d "$ROOT/.vendor/chinese-model" ]] || { echo "Missing .vendor/chinese-model: run scripts/fetch-data.sh first." >&2; exit 1; }
[[ -d "$ROOT/.vendor/cldr-names" ]] || { echo "Missing .vendor/cldr-names: run scripts/fetch-data.sh first." >&2; exit 1; }

swift build --package-path "$ROOT/Packages/SuguKit" -c release --product sugu-tool
TOOL="$(swift build --package-path "$ROOT/Packages/SuguKit" -c release --show-bin-path)/sugu-tool"

"$TOOL" build-data \
  --wanxiang "$ROOT/.vendor/wanxiang" \
  --opencc "$ROOT/.vendor/opencc" \
  --cldr "$ROOT/.vendor/cldr" \
  --out "$ROOT/Data" \
  --version "$WANXIANG_REF"

"$TOOL" build-chinese \
  --wanxiang "$ROOT/.vendor/wanxiang" \
  --model "$ROOT/.vendor/chinese-model" \
  --out "$ROOT/Data/Chinese"

# Bench sentences are left out, so the bench measures unseen text.
CORPUS="$(mktemp)"
trap 'rm -f "$CORPUS"' EXIT
gunzip -c "$ROOT/.vendor/tatoeba/ja.txt.gz" >"$CORPUS"
"$TOOL" build-lm --corpus "$CORPUS" --out "$ROOT/Data/LM/ja.lm" \
  --exclude "$ROOT/Bench/ja.tsv" --exclude "$ROOT/Bench/ja-learned.tsv" \
  --exclude "$ROOT/Bench/ja-context.tsv"
gunzip -c "$ROOT/.vendor/tatoeba/cmn.txt.gz" >"$CORPUS"
"$TOOL" build-lm --corpus "$CORPUS" --out "$ROOT/Data/LM/zh.lm" --opencc "$ROOT/.vendor/opencc" \
  --exclude "$ROOT/Bench/zh.tsv" --exclude "$ROOT/Bench/zh-learned.tsv" \
  --exclude "$ROOT/Bench/zh-context.tsv"

"$ROOT/scripts/build-loanwords.sh"
