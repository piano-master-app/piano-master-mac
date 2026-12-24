#!/bin/bash
# 手势演示自检：scripts/handtest.sh [输出目录]。拍下各个角度，量流畅度；最多等 50 秒。
set -uo pipefail
cd "$(dirname "$0")/.."
out="${1:-build/handtest}"; store="$(mktemp -d)"; trap 'rm -rf "$store"' EXIT
app="${APP:-build/DerivedData.noindex/Build/Products/Debug/PianoMaster.app}"
"$app/Contents/MacOS/PianoMaster" -handtest "$PWD/$out" -storeDir "$store" -ApplePersistenceIgnoreState YES -NSApplicationCrashOnExceptions YES > build/handtest.log 2>&1 & pid=$!
for _ in $(seq 50); do kill -0 $pid 2>/dev/null || break; sleep 1; done
kill $pid 2>/dev/null && echo "超时，已结束"
grep -vE "^[0-9]{4}-|^[0-9]+ +[A-Za-z]" build/handtest.log
grep -E "曲谱页面|Unable to simultaneously" build/handtest.log | sort | uniq -c | head
true
