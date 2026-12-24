#!/bin/bash
# COURSE=<课包> STEPS=<课/第几步,…> 时改为导入这个课包并截图。
# 课包自检：scripts/coursetest.sh [输出目录]。做课包、上课、导出、删除、再导入，数据放临时目录；最多等 40 秒。
set -uo pipefail
cd "$(dirname "$0")/.."
out="${1:-build/coursetest}"; store="$(mktemp -d)"; trap 'rm -rf "$store"' EXIT
app="${APP:-build/DerivedData.noindex/Build/Products/Debug/PianoMaster.app}"
"$app/Contents/MacOS/PianoMaster" -coursetest "$PWD/$out" ${COURSE:+-courseFile "$COURSE" -courseSteps "${STEPS:-1/0}"} -storeDir "$store" ${PM_LANG:+-AppleLanguages "($PM_LANG)"} -ApplePersistenceIgnoreState YES -NSApplicationCrashOnExceptions YES > build/coursetest.log 2>&1 & pid=$!
for _ in $(seq 40); do kill -0 $pid 2>/dev/null || break; sleep 1; done
kill $pid 2>/dev/null && echo "超时，已结束"
grep -vE "^[0-9]{4}-|^[0-9]+ +[A-Za-z]" build/coursetest.log
grep -E "曲谱页面|Unable to simultaneously" build/coursetest.log | sort | uniq -c | head
true
