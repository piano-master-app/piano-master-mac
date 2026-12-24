#!/bin/bash
# 曲库和平板窗口的自检：scripts/libtest.sh 数据目录 输出目录 [要导入的曲谱目录]。数据会先复制一份，不改原来的；曲谱目录只读。
set -uo pipefail
cd "$(dirname "$0")/.."
store="$(mktemp -d)"; trap 'rm -rf "$store"' EXIT; cp -R "$1/" "$store/"
build/DerivedData.noindex/Build/Products/Debug/PianoMaster.app/Contents/MacOS/PianoMaster -libtest "$PWD/$2" -storeDir "$store" ${3:+-importDir "$3"} ${PM_LANG:+-AppleLanguages "($PM_LANG)"} -ApplePersistenceIgnoreState YES -NSApplicationCrashOnExceptions YES > build/libtest.log 2>&1 & pid=$!
for _ in $(seq 60); do kill -0 $pid 2>/dev/null || break; sleep 1; done
kill $pid 2>/dev/null && echo "超时，已结束"
grep -vE "^[0-9]{4}-" build/libtest.log
