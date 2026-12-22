#!/bin/bash
# The full check: the dependencies (scripts/prepare.sh), then the package
# tests, the app, the budgets in CLAUDE.md, and random typing. It installs
# and launches nothing. Hosted runners' timings say little about a real Mac,
# so CI sets SUGU_TIMINGS=off, which leaves out everything measured, and with
# it every Release build.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
TIMINGS="${SUGU_TIMINGS:-on}"

scripts/prepare.sh
# The committed notices are what make-notices.sh writes from today's pins.
scripts/make-notices.sh >/dev/null
git diff --exit-code --stat Sugu/Resources/ThirdPartyNotices.txt \
  || { echo "ThirdPartyNotices.txt is out of date: run scripts/make-notices.sh" >&2; exit 1; }

swift test --package-path Packages/SuguKit

# products <configuration>: where Xcode puts what it builds.
products() {
  xcodebuild -project Sugu.xcodeproj -scheme Sugu -configuration "$1" -showBuildSettings 2>/dev/null \
    | awk '$1 == "BUILT_PRODUCTS_DIR" { print $3 }'
}

xcodebuild -project Sugu.xcodeproj -scheme Sugu -destination 'platform=macOS,arch=arm64' \
  -onlyUsePackageVersionsFromResolvedFile test -quiet
APP="$(products Debug)/Sugu.app"
# The settings window and every pane, built offscreen by the debug app, which
# fails when a pane would reshape the window or opens with a field focused.
SNAPSHOTS="$(mktemp -d)"
"$APP/Contents/MacOS/Sugu" --snapshot-settings "$SNAPSHOTS"
rm -rf "${SNAPSHOTS:?}"
# No share-alike file ships in the app (D-072).
[[ -d "$APP/Contents/Resources" ]]
if grep -rlis "CC BY-SA\|CC-BY-SA\|ShareAlike" "$APP/Contents/Resources" --exclude=ThirdPartyNotices.txt; then
  echo "share-alike data in the app" >&2; exit 1
fi

CONFIGURATION=debug
if [[ "$TIMINGS" != off ]]; then
  CONFIGURATION=release
  xcodebuild -project Sugu.xcodeproj -scheme Sugu -destination 'platform=macOS,arch=arm64' \
    -configuration Release CODE_SIGNING_ALLOWED=NO -onlyUsePackageVersionsFromResolvedFile build -quiet
  "$(products Release)/Sugu.app/Contents/MacOS/Sugu" --measure-draw
fi

# The tests have built the debug one already.
swift build --package-path Packages/SuguKit -c "$CONFIGURATION" --product sugu-bench
BENCH="$(swift build --package-path Packages/SuguKit -c "$CONFIGURATION" --show-bin-path)/sugu-bench"
[[ "$TIMINGS" == off ]] || "$BENCH" --data Data --bench Bench --check

# Random typing, side by side: nothing here is timed. The last has Chinese
# that never loads: letters wait, then commit as typed.
RUNS=("200" "200 --zhuyin" "50 --zhuyin --zhuyin-layout eten" "50 --zhuyin --zhuyin-layout ibm" "100 --failed-deploy" "100 --space-chooses")
LOGS="$(mktemp -d)"
PIDS=()
for run in "${!RUNS[@]}"; do
  # shellcheck disable=SC2086 # Each run is several arguments.
  "$BENCH" --data Data --bench Bench --fuzz ${RUNS[$run]} >"$LOGS/$run.out" 2>"$LOGS/$run.err" &
  PIDS+=($!)
done
FAILED=0
for run in "${!RUNS[@]}"; do
  STATUS=0
  wait "${PIDS[$run]}" || STATUS=$?
  # What comes before the result is the engines' own chatter.
  echo "--fuzz ${RUNS[$run]}"
  sed -n '/^fuzz: /,$p' "$LOGS/$run.out"
  if [[ $STATUS != 0 ]]; then
    echo "exit $STATUS" >&2
    tail -n 40 "$LOGS/$run.err" >&2
    FAILED=1
  fi
done
rm -rf "${LOGS:?}"
exit "$FAILED"
