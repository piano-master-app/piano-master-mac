#!/bin/bash
# 导入 PDF 或照片的自检：scripts/scantest.sh 文件 [输出目录]。像用户那样从曲库导入，识别全部页；数据放临时目录。页数多时要几分钟。
set -uo pipefail
file="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"; cd "$(dirname "$0")/.."
out="${2:-build/scantest}"; store="$(mktemp -d)"; trap 'rm -rf "$store"' EXIT
build/DerivedData.noindex/Build/Products/Debug/PianoMaster.app/Contents/MacOS/PianoMaster -scantest "$PWD/$out" -scanFile "$file" -storeDir "$store" ${PM_LANG:+-AppleLanguages "($PM_LANG)"} -ApplePersistenceIgnoreState YES -NSApplicationCrashOnExceptions YES > build/scantest.log 2>&1 & pid=$!
for _ in $(seq "${LIMIT:-600}"); do kill -0 $pid 2>/dev/null || break; sleep 1; done
kill $pid 2>/dev/null && echo "超时，已结束"
grep -vE "^[0-9]{4}-|^[0-9]+ +[A-Za-z]" build/scantest.log
