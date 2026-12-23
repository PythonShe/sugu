#!/bin/bash
# Gets a checkout ready to build: the data when missing, a check that every
# pinned package has a notice, and the Xcode project. scripts/ci.sh and scripts/release.sh start with it.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

scripts/fetch-data.sh
# Data/Japanese was the last of these to be added: a Data/ without it is older.
[[ -f Data/Japanese/supplement.louds && -f Data/Chinese/words.bin && -f Data/Chinese/model.bin && -f Data/Chinese/scripts.bin && -f Data/Chinese/emoji.txt && -f Data/LM/ja.lm ]] || scripts/build-data.sh
[[ -f Data/Lexicon/loanwords.bin && -f Data/Lexicon/katakana-guesser.bin ]] || scripts/build-loanwords.sh

# Every pinned package has an entry in the notices (D-072).
python3 -I -c 'import json, re, sys
pins = [p["identity"] for p in json.load(open(sys.argv[1]))["pins"]]
script = open(sys.argv[2]).read().lower()
missing = [p for p in pins if p not in script]
sys.exit("no notice for: " + ", ".join(missing)) if missing else None' \
  Packages/SuguKit/Package.resolved scripts/make-notices.sh

scripts/generate-project.sh
