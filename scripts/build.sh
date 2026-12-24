#!/bin/bash
# 编译。CONFIG=Release 时会把识谱引擎放进程序包，需先运行 scripts/build-engine.sh。
set -uo pipefail
cd "$(dirname "$0")/.."
xcodegen generate >/dev/null
xcodebuild -project PianoMaster.xcodeproj -scheme PianoMaster -configuration "${CONFIG:-Debug}" -derivedDataPath build/DerivedData.noindex build 2>&1 \
    | grep -E "(error|warning): |BUILD " | grep -vE "CoreSimulator|appintents|DVTPlugIn|^[0-9]+ \||^ +\|" | sort -u
