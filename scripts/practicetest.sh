#!/bin/bash
# 练习功能自检：scripts/practicetest.sh [输出目录]。用虚拟琴弹奏，数据放临时目录；最多等 110 秒。PM_LANG=en 时用英文界面。
set -uo pipefail
cd "$(dirname "$0")/.."
out="${1:-build/practicetest}"; store="$(mktemp -d)"; trap 'rm -rf "$store"' EXIT
app="${APP:-build/DerivedData.noindex/Build/Products/Debug/PianoMaster.app}"
"$app/Contents/MacOS/PianoMaster" -practicetest "$PWD/$out" -storeDir "$store" ${PM_LANG:+-AppleLanguages "($PM_LANG)"} -ApplePersistenceIgnoreState YES -NSApplicationCrashOnExceptions YES > build/practicetest.log 2>&1 & pid=$!
for _ in $(seq 110); do kill -0 $pid 2>/dev/null || break; sleep 1; done
kill $pid 2>/dev/null && echo "超时，已结束"
grep -vE "^[0-9]{4}-|^[0-9]+ +[A-Za-z]" build/practicetest.log
grep -E "曲谱页面|Unable to simultaneously" build/practicetest.log | sort | uniq -c | head
true
